//
//  SettingsRouter.swift
//  boringNotch – AI Control Center
//
//  Lets in-notch buttons open a specific settings pane.
//
//  A request is delivered exactly once: live subscribers get it through `requests`, and a
//  settings view that appears later picks it up with `consumePendingTab()`. (An earlier
//  `@Published` version could replay a consumed request, because `@Published` emits before
//  storing the new value.)
//

import Combine
import Foundation

@MainActor
final class SettingsRouter {
    static let shared = SettingsRouter()

    /// Emits when a tab is requested. Subscribers should call `consumePendingTab()`.
    let requests = PassthroughSubject<Void, Never>()
    private var pendingTab: String?

    init() {}

    func request(_ tab: String) {
        pendingTab = tab
        requests.send(())
    }

    /// Returns the pending tab once, then clears it.
    func consumePendingTab() -> String? {
        defer { pendingTab = nil }
        return pendingTab
    }
}
