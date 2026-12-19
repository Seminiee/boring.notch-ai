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
    case cancelled = 6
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

    /// Cancellation by epoch: every request carries the app's epoch at the time it was made.
    /// `cancel(before:)` stops runs with a smaller epoch — running ones (SIGTERM to the process
    /// group, escalated to SIGKILL by the run loop) and ones not yet spawned. Message order between
    /// a cancel and newer requests therefore does not matter: newer runs are never affected.
    private let activeLock = NSLock()
    private var activeGroups: [pid_t: Int] = [:]   // process group → request epoch
    private var cancelledGroups: Set<pid_t> = []
    private var cancelledBefore = Int.min

    func cancel(before epoch: Int) {
        activeLock.lock()
        cancelledBefore = max(cancelledBefore, epoch)
        let groups = activeGroups.filter { $0.value < epoch }.map(\.key)
        cancelledGroups.formUnion(groups)
        activeLock.unlock()
        for group in groups { killpg(group, SIGTERM) }
    }

    /// Stops every run in progress and every request made so far.
    func cancelAll() { cancel(before: Int.max) }

    private func isCancelled(epoch: Int) -> Bool {
        activeLock.lock(); defer { activeLock.unlock() }
        return epoch < cancelledBefore
    }

    private func wasCancelled(_ pid: pid_t) -> Bool {
        activeLock.lock(); defer { activeLock.unlock() }
        return cancelledGroups.contains(pid)
    }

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

    func runUsage(providerID: String, customPath: String?, epoch: Int = Int.max - 1) -> CodexBarRunResult {
        guard Self.allowedProviders.contains(providerID) else {
            return CodexBarRunResult(status: .invalidRequest, exitCode: -1, stdout: Data())
        }
        if isCancelled(epoch: epoch) { return CodexBarRunResult(status: .cancelled, exitCode: -1, stdout: Data()) }
        guard let executable = resolveExecutable(customPath: customPath) else {
            return CodexBarRunResult(status: .notFound, exitCode: -1, stdout: Data())
        }
        return run(executable: executable,
                   arguments: ["usage", "--provider", providerID, "--format", "json", "--json-only"],
                   epoch: epoch)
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

    /// Checks the code signature of a (suspended) running process against the requirement.
    func verifyRunningCode(pid: pid_t) -> Bool {
        guard let requirement else { return true }
        var code: SecCode?
        let attributes = [kSecGuestAttributePid: pid] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attributes, [], &code) == errSecSuccess, let code else { return false }
        var secRequirement: SecRequirement?
        guard SecRequirementCreateWithString(requirement as CFString, [], &secRequirement) == errSecSuccess,
              let secRequirement else { return false }
        return SecCodeCheckValidity(code, [], secRequirement) == errSecSuccess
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

    func minimalEnvironment(adding extra: [String: String] = [:]) -> [String: String] {
        let inherited = ProcessInfo.processInfo.environment
        var env: [String: String] = [
            "HOME": homeDirectory,
            "PATH": Self.searchPath,
            "NO_COLOR": "1",
        ]
        for key in ["USER", "LOGNAME", "TMPDIR"] {
            if let value = inherited[key] { env[key] = value }
        }
        env.merge(extra) { _, new in new }
        return env
    }

    /// Spawns the CLI with posix_spawn so that:
    /// - it runs in its OWN PROCESS GROUP, so a timeout also stops the tools CodexBar started;
    /// - only stdin(/dev/null)/stdout/stderr are inherited (POSIX_SPAWN_CLOEXEC_DEFAULT).
    /// - `environment`: added to the minimal environment (fixed values chosen by the caller).
    /// - `workingDirectory`: the child's current directory (default: inherited).
    func run(executable: URL, arguments: [String], timeoutOverride: TimeInterval? = nil, epoch: Int = Int.max - 1,
             environment: [String: String] = [:], workingDirectory: String? = nil) -> CodexBarRunResult {
        // Last check before anything is started (the signature check above can take a moment).
        if isCancelled(epoch: epoch) { return CodexBarRunResult(status: .cancelled, exitCode: -1, stdout: Data()) }
        var outFDs: [Int32] = [-1, -1]
        var errFDs: [Int32] = [-1, -1]
        guard pipe(&outFDs) == 0 else { return CodexBarRunResult(status: .launchFailed, exitCode: -1, stdout: Data()) }
        guard pipe(&errFDs) == 0 else {
            close(outFDs[0]); close(outFDs[1])
            return CodexBarRunResult(status: .launchFailed, exitCode: -1, stdout: Data())
        }

        var fileActions: posix_spawn_file_actions_t? = nil
        posix_spawn_file_actions_init(&fileActions)
        defer { posix_spawn_file_actions_destroy(&fileActions) }
        posix_spawn_file_actions_addopen(&fileActions, 0, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&fileActions, outFDs[1], 1)
        posix_spawn_file_actions_adddup2(&fileActions, errFDs[1], 2)
        if let workingDirectory {
            posix_spawn_file_actions_addchdir_np(&fileActions, workingDirectory)
        }

        var attributes: posix_spawnattr_t? = nil
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // START_SUSPENDED: the signature is checked again on the process that was actually
        // created (closes the gap between the file check and exec), then it is resumed.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_START_SUSPENDED))
        posix_spawnattr_setpgroup(&attributes, 0)

        let argv = [executable.path] + arguments
        let envp = minimalEnvironment(adding: environment).map { "\($0.key)=\($0.value)" }
        var pid: pid_t = 0
        let spawnResult = withCStringArray(argv) { cArgv in
            withCStringArray(envp) { cEnvp in
                posix_spawn(&pid, executable.path, &fileActions, &attributes, cArgv, cEnvp)
            }
        }
        close(outFDs[1])
        close(errFDs[1])
        let stdoutHandle = FileHandle(fileDescriptor: outFDs[0], closeOnDealloc: true)
        let stderrHandle = FileHandle(fileDescriptor: errFDs[0], closeOnDealloc: true)
        guard spawnResult == 0 else {
            return CodexBarRunResult(status: .launchFailed, exitCode: -1, stdout: Data())
        }
        guard verifyRunningCode(pid: pid) else {
            killpg(pid, SIGKILL)
            var status: Int32 = 0
            _ = waitpid(pid, &status, 0)
            return CodexBarRunResult(status: .notFound, exitCode: -1, stdout: Data())
        }
        activeLock.lock()
        activeGroups[pid] = epoch
        let cancelledMeanwhile = epoch < cancelledBefore   // cancel arrived between check and spawn
        if cancelledMeanwhile { cancelledGroups.insert(pid) }
        activeLock.unlock()
        if cancelledMeanwhile { killpg(pid, SIGTERM) }
        kill(pid, SIGCONT)   // verified: let it run
        defer {
            activeLock.lock(); activeGroups[pid] = nil; cancelledGroups.remove(pid); activeLock.unlock()
        }

        let collector = OutputCollector(stdoutLimit: maxStdout, stderrLimit: maxStderr)
        let stdoutEOF = DispatchSemaphore(value: 0)
        let stderrEOF = DispatchSemaphore(value: 0)
        stdoutHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                stdoutEOF.signal()
            } else {
                collector.appendStdout(chunk)
            }
        }
        stderrHandle.readabilityHandler = { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                stderrEOF.signal()
            } else {
                collector.countStderr(chunk.count)   // drained, never stored
            }
        }

        // Monotonic time (not the wall clock, which the user or NTP can move).
        let now = { ProcessInfo.processInfo.systemUptime }
        let deadline = now() + (timeoutOverride ?? timeout)
        var waitStatus: Int32 = 0
        var exited = false
        var timedOut = false
        var tooLarge = false
        while true {
            let r = waitpid(pid, &waitStatus, WNOHANG)
            if r == pid || (r == -1 && errno != EINTR) { exited = r == pid; break }
            if collector.stdoutOverLimit { tooLarge = true; break }
            if wasCancelled(pid) { break }
            if now() >= deadline { timedOut = true; break }
            usleep(50_000)
        }
        let cancelled = wasCancelled(pid)
        if timedOut || tooLarge || cancelled {
            // The whole group: CodexBarCLI and anything it started. Even if the leader has already
            // exited (e.g. on a cancel's SIGTERM), children that ignore SIGTERM must still go.
            killpg(pid, SIGTERM)
            let graceEnd = now() + killGrace
            while !exited && now() < graceEnd {
                if waitpid(pid, &waitStatus, WNOHANG) == pid { exited = true; break }
                usleep(50_000)
            }
            if exited { usleep(UInt32(min(killGrace, 0.5) * 1_000_000)) }   // let children react to SIGTERM
            killpg(pid, SIGKILL)
            if !exited {
                exited = waitpid(pid, &waitStatus, 0) == pid
            }
        }
        // Let the readers reach EOF briefly; children that keep the pipe open must not hang us.
        // Not closed explicitly while a handler may still run; the handles close on deinit.
        _ = stdoutEOF.wait(timeout: .now() + 1)
        _ = stderrEOF.wait(timeout: .now() + 1)
        stdoutHandle.readabilityHandler = nil
        stderrHandle.readabilityHandler = nil

        // A cancel can arrive while the output is still being collected (after the check above).
        let cancelledLate = !cancelled && wasCancelled(pid)
        // Whatever happened, nothing from this run may outlive it: once the run is over (and before
        // it stops being tracked), finish the whole process group. After a normal exit this only
        // hits leftovers (e.g. a child still holding stdout); an empty group just returns ESRCH.
        killpg(pid, SIGKILL)
        if !exited { exited = waitpid(pid, &waitStatus, 0) == pid }

        // Exit code only for a normal exit; a signal is not an exit code (SIGILL=4 ≠ CodexBar's 4).
        let normalExit = exited && (waitStatus & 0x7f) == 0
        let exitCode: Int32 = normalExit ? (waitStatus >> 8) & 0xff : -1
        if cancelled || cancelledLate { return CodexBarRunResult(status: .cancelled, exitCode: exitCode, stdout: Data()) }
        if timedOut { return CodexBarRunResult(status: .timedOut, exitCode: exitCode, stdout: Data()) }
        if tooLarge || collector.stdoutOverLimit {
            return CodexBarRunResult(status: .outputTooLarge, exitCode: exitCode, stdout: Data())
        }
        return CodexBarRunResult(status: .completed, exitCode: exitCode, stdout: collector.stdout)
    }
}

/// Calls `body` with a NULL-terminated C string array that lives for the duration of the call.
private func withCStringArray<R>(_ strings: [String], _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> R) -> R {
    let cStrings: [UnsafeMutablePointer<CChar>?] = strings.map { strdup($0) } + [nil]
    defer { cStrings.forEach { free($0) } }
    return cStrings.withUnsafeBufferPointer { body($0.baseAddress!) }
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
