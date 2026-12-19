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
    /// Latest local success time among the currently enabled providers. Derived, so disabling a
    /// provider or switching sources can never leave a "Synced" time that no visible card backs.
    var lastSuccessfulRefreshAt: Date? {
        enabledProviders.compactMap { states[$0]?.succeededAt }.max()
    }

    private(set) var source: QuotaProvider

    /// When false (e.g. the user has not yet agreed to let CodexBar read their logins), refreshes
    /// do nothing: no provider is asked. Turning it off also stops work in flight.
    /// The app sets this from the stored consent right when it creates the manager (before any
    /// refresh can run), so the app is fail-closed; the default only matters for tests and previews.
    @Published var fetchingAllowed: Bool = true {
        didSet {
            if !fetchingAllowed {
                cancelInFlight()
                generation += 1   // results still on their way are dropped
                // Consent withdrawn: forget what was read with it (the account may differ next time).
                if oldValue { states = [:] }
            }
        }
    }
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
    func refresh(manual: Bool = true) -> Task<Void, Never> {
        if let running = refreshTask { return running }
        guard fetchingAllowed else { return Task {} }

        // Rule 10 (docs/PHASE2_DESIGN.md): automatic refreshes leave providers that need sign-in or
        // whose tool is missing alone for `quietPeriod`, so CodexBar is not asked again and again
        // (and cannot trigger repeated login prompts). A manual refresh always asks every provider.
        let providers = manual ? enabledProviders : enabledProviders.filter { !shouldSkipAutomatically($0) }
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
            await withTaskGroup(of: (AIProvider, Result<UsageSnapshot, QuotaFetchError>).self) { group in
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
                for await (provider, result) in group {
                    self?.apply(result, for: provider, generation: generation)
                }
            }
            self?.finishRefresh(generation: generation)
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
            state.succeededAt = now()
            succeeded = true
        case .failure(.cancelled):
            // A cancelled attempt says nothing about the data: keep the previous snapshot AND the
            // previous error, so a stale value is not promoted back to "fresh".
            break
        case .failure(.authRequired(let message)):
            // Signed out or switched account: the cached values may belong to another account, so
            // they are not shown any more (REQUIREMENTS §5.1). Only the sign-in hint remains.
            state.snapshot = nil
            state.succeededAt = nil
            state.lastError = QuotaFetchError.authRequired(message).sanitized
        case .failure(let error):
            // Keep the last successful snapshot (shown as stale); never synthesize values.
            state.lastError = error.sanitized
        }
        states[provider] = state
        return succeeded
    }

    private func finishRefresh(generation: Int) {
        guard generation == self.generation else { return }
        refreshTask = nil
        isRefreshing = false
    }

    /// How long automatic refreshes skip a provider that needs sign-in or is unavailable.
    var quietPeriod: TimeInterval = 60 * 60

    private func shouldSkipAutomatically(_ provider: AIProvider) -> Bool {
        let state = self.state(for: provider)
        guard let attempted = state.lastAttemptAt else { return false }
        switch state.lastError {
        case .authRequired?, .cliNotInstalled?, .unsupported?:
            return now().timeIntervalSince(attempted) < quietPeriod
        default:
            return false
        }
    }

    private func cancelInFlight() {
        // Order matters (review round 12, P1-2): cancel the tasks FIRST, then bump the source's
        // cancel epoch. A fetch reads the epoch and then checks for cancellation before sending, so
        // it either fails that check or carries an epoch the bump below already stops.
        let hadTask = refreshTask != nil
        refreshTask?.cancel()
        refreshTask = nil
        if hadTask {
            source.cancelAll()   // stop helper work already started
        }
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
                await self.refresh(manual: false).value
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
