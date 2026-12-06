//
//  CodexBarQuotaProvider.swift
//  boringNotch – AI Control Center
//
//  Real usage source: asks the unsandboxed XPC helper to run the CodexBar CLI and interprets
//  the result in-app. docs/PHASE2_DESIGN.md §2.
//

import Foundation

struct CodexBarQuotaProvider: QuotaProvider {
    /// User-specified CodexBarCLI path, or nil to use the standard install locations.
    let executablePath: String?
    /// App-side ceiling in case the helper never replies (the helper itself stops at 60 s).
    var replyTimeout: Duration = .seconds(75)

    var isFixture: Bool { false }

    func fetchUsage(for provider: AIProvider) async throws -> UsageSnapshot {
        let providerID = CodexBarResultInterpreter.providerID(for: provider)
        let path = executablePath
        let reply: (Data, Int32, Int)?
        do {
            reply = try await requestReply(providerID: providerID, path: path)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            // XPC failure (helper crashed / could not launch): fixed, app-authored text only.
            throw QuotaFetchError.providerFailure("Could not reach the AI helper")
        }
        try Task.checkCancellation()
        guard let (stdout, exitCode, status) = reply else {
            throw QuotaFetchError.timeout
        }
        switch CodexBarResultInterpreter.interpret(provider: provider, stdout: stdout, exitCode: exitCode, rawStatus: status) {
        case .success(let snapshot): return snapshot
        case .failure(let error): throw error
        }
    }

    /// The helper's reply, or nil if it did not answer within `replyTimeout`.
    /// Not a task group: a group waits for every child, so an XPC call that ignores cancellation
    /// would defeat the timeout. Whichever finishes first — reply, timeout, or cancellation of the
    /// calling task — resumes the continuation, once, and the other waiters are cancelled.
    private func requestReply(providerID: String, path: String?) async throws -> (Data, Int32, Int)? {
        let timeout = replyTimeout
        let gate = ResumeOnce<(Data, Int32, Int)?>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                gate.install(continuation)
                let call = Task {
                    do {
                        let r = try await XPCHelperClient.shared.runCodexBarUsage(providerID: providerID, executablePath: path)
                        gate.resume(.success((r.stdout, r.exitCode, r.status)))
                    } catch {
                        gate.resume(.failure(error))
                    }
                }
                let timer = Task {
                    try? await Task.sleep(for: timeout)
                    gate.resume(.success(nil))
                }
                gate.onFinish {
                    call.cancel()
                    timer.cancel()
                }
            }
        } onCancel: {
            gate.resume(.failure(CancellationError()))
        }
    }
}

/// Resumes a continuation at most once; later results are dropped. A result that arrives before
/// the continuation is installed (e.g. cancellation) is delivered when it is installed.
private final class ResumeOnce<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var pending: Result<T, Error>?
    private var finished = false
    private var finishHandler: (() -> Void)?

    func install(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        if let early = pending {
            pending = nil
            lock.unlock()
            continuation.resume(with: early)
            return
        }
        self.continuation = continuation
        lock.unlock()
    }

    func onFinish(_ handler: @escaping () -> Void) {
        lock.lock()
        if finished {
            lock.unlock()
            handler()
            return
        }
        finishHandler = handler
        lock.unlock()
    }

    func resume(_ result: Result<T, Error>) {
        lock.lock()
        guard !finished else { lock.unlock(); return }
        finished = true
        let target = continuation
        continuation = nil
        if target == nil { pending = result }
        let handler = finishHandler
        finishHandler = nil
        lock.unlock()
        target?.resume(with: result)
        handler?()
    }
}
