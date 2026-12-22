//
//  BoringNotchXPCHelper.swift
//  BoringNotchXPCHelper
//
//  Created by Alexander on 2025-11-16.
//

import Foundation
import ApplicationServices
import IOKit
import CoreGraphics

class BoringNotchXPCHelper: NSObject, BoringNotchXPCHelperProtocol {

    // MARK: - AI Control Center (fork)

    private let codexBarRunner = CodexBarProcessRunner()
    private let nativeFetcher: NativeUsageFetcher = {
        let fetcher = NativeUsageFetcher()
        fetcher.onRenewal = { BoringNotchXPCHelper.appendLog("claude-renewal \($0)") }
        return fetcher
    }()

    /// Built-in source (no CodexBar): CodexBar-shaped JSON with numbers and fixed codes only.
    @objc func fetchNativeUsage(_ providerID: String, epoch: Int, with reply: @escaping (Data?, Int32, Int) -> Void) {
        let fetcher = nativeFetcher
        DispatchQueue.global(qos: .utility).async {
            let started = Date()
            let result = fetcher.fetch(providerID: providerID, epoch: epoch)
            let loggedID = CodexBarProcessRunner.allowedProviders.contains(providerID) ? providerID : "invalid"
            Self.recordRun(providerID: loggedID, source: "builtin", result: result, seconds: Date().timeIntervalSince(started))
            reply(result.stdout, result.exitCode, result.status.rawValue)
        }
    }

    @objc func runCodexBarUsage(_ providerID: String, executablePath: String?, epoch: Int, with reply: @escaping (Data?, Int32, Int) -> Void) {
        let runner = codexBarRunner
        DispatchQueue.global(qos: .utility).async {
            let started = Date()
            let result = runner.runUsage(providerID: providerID, customPath: executablePath, epoch: epoch)
            // Only the three known ids are logged as-is; anything else (rejected anyway) as "invalid".
            let loggedID = CodexBarProcessRunner.allowedProviders.contains(providerID) ? providerID : "invalid"
            Self.recordRun(providerID: loggedID, source: "codexbar", result: result, seconds: Date().timeIntervalSince(started))
            reply(result.stdout, result.exitCode, result.status.rawValue)
        }
    }

    /// Diagnostics: run METADATA only (time, provider, status, exit code, duration, output size).
    /// Never the output itself, so no account data. ~/Library/Logs/BoringNotchAI/helper-runs.log
    /// (folder 700, file 600, trimmed to the last 2000 lines).
    private static let runLogQueue = DispatchQueue(label: "boringnotch.ai.runlog")

    /// Keyword CATEGORIES found in an error payload (never the text itself).
    private static func errorHints(_ stdout: Data) -> String {
        guard let array = try? JSONSerialization.jsonObject(with: stdout) as? [[String: Any]],
              let error = array.first?["error"] as? [String: Any] else { return "none" }
        let rawKind = (error["kind"] as? String) ?? ""
        // Built-in source: its error codes are fixed values, safe to log as-is (allowlisted here too).
        if rawKind == "native" {
            let code = (error["code"] as? String) ?? ""
            let known = ["not_signed_in", "sign_in_expired", "unauthorized", "rate_limited", "network", "timeout",
                         "server", "bad_response", "api_key_login", "tool_missing", "tool_failed", "renew_failed", "login_expired"]
            return "native:" + (known.contains(code) ? code : "other")
        }
        let text = ((error["message"] as? String) ?? "").lowercased()
        let kind = ["provider", "args"].contains(rawKind) ? rawKind : "other"   // fixed values only
        let buckets: [(String, [String])] = [
            ("auth", ["login", "logged in", "sign in", "auth", "unauthorized", "expired"]),
            ("cookie", ["cookie", "browser", "safari", "chrome"]),
            ("keychain", ["keychain", "safe storage"]),
            ("permission", ["permission", "denied", "not permitted", "operation not", "sandbox", "full disk"]),
            ("missing", ["not found", "no such", "not installed", "missing"]),
            ("network", ["network", "timed out", "timeout", "offline", "connection"]),
        ]
        let hits = buckets.filter { _, words in words.contains(where: text.contains) }.map(\.0)
        return "kind:\(kind)," + (hits.isEmpty ? "other" : hits.joined(separator: "+"))
    }
    private static func recordRun(providerID: String, source: String, result: CodexBarRunResult, seconds: TimeInterval) {
        appendLog("provider=\(providerID) source=\(source) status=\(result.status) exit=\(result.exitCode) seconds=\(String(format: "%.1f", seconds)) stdoutBytes=\(result.stdout.count) errorHints=\(errorHints(result.stdout))")
    }

    /// One metadata-only line, time-stamped.
    static func appendLog(_ text: String) {
        runLogQueue.async {
            let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/BoringNotchAI")
            let file = dir.appendingPathComponent("helper-runs.log")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            var lines = ((try? String(contentsOf: file, encoding: .utf8)) ?? "").split(separator: "\n", omittingEmptySubsequences: true).map(String.init)
            lines.append("\(ISO8601DateFormatter().string(from: Date())) \(text)")
            let kept = lines.suffix(2000).joined(separator: "\n") + "\n"
            try? kept.write(to: file, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        }
    }

    /// Stops usage requests of both sources (CodexBar runs and built-in fetches) older than `epoch`.
    @objc func cancelCodexBarRuns(before epoch: Int) {
        codexBarRunner.cancel(before: epoch)
        nativeFetcher.cancel(before: epoch)
    }

    /// Not part of the XPC protocol: used when the app's connection is invalidated.
    func cancelAllCodexBarRuns() {
        codexBarRunner.cancelAll()
        nativeFetcher.cancelAll()
    }

    @objc func codexBarVersion(_ executablePath: String?, with reply: @escaping (String?) -> Void) {
        let runner = codexBarRunner
        DispatchQueue.global(qos: .utility).async {
            reply(runner.version(customPath: executablePath))
        }
    }
    
    @objc func isAccessibilityAuthorized(with reply: @escaping (Bool) -> Void) {
        reply(AXIsProcessTrusted())
    }

    @objc func requestAccessibilityAuthorization() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        AXIsProcessTrustedWithOptions(options)
    }

    @objc func ensureAccessibilityAuthorization(_ promptIfNeeded: Bool, with reply: @escaping (Bool) -> Void) {
        if AXIsProcessTrusted() {
            reply(true)
            return
        }

        if promptIfNeeded {
            requestAccessibilityAuthorization()
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            reply(AXIsProcessTrusted())
        }
    }
    
    private class KeyboardBrightnessClient {
        private static let keyboardID: UInt64 = 1
        private var clientInstance: NSObject?
        private let getSelector = NSSelectorFromString("brightnessForKeyboard:")
        private let setSelector = NSSelectorFromString("setBrightness:forKeyboard:")

        init() {
            var loaded = false
            let bundlePaths = [
                "/System/Library/PrivateFrameworks/CoreBrightness.framework",
                "/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness"
            ]
            for path in bundlePaths where !loaded {
                if let bundle = Bundle(path: path) {
                    loaded = bundle.load()
                }
            }
            if loaded, let cls = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type {
                clientInstance = cls.init()
            }
        }

        var isAvailable: Bool { clientInstance != nil }

        func currentBrightness() -> Float? {
            guard let clientInstance,
                  let fn: BrightnessGetter = methodIMP(on: clientInstance, selector: getSelector, as: BrightnessGetter.self)
            else { return nil }
            return fn(clientInstance, getSelector, Self.keyboardID)
        }

        func setBrightness(_ value: Float) -> Bool {
            guard let clientInstance,
                  let fn: BrightnessSetter = methodIMP(on: clientInstance, selector: setSelector, as: BrightnessSetter.self)
            else { return false }
            return fn(clientInstance, setSelector, value, Self.keyboardID).boolValue
        }

        private typealias BrightnessGetter = @convention(c) (NSObject, Selector, UInt64) -> Float
        private typealias BrightnessSetter = @convention(c) (NSObject, Selector, Float, UInt64) -> ObjCBool

        private func methodIMP<T>(on object: NSObject, selector: Selector, as type: T.Type) -> T? {
            guard let cls = object_getClass(object),
                  let method = class_getInstanceMethod(cls, selector)
            else { return nil }
            let imp = method_getImplementation(method)
            return unsafeBitCast(imp, to: type)
        }
    }

    private static let keyboardClient = KeyboardBrightnessClient()

    @objc func isKeyboardBrightnessAvailable(with reply: @escaping (Bool) -> Void) {
        reply(Self.keyboardClient.isAvailable)
    }

    @objc func currentKeyboardBrightness(with reply: @escaping (NSNumber?) -> Void) {
        reply(Self.keyboardClient.currentBrightness().map { NSNumber(value: $0) })
    }

    @objc func setKeyboardBrightness(_ value: Float, with reply: @escaping (Bool) -> Void) {
        reply(Self.keyboardClient.setBrightness(value))
    }
    // MARK: - Screen Brightness (moved from client app into helper)

    @objc func isScreenBrightnessAvailable(with reply: @escaping (Bool) -> Void) {
        var b: Float = 0
        reply(displayServicesGetBrightness(displayID: CGMainDisplayID(), out: &b) || ioServiceFor(displayID: CGMainDisplayID()) != nil)
    }

    @objc func currentScreenBrightness(with reply: @escaping (NSNumber?) -> Void) {
        var b: Float = 0
        if displayServicesGetBrightness(displayID: CGMainDisplayID(), out: &b) {
            reply(NSNumber(value: b))
            return
        }
        if let io = ioServiceFor(displayID: CGMainDisplayID()) {
            var level: Float = 0
            if IODisplayGetFloatParameter(io, 0, kIODisplayBrightnessKey as CFString, &level) == kIOReturnSuccess {
                IOObjectRelease(io)
                reply(NSNumber(value: level))
                return
            }
            IOObjectRelease(io)
        }
        reply(nil)
    }

    @objc func setScreenBrightness(_ value: Float, with reply: @escaping (Bool) -> Void) {
        let clamped = max(0, min(1, value))
        if displayServicesSetBrightness(displayID: CGMainDisplayID(), value: clamped) {
            reply(true)
            return
        }
        if let io = ioServiceFor(displayID: CGMainDisplayID()) {
            let ok = IODisplaySetFloatParameter(io, 0, kIODisplayBrightnessKey as CFString, clamped) == kIOReturnSuccess
            IOObjectRelease(io)
            reply(ok)
            return
        }
        reply(false)
    }

    // MARK: - Private helpers for DisplayServices / IOKit access
    private func displayServicesGetBrightness(displayID: CGDirectDisplayID, out: inout Float) -> Bool {
        guard let sym = dlsym(DisplayServicesHandle.handle, "DisplayServicesGetBrightness") else { return false }
        typealias Fn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
        let fn = unsafeBitCast(sym, to: Fn.self)
        var tmp: Float = 0
        let r = fn(displayID, &tmp)
        if r == 0 { out = tmp; return true }
        return false
    }

    private func displayServicesSetBrightness(displayID: CGDirectDisplayID, value: Float) -> Bool {
        guard let sym = dlsym(DisplayServicesHandle.handle, "DisplayServicesSetBrightness") else { return false }
        typealias Fn = @convention(c) (CGDirectDisplayID, Float) -> Int32
        let fn = unsafeBitCast(sym, to: Fn.self)
        return fn(displayID, value) == 0
    }

    private func ioServiceFor(displayID: CGDirectDisplayID) -> io_service_t? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IODisplayConnect"), &iterator) == kIOReturnSuccess else { return nil }
        defer { IOObjectRelease(iterator) }

        while case let service = IOIteratorNext(iterator), service != 0 {
            let info = IODisplayCreateInfoDictionary(service, 0).takeRetainedValue() as NSDictionary
            if let vendorID = info[kDisplayVendorID] as? UInt32,
               let productID = info[kDisplayProductID] as? UInt32,
               vendorID == CGDisplayVendorNumber(displayID),
               productID == CGDisplayModelNumber(displayID) {
                return service
            }
            IOObjectRelease(service)
        }
        return nil
    }

    // MARK: - Helper handle for private framework
    private enum DisplayServicesHandle {
        static let handle: UnsafeMutableRawPointer? = {
            let paths = [
                "/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices",
                "/System/Library/PrivateFrameworks/DisplayServices.framework/Versions/Current/DisplayServices"
            ]
            for p in paths {
                if let h = dlopen(p, RTLD_LAZY) { return h }
            }
            return nil
        }()
    }
}
