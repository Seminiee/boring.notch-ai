//
//  AIUsageManager.swift
//  boringNotch – AI Control Center
//
//  Owns per-provider usage state. All state mutation happens on the MainActor.
//  Providers are fetched concurrently and independently: one failing provider never
//  blocks or clears another.
//

import Combine
import Foundation

@MainActor
final class AIUsageManager: ObservableObject {
    @Published private(set) var states: [AIProvider: ProviderUsageState] = [:]
    @Published private(set) var enabledProviders: [AIProvider]
    @Published private(set) var isRefreshing: Bool = false
    /// Completion time of the last refresh cycle in which at least one provider succeeded.
    @Published private(set) var lastSuccessfulRefreshAt: Date?

    private(set) var source: QuotaProvider
    var isFixtureSource: Bool { source.isFixture }

    private var refreshTask: Task<Void, Never>?
    private var autoRefreshTask: Task<Void, Never>?
    /// Incremented whenever the source or provider set changes; results from older generations are dropped.
    private var generation: Int = 0
    private let now: () -> Date

    init(source: QuotaProvider, enabledProviders: [AIProvider] = AIProvider.allCases, now: @escaping () -> Date = Date.init) {
        self.source = source
        self.enabledProviders = enabledProviders
        self.now = now
    }

    func state(for provider: AIProvider) -> ProviderUsageState {
        states[provider] ?? ProviderUsageState()
    }

    // MARK: - Configuration

    /// Swaps the data source. Cached snapshots from the previous source are discarded so values
    /// from one source/account are never shown as if they came from another.
    func setSource(_ newSource: QuotaProvider) {
        cancelInFlight()
        generation += 1
        source = newSource
        states = [:]
        lastSuccessfulRefreshAt = nil
    }

    func setEnabledProviders(_ providers: [AIProvider]) {
        let ordered = AIProvider.allCases.filter(providers.contains)
        guard ordered != enabledProviders else { return }
        cancelInFlight()
        generation += 1
        enabledProviders = ordered
        for provider in AIProvider.allCases where !ordered.contains(provider) {
            states[provider] = nil
        }
    }

    // MARK: - Refresh

    /// Starts a refresh of all enabled providers. Calls while a refresh is running are coalesced
    /// into the running one (returns the same task).
    @discardableResult
    func refresh() -> Task<Void, Never> {
        if let running = refreshTask { return running }

        let providers = enabledProviders
        let source = self.source
        let generation = self.generation
        let startedAt = now()

        for provider in providers {
            var state = self.state(for: provider)
            state.isRefreshing = true
            state.lastAttemptAt = startedAt
            states[provider] = state
        }
        isRefreshing = !providers.isEmpty

        let task = Task { [weak self] in
            let anySucceeded = await withTaskGroup(of: (AIProvider, Result<UsageSnapshot, QuotaFetchError>).self, returning: Bool.self) { group in
                for provider in providers {
                    group.addTask {
                        do {
                            let snapshot = try await source.fetchUsage(for: provider)
                            return (provider, .success(snapshot))
                        } catch let error as QuotaFetchError {
                            return (provider, .failure(error))
                        } catch is CancellationError {
                            return (provider, .failure(.cancelled))
                        } catch {
                            return (provider, .failure(.providerFailure(String(describing: type(of: error)))))
                        }
                    }
                }
                var anySuccess = false
                for await (provider, result) in group {
                    if self?.apply(result, for: provider, generation: generation) == true {
                        anySuccess = true
                    }
                }
                return anySuccess
            }
            self?.finishRefresh(generation: generation, anySuccess: anySucceeded)
        }
        refreshTask = task
        return task
    }

    /// Applies one provider result. Returns `true` only for an accepted, fresh snapshot.
    @discardableResult
    private func apply(_ result: Result<UsageSnapshot, QuotaFetchError>, for provider: AIProvider, generation: Int) -> Bool {
        guard generation == self.generation, enabledProviders.contains(provider) else { return false }
        var state = self.state(for: provider)
        state.isRefreshing = false
        var succeeded = false
        switch result {
        case .success(let snapshot):
            // Defensive: drop snapshots that claim to be for another provider.
            guard snapshot.provider == provider else {
                state.lastError = .invalidResponse("Provider mismatch")
                break
            }
            state.snapshot = snapshot
            state.lastError = nil
            succeeded = true
        case .failure(.cancelled):
            // A cancelled attempt says nothing about the data: keep the previous snapshot AND the
            // previous error, so a stale value is not promoted back to "fresh".
            break
        case .failure(let error):
            // Keep the last successful snapshot (shown as stale); never synthesize values.
            state.lastError = error.sanitized
        }
        states[provider] = state
        return succeeded
    }

    private func finishRefresh(generation: Int, anySuccess: Bool) {
        guard generation == self.generation else { return }
        refreshTask = nil
        isRefreshing = false
        // Only a success in THIS cycle moves the "last synced" time forward.
        if anySuccess { lastSuccessfulRefreshAt = now() }
    }

    private func cancelInFlight() {
        refreshTask?.cancel()
        refreshTask = nil
        isRefreshing = false
        for (provider, var state) in states where state.isRefreshing {
            state.isRefreshing = false
            states[provider] = state
        }
    }

    // MARK: - Auto refresh

    /// (Re)starts periodic refresh. An immediate refresh is triggered first.
    func startAutoRefresh(interval: Duration) {
        stopAutoRefresh()
        guard interval > .zero else { return }
        autoRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.refresh().value
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
            }
        }
    }

    func stopAutoRefresh() {
        autoRefreshTask?.cancel()
        autoRefreshTask = nil
    }

    /// Cancels everything (e.g. feature disabled or app terminating).
    func shutdown() {
        stopAutoRefresh()
        cancelInFlight()
        generation += 1
    }

    var isAutoRefreshing: Bool { autoRefreshTask != nil }
}
