//
//  CodexBarResultInterpreter.swift
//  boringNotch – AI Control Center
//
//  Turns one CodexBar CLI run (as reported by the XPC helper) into a snapshot or an error.
//  docs/PHASE2_DESIGN.md §3, rules 7–9.
//

import Foundation

/// Mirror of the helper's `CodexBarRunStatus` (BoringNotchXPCHelper/CodexBarProcessRunner.swift).
/// Raw values cross XPC as Int and MUST stay identical; a test checks both enums.
enum CodexBarRunOutcome: Int, Sendable {
    case completed = 0
    case notFound = 1
    case timedOut = 2
    case outputTooLarge = 3
    case launchFailed = 4
    case invalidRequest = 5
    case cancelled = 6
}

enum CodexBarResultInterpreter {
    /// CodexBar's provider id for each app provider.
    static func providerID(for provider: AIProvider) -> String {
        switch provider {
        case .codex: return "codex"
        case .claude: return "claude"
        case .antigravity: return "antigravity"
        }
    }

    static func interpret(
        provider: AIProvider,
        stdout: Data,
        exitCode: Int32,
        rawStatus: Int,
        now: Date = Date()
    ) -> Result<UsageSnapshot, QuotaFetchError> {
        guard let outcome = CodexBarRunOutcome(rawValue: rawStatus) else {
            return .failure(.invalidResponse("Unknown helper status"))
        }
        switch outcome {
        case .notFound: return .failure(.cliNotInstalled)
        case .timedOut: return .failure(.timeout)
        case .outputTooLarge: return .failure(.invalidResponse("CodexBar response too large"))
        case .launchFailed: return .failure(.providerFailure("Could not start CodexBar"))
        case .invalidRequest: return .failure(.invalidResponse("Request rejected by helper"))
        case .cancelled: return .failure(.cancelled)
        case .completed: break
        }

        // Rule 7: with --json-only, errors also come as JSON, so try the output first.
        if !stdout.isEmpty, let results = try? CodexBarUsageParser.parse(stdout, now: now) {
            if let match = results.first(where: { $0.provider == provider }) {
                switch match {
                case .snapshot(let snapshot): return .success(snapshot)
                case .failure(_, let error): return .failure(error)
                }
            }
            return .failure(.invalidResponse("CodexBar returned no entry for this provider"))
        }

        // Rule 8: no usable JSON → decide by exit code (CodexBar docs: 2 missing tool, 3 parse, 4 timeout).
        switch exitCode {
        case 0: return .failure(.invalidResponse("Unexpected CodexBar output"))
        case 2: return .failure(.unsupported("Not available: the provider's own tool is not installed"))
        case 4: return .failure(.timeout)
        default: return .failure(.invalidResponse("Unexpected CodexBar output (exit \(exitCode))"))
        }
    }
}
