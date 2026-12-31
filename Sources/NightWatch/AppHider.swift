import AppKit
import ApplicationServices
import NightWatchCore

/// No event taps, input synthesis, process signals, or private window-server APIs.
@MainActor
final class AppHider {
    private var attempts = HideAttempts<pid_t>()
    private var firstRequest: [pid_t: TimeInterval] = [:]
    private var observations: [pid_t: [String: Any]] = [:]

    func reset() { attempts = HideAttempts(); firstRequest = [:]; observations = [:] }
    func cancel(_ pid: pid_t) { attempts.cancel(pid); firstRequest[pid] = nil; observations[pid] = nil }
    func retainApplications(_ pids: Set<pid_t>) {
        attempts.retain(pids)
        firstRequest = firstRequest.filter { pids.contains($0.key) }
        observations = observations.filter { pids.contains($0.key) }
    }

    @discardableResult
    func hide(_ application: NSRunningApplication, visibleOwners: Set<pid_t>, verify: Bool = false) -> HideProgress {
        let pid = application.processIdentifier
        if application.isTerminated { cancel(pid); return .hidden }
        if application.isHidden && !visibleOwners.contains(pid) && !attempts.contains(pid) && !verify {
            cancel(pid)
            return .hidden
        }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.05)
        let windows = appWindows(ax)
        let scanStarted = ProcessInfo.processInfo.systemUptime
        var fullScreen: [AXUIElement] = []
        var minimizedCount = 0
        var scannedCount = 0
        for window in windows {
            if ProcessInfo.processInfo.systemUptime - scanStarted > 0.1 { break }
            scannedCount += 1
            if boolean(window, "AXFullScreen") == true { fullScreen.append(window) }
            if boolean(window, kAXMinimizedAttribute) == true { minimizedCount += 1 }
        }
        let axHidden = boolean(ax, kAXHiddenAttribute)
        let hidden = application.isHidden || axHidden == true
        let uptime = ProcessInfo.processInfo.systemUptime
        let allMinimized = !windows.isEmpty && scannedCount == windows.count && minimizedCount == windows.count
        let decision = attempts.step(pid, at: uptime, appHidden: hidden,
                                    visibleWindows: visibleOwners.contains(pid), fullScreenWindows: !fullScreen.isEmpty,
                                    windowsMinimized: allMinimized)
        var observation: [String: Any] = ["applicationHidden": application.isHidden,
                                         "accessibilityHidden": axHidden.map { $0 as Any } ?? NSNull(),
                                         "active": application.isActive, "visibleWindows": visibleOwners.contains(pid),
                                         "windowCount": windows.count, "scannedCount": scannedCount,
                                         "minimizedCount": minimizedCount, "fullScreenCount": fullScreen.count]
        if decision.exitFullScreen {
            // Set false explicitly: toggling or pressing Escape could re-enter fullscreen
            // or dismiss an unrelated dialog when retries race with the animation.
            for window in fullScreen {
                AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
            }
        }
        if decision.requestHide {
            if firstRequest[pid] == nil { firstRequest[pid] = uptime }
            // Try both public APIs. AX success acknowledges the request, not the
            // resulting visibility; AppKit must not be skipped on that basis.
            let error = AXUIElementSetAttributeValue(ax, kAXHiddenAttribute as CFString, kCFBooleanTrue)
            observation["hideRequestError"] = error.rawValue
            observation["appKitHideAccepted"] = application.hide()
            // Some app windows resist app-wide hiding. Minimize them as a bounded
            // fallback, preserving all documents; verify visibility on a later tick.
            if uptime - firstRequest[pid]! >= 1 {
                let fallbackStarted = ProcessInfo.processInfo.systemUptime
                for window in windows {
                    if ProcessInfo.processInfo.systemUptime - fallbackStarted > 0.1 { break }
                    if boolean(window, "AXFullScreen") != true {
                        AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
                    }
                }
            }
        }
        observations[pid] = observation
        if decision.progress == .hidden { firstRequest[pid] = nil }
        return decision.progress
    }

    func failureDiagnostic(for application: NSRunningApplication) -> [String: Any] {
        var value = observations[application.processIdentifier] ?? [:]
        value["bundleIdentifier"] = application.bundleIdentifier ?? "unknown"
        value["accessibilityGranted"] = AXIsProcessTrusted()
        return value
    }

    private func boolean(_ element: AXUIElement, _ attribute: String) -> Bool? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success else { return nil }
        return result as? Bool
    }

    private func appWindows(_ application: AXUIElement) -> [AXUIElement] {
        var result: [AXUIElement] = []
        // Some applications expose the focused fullscreen window only through this attribute.
        for attribute in [kAXFocusedWindowAttribute, kAXMainWindowAttribute] {
            var value: CFTypeRef?
            if AXUIElementCopyAttributeValue(application, attribute as CFString, &value) == .success,
               let value, CFGetTypeID(value) == AXUIElementGetTypeID() {
                let window = unsafeBitCast(value, to: AXUIElement.self)
                if !result.contains(where: { CFEqual($0, window) }) { result.append(window) }
            }
        }
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
           let windows = value as? [AXUIElement] {
            for window in windows where !result.contains(where: { CFEqual($0, window) }) { result.append(window) }
        }
        for window in result { AXUIElementSetMessagingTimeout(window, 0.05) }
        return result
    }

    func visibleOwners() -> Set<pid_t>? {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        return Set(windows.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int, layer < 20,
                  let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32 else { return nil }
            return pid
        })
    }
}
