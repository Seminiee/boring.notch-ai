//
//  AISettingsView.swift
//  boringNotch – AI Control Center
//

import Defaults
import SwiftUI

struct AISettingsView: View {
    @Default(.aiControlCenterEnabled) private var enabled
    @Default(.aiRefreshInterval) private var refreshInterval
    @Default(.aiCodexBarPath) private var codexBarPath
    @Default(.aiUsageSource) private var usageSource

    @State private var codexBarStatus: String = "Checking…"
    @State private var pathDraft: String = ""
    /// Only the result of the latest Check is shown (an older, slower check must not overwrite it).
    @State private var checkToken = 0

    @ObservedObject private var manager = AIControlCenterController.shared.manager

    var body: some View {
        Form {
            Section {
                Defaults.Toggle(key: .aiControlCenterEnabled) {
                    Text("Enable AI Control Center")
                }
            } footer: {
                Text("Adds an AI tab to the open notch. Music, calendar, shelf and HUD are unchanged.")
            }

            Section {
                ForEach(AIProvider.allCases) { provider in
                    Defaults.Toggle(key: provider.enabledKey) {
                        HStack(spacing: 6) {
                            Circle().fill(AITheme.accent(for: provider)).frame(width: 8, height: 8)
                            Text(provider.displayName)
                        }
                    }
                }
            } header: {
                Text("Providers")
            }
            .disabled(!enabled)

            Section {
                Picker("Refresh every", selection: $refreshInterval) {
                    ForEach(AIRefreshInterval.allCases) { interval in
                        Text(interval.displayName).tag(interval)
                    }
                }
                HStack {
                    Button("Refresh now") { manager.refresh() }
                        .disabled(manager.isRefreshing || !manager.fetchingAllowed)
                        .help(manager.fetchingAllowed ? "" : "Allow access first (Usage source below)")
                    Spacer()
                    if let date = manager.lastSuccessfulRefreshAt {
                        Text("Last synced \(date.formatted(date: .abbreviated, time: .shortened))")
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Not synced yet").foregroundStyle(.secondary)
                    }
                }
            } header: {
                Text("Refresh")
            }
            .disabled(!enabled)

            Section {
                Picker("Read usage with", selection: $usageSource) {
                    ForEach(AIUsageSource.allCases) { source in
                        Text(source.displayName).tag(source)
                    }
                }
                if usageSource == .codexBar {
                    HStack {
                        Text("CodexBar")
                        Spacer()
                        Text(codexBarStatus).foregroundStyle(.secondary)
                        Button("Check") { checkCodexBar(candidate: pathDraft) }
                    }
                    TextField("CodexBarCLI path (optional)", text: $pathDraft, prompt: Text("/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI"))
                        .onSubmit { checkCodexBar(candidate: pathDraft) }
                }
                Defaults.Toggle(key: usageSource.consentKey) {
                    Text(usageSource == .builtIn ? "Allow this app to read my sign-ins to fetch usage"
                                                 : "Allow CodexBar to read my sign-ins to fetch usage")
                }
                .id(usageSource)   // rebind the toggle when the source changes
            } header: {
                Text("Usage source")
            } footer: {
                switch usageSource {
                case .builtIn:
                    Text("This app's helper reads each service's own sign-in on this Mac (Codex CLI login file, Claude Code's Keychain item, the agy CLI) and asks that service for your limits. Tokens are only read and sent only to that service. When Claude's sign-in expires, Claude Code itself is run to renew it (no model call); for the others, run that tool once.")
                case .codexBar:
                    Text("Usage is read by the CodexBar app's command-line tool, run by this app's helper. Sign in to each service on this Mac (CodexBar reuses those logins). boring.notch never stores or copies tokens or cookies; only a CodexBarCLI signed by CodexBar's developer is run.")
                }
            }
            .onAppear {
                pathDraft = Self.abbreviatingHome(codexBarPath)
                if usageSource == .codexBar { checkCodexBar(candidate: codexBarPath) }
            }
            .onChange(of: usageSource) { _, source in
                if source == .codexBar { checkCodexBar(candidate: codexBarPath) }
            }
            .disabled(!enabled)
        }
        .navigationTitle("AI")
    }
}

extension AISettingsView {
    /// Shows the home folder as "~" (the runner expands it again).
    static func abbreviatingHome(_ path: String) -> String {
        let home = NSHomeDirectory()
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }

    /// Verifies `candidate` and saves it only if it is a verified CodexBarCLI (or empty = default
    /// locations). A failed path is not saved, so the working path stays in use.
    private func checkCodexBar(candidate: String) {
        checkToken += 1
        let token = checkToken
        codexBarStatus = "Checking…"
        let path = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            let version = await XPCHelperClient.shared.codexBarVersion(executablePath: path.isEmpty ? nil : path)
            guard token == checkToken else { return }   // a newer check started meanwhile
            if path.isEmpty {
                // Clearing the field always returns to the standard install locations.
                if !codexBarPath.isEmpty { codexBarPath = "" }
                codexBarStatus = version.map { "\($0) · verified" } ?? "Not found"
            } else if let version {
                codexBarStatus = "\(version) · verified"
                if codexBarPath != path { codexBarPath = path }
            } else {
                codexBarStatus = "Not found (path not saved)"
            }
        }
    }
}

#Preview {
    AISettingsView()
}
