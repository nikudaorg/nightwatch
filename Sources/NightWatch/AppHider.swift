import AppKit
import ApplicationServices
import NightWatchCore

/// No event taps, input synthesis, process signals, or private window-server APIs.
@MainActor
final class AppHider {
    private var attempts = HideAttempts<pid_t>()

    func reset() { attempts = HideAttempts() }
    func cancel(_ pid: pid_t) { attempts.cancel(pid) }
    func retainApplications(_ pids: Set<pid_t>) {
        attempts.retain(pids)
    }

    @discardableResult
    func hide(_ application: NSRunningApplication, visibleOwners: Set<pid_t>, verify: Bool = false) -> HideProgress {
        let pid = application.processIdentifier
        if application.isTerminated { attempts.cancel(pid); return .hidden }
        if application.isHidden && !visibleOwners.contains(pid) && !attempts.contains(pid) && !verify {
            attempts.cancel(pid)
            return .hidden
        }
        let ax = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(ax, 0.05)
        let windows = appWindows(ax)
        let scanStarted = ProcessInfo.processInfo.systemUptime
        var fullScreen: [AXUIElement] = []
        for window in windows {
            if ProcessInfo.processInfo.systemUptime - scanStarted > 0.1 { break }
            if boolean(window, "AXFullScreen") == true { fullScreen.append(window) }
        }
        let hidden = boolean(ax, kAXHiddenAttribute) ?? application.isHidden
        let uptime = ProcessInfo.processInfo.systemUptime
        let decision = attempts.step(pid, at: uptime, appHidden: hidden,
                                    visibleWindows: visibleOwners.contains(pid), fullScreenWindows: !fullScreen.isEmpty)
        if decision.exitFullScreen {
            // Set false explicitly: toggling or pressing Escape could re-enter fullscreen
            // or dismiss an unrelated dialog when retries race with the animation.
            for window in fullScreen {
                AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse)
            }
        }
        if decision.requestHide {
            // A successful AX call acknowledges a request; verify on a later run-loop turn.
            let accepted = AXIsProcessTrusted() && AXUIElementSetAttributeValue(ax, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success
            if !accepted { _ = application.hide() }
        }
        return decision.progress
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
