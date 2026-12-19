//
//  BoringNotchXPCHelperProtocol.swift
//  BoringNotchXPCHelper
//
//  Created by Alexander on 2025-11-16.
//

import Foundation

/// The protocol that this service will vend as its API. This protocol will also need to be visible to the process hosting the service.
@objc protocol BoringNotchXPCHelperProtocol {
    func isAccessibilityAuthorized(with reply: @escaping (Bool) -> Void)
    func requestAccessibilityAuthorization()
    func ensureAccessibilityAuthorization(_ promptIfNeeded: Bool, with reply: @escaping (Bool) -> Void)
    // Keyboard backlight / CoreBrightness access (performed by the helper)
    func isKeyboardBrightnessAvailable(with reply: @escaping (Bool) -> Void)
    func currentKeyboardBrightness(with reply: @escaping (NSNumber?) -> Void)
    func setKeyboardBrightness(_ value: Float, with reply: @escaping (Bool) -> Void)
    // Screen brightness access (performed by the helper)
    func isScreenBrightnessAvailable(with reply: @escaping (Bool) -> Void)
    func currentScreenBrightness(with reply: @escaping (NSNumber?) -> Void)
    func setScreenBrightness(_ value: Float, with reply: @escaping (Bool) -> Void)
    // AI Control Center (fork): run the CodexBar CLI outside the app sandbox.
    // reply(stdout, exitCode, CodexBarRunStatus raw value). See docs/PHASE2_DESIGN.md.
    // `epoch`: the app's cancel epoch when the request was made (see cancelCodexBarRuns).
    func runCodexBarUsage(_ providerID: String, executablePath: String?, epoch: Int, with reply: @escaping (Data?, Int32, Int) -> Void)
    // reply(version string such as "CodexBar 0.85.0", or nil if not found / not verified)
    func codexBarVersion(_ executablePath: String?, with reply: @escaping (String?) -> Void)
    // Built-in usage source (no CodexBar): same reply shape as runCodexBarUsage; stdout is
    // CodexBar-shaped JSON produced by the helper (NativeUsageFetcher).
    func fetchNativeUsage(_ providerID: String, epoch: Int, with reply: @escaping (Data?, Int32, Int) -> Void)
    // Stop usage requests (CodexBar runs and built-in fetches) with an epoch smaller than `epoch`.
    func cancelCodexBarRuns(before epoch: Int)
}

