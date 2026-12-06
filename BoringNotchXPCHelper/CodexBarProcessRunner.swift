//
//  CodexBarProcessRunner.swift
//  BoringNotchXPCHelper – AI Control Center (fork)
//
//  Runs the CodexBar CLI on behalf of the sandboxed app. See docs/PHASE2_DESIGN.md §3 (rules 1–6).
//  - Only a CodexBarCLI signed by CodexBar's team is executed (rule 1).
//  - Fixed argument array, provider allowlist, no shell (rule 2).
//  - Minimal environment (rule 3), timeout with SIGTERM → SIGKILL (rule 4),
//    stdout capped at 1 MiB, stderr drained and discarded (rule 5).
//  - Nothing is written to disk or logged (rule 6).
//
//  Pure Foundation + Security so the test package can compile it (AIControlCenterTests).
//

import Darwin
import Foundation
import Security

/// Outcome of one CLI run. Raw values cross XPC as Int.
enum CodexBarRunStatus: Int, Sendable {
    case completed = 0
    case notFound = 1
    case timedOut = 2
    case outputTooLarge = 3
    case launchFailed = 4
    case invalidRequest = 5
}

struct CodexBarRunResult: Sendable {
    let status: CodexBarRunStatus
    let exitCode: Int32
    let stdout: Data
}

final class CodexBarProcessRunner: @unchecked Sendable {
    static let allowedProviders: Set<String> = ["codex", "claude", "antigravity"]
    /// CodexBarCLI signed with a Developer ID certificate of CodexBar's team
    /// (verified against CodexBar 0.85.0 with `codesign -v -R`, 2026-12-06).
    static let codexBarRequirement = #"identifier "CodexBarCLI" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = "Y5PE65HELJ""#
    static let searchPath = "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin"

    /// nil disables the signature check (tests only).
    let requirement: String?
    let timeout: TimeInterval
    let maxStdout: Int
    let maxStderr: Int
    let killGrace: TimeInterval
    let homeDirectory: String

    init(
        requirement: String? = CodexBarProcessRunner.codexBarRequirement,
        timeout: TimeInterval = 60,
        maxStdout: Int = 1 << 20,
        maxStderr: Int = 64 << 10,
        killGrace: TimeInterval = 2,
        homeDirectory: String = NSHomeDirectory()
    ) {
        self.requirement = requirement
        self.timeout = timeout
        self.maxStdout = maxStdout
        self.maxStderr = maxStderr
        self.killGrace = killGrace
        self.homeDirectory = homeDirectory
    }

    // MARK: - Public entry points

    func runUsage(providerID: String, customPath: String?) -> CodexBarRunResult {
        guard Self.allowedProviders.contains(providerID) else {
            return CodexBarRunResult(status: .invalidRequest, exitCode: -1, stdout: Data())
        }
        guard let executable = resolveExecutable(customPath: customPath) else {
            return CodexBarRunResult(status: .notFound, exitCode: -1, stdout: Data())
        }
        return run(executable: executable,
                   arguments: ["usage", "--provider", providerID, "--format", "json", "--json-only"])
    }

    /// "CodexBar 0.85.0" style version string, or nil if not found / not verifiable.
    func version(customPath: String?) -> String? {
        guard let executable = resolveExecutable(customPath: customPath) else { return nil }
        let result = run(executable: executable, arguments: ["--version"], timeoutOverride: 10)
        guard result.status == .completed, result.exitCode == 0,
              let text = String(data: result.stdout, encoding: .utf8) else { return nil }
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        // Only a plain "CodexBar x.y.z" is passed back; anything else is not shown.
        return line.range(of: #"^CodexBar [0-9]{1,4}(\.[0-9]{1,4}){0,3}$"#, options: .regularExpression) != nil ? line : nil
    }

    // MARK: - Executable resolution (rule 1)

    func candidatePaths(customPath: String?) -> [String] {
        if let custom = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            if custom == "~" || custom.hasPrefix("~/") {
                return [homeDirectory + custom.dropFirst()]
            }
            return [custom]
        }
        return [
            "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI",
            homeDirectory + "/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI",
        ]
    }

    func resolveExecutable(customPath: String?) -> URL? {
        for path in candidatePaths(customPath: customPath) {
            guard path.hasPrefix("/") else { continue }   // absolute paths only, no PATH search
            let url = URL(fileURLWithPath: path).standardizedFileURL.resolvingSymlinksInPath()
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory), !isDirectory.boolValue,
                  FileManager.default.isExecutableFile(atPath: url.path),
                  verifySignature(url) else { continue }
            return url
        }
        return nil
    }

    func verifySignature(_ url: URL) -> Bool {
        guard let requirement else { return true }
        var staticCode: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &staticCode) == errSecSuccess, let staticCode else {
            return false
        }
        var secRequirement: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &secRequirement) == errSecSuccess,
              let secRequirement else { return false }
        return SecStaticCodeCheckValidity(staticCode, [], secRequirement) == errSecSuccess
    }

    // MARK: - Process execution (rules 2–5)

    func minimalEnvironment() -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "HOME": homeDirectory,
            "PATH": Self.searchPath,
            "NO_COLOR": "1",
        ]
        for key in ["USER", "LOGNAME", "TMPDIR"] {
            if let value = inherited[key] { env[key] = value }
        }
        return env
    }

    func run(executable: URL, arguments: [String], timeoutOverride: TimeInterval? = nil) -> CodexBarRunResult {
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = minimalEnvironment()
        process.standardInput = FileHandle.nullDevice
        let stdoutPipe = Pipe()
        let stderrPipe = Pipe()
        process.standardOutput = stdoutPipe
        process.standardError = stderrPipe

        let collector = OutputCollector(stdoutLimit: maxStdout, stderrLimit: maxStderr)
        let stdoutEOF = DispatchSemaphore(value: 0)
        let stderrEOF = DispatchSemaphore(value: 0)
        stdoutPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                stdoutEOF.signal()
            } else {
                collector.appendStdout(chunk)
            }
        }
        stderrPipe.fileHandleForReading.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                stderrEOF.signal()
            } else {
                collector.countStderr(chunk.count)   // drained, never stored
            }
        }
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            stdoutPipe.fileHandleForReading.readabilityHandler = nil
            stderrPipe.fileHandleForReading.readabilityHandler = nil
            return CodexBarRunResult(status: .launchFailed, exitCode: -1, stdout: Data())
        }

        let deadline = Date().addingTimeInterval(timeoutOverride ?? timeout)
        var timedOut = false
        var tooLarge = false
        var didExit = false
        while true {
            if exited.wait(timeout: .now() + 0.05) == .success { didExit = true; break }
            if collector.stdoutOverLimit { tooLarge = true; break }
            if Date() >= deadline { timedOut = true; break }
        }
        if !didExit {
            // Known limit: only the direct child is signalled; tools CodexBar spawned may outlive it.
            process.terminate()   // SIGTERM
            if exited.wait(timeout: .now() + killGrace) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + killGrace)
            }
        }
        // Let the readers reach EOF briefly; children that keep the pipe open must not hang us.
        _ = stdoutEOF.wait(timeout: .now() + 1)
        _ = stderrEOF.wait(timeout: .now() + 1)
        // Not closed explicitly: a handler could still be inside `availableData` (a lingering
        // grandchild holding the pipe), and closing under it would raise. The Pipe closes on deinit.
        stdoutPipe.fileHandleForReading.readabilityHandler = nil
        stderrPipe.fileHandleForReading.readabilityHandler = nil

        // A signal is not an exit code (e.g. SIGILL=4 must not read as CodexBar's "timeout" code 4).
        let exitCode: Int32 = (process.isRunning || process.terminationReason == .uncaughtSignal)
            ? -1 : process.terminationStatus
        if timedOut { return CodexBarRunResult(status: .timedOut, exitCode: exitCode, stdout: Data()) }
        if tooLarge || collector.stdoutOverLimit {
            return CodexBarRunResult(status: .outputTooLarge, exitCode: exitCode, stdout: Data())
        }
        return CodexBarRunResult(status: .completed, exitCode: exitCode, stdout: collector.stdout)
    }
}

/// Thread-safe output accumulator. stdout is kept up to its limit; stderr is only counted.
private final class OutputCollector: @unchecked Sendable {
    private let lock = NSLock()
    private let stdoutLimit: Int
    private let stderrLimit: Int
    private var stdoutData = Data()
    private var stderrCount = 0
    private var overLimit = false

    init(stdoutLimit: Int, stderrLimit: Int) {
        self.stdoutLimit = stdoutLimit
        self.stderrLimit = stderrLimit
    }

    func appendStdout(_ chunk: Data) {
        lock.lock(); defer { lock.unlock() }
        guard !overLimit else { return }
        if stdoutData.count + chunk.count > stdoutLimit {
            overLimit = true
            stdoutData = Data()
        } else {
            stdoutData.append(chunk)
        }
    }

    func countStderr(_ count: Int) {
        lock.lock(); defer { lock.unlock() }
        stderrCount = min(stderrCount + count, stderrLimit)
    }

    var stdoutOverLimit: Bool {
        lock.lock(); defer { lock.unlock() }
        return overLimit
    }

    var stdout: Data {
        lock.lock(); defer { lock.unlock() }
        return stdoutData
    }
}
