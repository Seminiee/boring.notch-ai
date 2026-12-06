//
//  SoftwareUpdater.swift
//  boringNotch
//
//  Created by Richard Kunkli on 09/08/2024.
//

import SwiftUI
import Sparkle

final class CheckForUpdatesViewModel: ObservableObject {
    @Published var canCheckForUpdates = false

    init(updater: SPUUpdater) {
        updater.publisher(for: \.canCheckForUpdates)
            .assign(to: &$canCheckForUpdates)
    }
}

struct CheckForUpdatesView: View {
    @ObservedObject private var checkForUpdatesViewModel: CheckForUpdatesViewModel
    private let updater: SPUUpdater
    
    init(updater: SPUUpdater) {
        self.updater = updater
        
        // Create our view model for our CheckForUpdatesView
        self.checkForUpdatesViewModel = CheckForUpdatesViewModel(updater: updater)
    }
    
    var body: some View {
        Button("Check for Updates…", action: updater.checkForUpdates)
            .disabled(!checkForUpdatesViewModel.canCheckForUpdates)
    }
}

struct UpdaterSettingsView: View {
    private let updater: SPUUpdater
    
    @State private var automaticallyChecksForUpdates: Bool
    @State private var automaticallyDownloadsUpdates: Bool
    // Fork: the updater is never started (see boringNotchApp.swift), so canCheckForUpdates stays false.
    @ObservedObject private var updaterState: CheckForUpdatesViewModel

    init(updater: SPUUpdater) {
        self.updater = updater
        self.automaticallyChecksForUpdates = updater.automaticallyChecksForUpdates
        self.automaticallyDownloadsUpdates = updater.automaticallyDownloadsUpdates
        self.updaterState = CheckForUpdatesViewModel(updater: updater)
    }

    var body: some View {
        Section {
            // When the updater is not running, show both toggles as off: a stored "on" from an earlier
            // build would otherwise look active while nothing ever checks.
            Toggle("Automatically check for updates", isOn: Binding(
                get: { updaterState.canCheckForUpdates && automaticallyChecksForUpdates },
                set: { automaticallyChecksForUpdates = $0 }
            ))
                .onChange(of: automaticallyChecksForUpdates) { _, newValue in
                    updater.automaticallyChecksForUpdates = newValue
                }
                .disabled(!updaterState.canCheckForUpdates)

            Toggle("Automatically download updates", isOn: Binding(
                get: { updaterState.canCheckForUpdates && automaticallyDownloadsUpdates },
                set: { automaticallyDownloadsUpdates = $0 }
            ))
                .disabled(!automaticallyChecksForUpdates || !updaterState.canCheckForUpdates)
                .onChange(of: automaticallyDownloadsUpdates) { _, newValue in
                    updater.automaticallyDownloadsUpdates = newValue
                }
        } header: {
            HStack {
                Text("Software updates")
            }
        } footer: {
            if !updaterState.canCheckForUpdates {
                Text("In-app updates are turned off in this fork. Pull upstream changes with git instead.")
            }
        }
    }
}
