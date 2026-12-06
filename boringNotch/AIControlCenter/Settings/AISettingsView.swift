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
                        .help(manager.fetchingAllowed ? "" : "Allow CodexBar access first (Usage source below)")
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
                HStack {
                    Text("CodexBar")
                    Spacer()
                    Text(codexBarStatus).foregroundStyle(.secondary)
                    Button("Check") { checkCodexBar(candidate: pathDraft) }
                }
                TextField("CodexBarCLI path (optional)", text: $pathDraft, prompt: Text("/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI"))
                    .onSubmit { checkCodexBar(candidate: pathDraft) }
                Defaults.Toggle(key: .aiCodexBarConsent) {
                    Text("Allow CodexBar to read my sign-ins to fetch usage")
                }
            } header: {
                Text("Usage source")
            } footer: {
                Text("Usage is read by the CodexBar app's command-line tool, run by this app's helper. Sign in to each service on this Mac (CodexBar reuses those logins). boring.notch never stores or copies tokens or cookies; only a CodexBarCLI signed by CodexBar's developer is run.")
            }
            .onAppear {
                pathDraft = codexBarPath
                checkCodexBar(candidate: codexBarPath)
            }
            .disabled(!enabled)
        }
        .navigationTitle("AI")
    }
}

extension AISettingsView {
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
            if let version {
                codexBarStatus = "\(version) · verified"
                if codexBarPath != path { codexBarPath = path }
            } else {
                codexBarStatus = path.isEmpty ? "Not found" : "Not found (path not saved)"
            }
        }
    }
}

#Preview {
    AISettingsView()
}
