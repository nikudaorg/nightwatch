import AppKit
import ApplicationServices

/// No event taps, input synthesis, process signals, or private window-server APIs.
@MainActor
final class AppHider {
    func hide(_ application: NSRunningApplication) -> Bool {
        let ax = AXUIElementCreateApplication(application.processIdentifier)
        // Never let an unresponsive app stall the enforcer or its recovery UI.
        AXUIElementSetMessagingTimeout(ax, 0.05)
        if AXIsProcessTrusted(), AXUIElementSetAttributeValue(ax, kAXHiddenAttribute as CFString, kCFBooleanTrue) == .success {
            return true
        }
        return application.hide()
    }

    func visibleOwners() -> Set<pid_t> {
        guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return Set(windows.compactMap { window in
            guard let layer = window[kCGWindowLayer as String] as? Int, layer < 20,
                  let alpha = window[kCGWindowAlpha as String] as? Double, alpha > 0,
                  let pid = window[kCGWindowOwnerPID as String] as? Int32 else { return nil }
            return pid
        })
    }
}
