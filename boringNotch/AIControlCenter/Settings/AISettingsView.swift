//
//  AISettingsView.swift
//  boringNotch – AI Control Center
//

import Defaults
import SwiftUI

struct AISettingsView: View {
    @Default(.aiControlCenterEnabled) private var enabled
    @Default(.aiRefreshInterval) private var refreshInterval
    @Default(.aiDataSource) private var dataSource
    @Default(.aiFixtureScenario) private var fixtureScenario
    @Default(.aiCodexBarPath) private var codexBarPath

    @State private var codexBarStatus: String = "Checking…"
    @State private var pathDraft: String = ""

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
                        .disabled(manager.isRefreshing)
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
                Picker("Data source", selection: $dataSource) {
                    ForEach(AIDataSource.allCases, id: \.self) { source in
                        Text(source.displayName).tag(source)
                    }
                }
                if dataSource == .codexBar {
                    HStack {
                        Text("CodexBar")
                        Spacer()
                        Text(codexBarStatus).foregroundStyle(.secondary)
                        Button("Check") { codexBarPath = pathDraft; checkCodexBar() }
                    }
                    TextField("CodexBarCLI path (optional)", text: $pathDraft, prompt: Text("/Applications/CodexBar.app/Contents/Helpers/CodexBarCLI"))
                        .onSubmit { codexBarPath = pathDraft; checkCodexBar() }
                } else {
                    Picker("Sample scenario", selection: $fixtureScenario) {
                        ForEach(FixtureScenario.allCases, id: \.self) { scenario in
                            Text(scenario.displayName).tag(scenario)
                        }
                    }
                }
            } header: {
                Text("Data source")
            } footer: {
                Text(dataSource == .codexBar
                     ? "Usage is read by the CodexBar app's command-line tool, run by this app's helper. Sign in to each service on this Mac (CodexBar reuses those logins). boring.notch never stores or copies tokens or cookies; only a CodexBarCLI signed by CodexBar's developer is run."
                     : "Sample data is synthetic and labelled \"SAMPLE DATA\" in the notch.")
            }
            .onAppear {
                pathDraft = codexBarPath
                checkCodexBar()
            }
            .disabled(!enabled)
        }
        .navigationTitle("AI")
    }
}

extension AISettingsView {
    private func checkCodexBar() {
        codexBarStatus = "Checking…"
        let path = codexBarPath.trimmingCharacters(in: .whitespacesAndNewlines)
        Task { @MainActor in
            let version = await XPCHelperClient.shared.codexBarVersion(executablePath: path.isEmpty ? nil : path)
            codexBarStatus = version.map { "\($0) · verified" } ?? "Not found"
        }
    }
}

#Preview {
    AISettingsView()
}
