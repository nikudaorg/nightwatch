import AppKit
import ApplicationServices
import NightWatchCore

/// Uses Chrome's existing profile and login. Only the selected task window is
/// usable during morning focus; other Chrome windows are minimized, never closed.
@MainActor
final class MorningWindow {
    static let chromeID = "com.google.Chrome"
    var onError: ((String?) -> Void)?
    private var settings: PrivateSettings?
    private var taskWindow: AXUIElement?
    private var gate: ChromeGate?
    private var handles: [AXUIElement] = []
    private var attempts = HideAttempts<Int>()
    private var health = BrowserHealth()
    private var lastReportedError: String?
    private var enforcementFailed = false
    private var restoreSuppressedTask = false
    private var accessibilityPreparedPIDs: Set<pid_t> = []
    private(set) var hasVerifiedTaskWindow = false

    var isActive: Bool { settings != nil }
    static func isChromeApplication(_ id: String) -> Bool { id == chromeID || id.hasPrefix(chromeID + ".app.") }

    @discardableResult
    func open(settings: PrivateSettings, remaining: TimeInterval) -> Bool {
        guard settings.isValid,
              let appURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.chromeID) else {
            report("Google Chrome не найден. Установите Chrome или пропустите утренний этап.")
            return false
        }
        if !enforcementFailed, self.settings == settings, let taskWindow,
           let app = chromeApplications.first(where: { app in windows(of: app).contains(where: { CFEqual($0, taskWindow) }) }),
           documentURL(of: taskWindow).map(settings.permitsNavigation) == true {
            AXUIElementSetAttributeValue(taskWindow, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(taskWindow, kAXRaiseAction as CFString)
            _ = app.unhide()
            _ = app.activate(options: [])
            health = BrowserHealth()
            report(nil)
            return true
        }
        self.settings = settings
        taskWindow = nil
        health = BrowserHealth()
        report(nil)
        enforcementFailed = false
        restoreSuppressedTask = false
        hasVerifiedTaskWindow = false
        attempts = HideAttempts()
        let existing = allWindows()
        let baseline = Set(existing.map(identifier))
        gate = ChromeGate(settings: settings, existingWindowIDs: baseline, at: ProcessInfo.processInfo.systemUptime)
        // Reuse a task already open in the user's profile, including after a
        // restart/update. Do not minimize it or launch a duplicate task window.
        if let existingTask = existing.first(where: { documentURL(of: $0).map(settings.permitsNavigation) == true }) {
            taskWindow = existingTask
            _ = enforce()
            AXUIElementSetAttributeValue(existingTask, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            AXUIElementPerformAction(existingTask, kAXRaiseAction as CFString)
            if let owner = chromeApplications.first(where: { windows(of: $0).contains(where: { CFEqual($0, existingTask) }) }) {
                _ = owner.unhide()
                _ = owner.activate(options: [])
            }
            return true
        }
        // Prepare existing windows before Chrome unhides its new task window.
        for window in existing { minimize(window, id: identifier(window)) }
        let process = Process()
        process.executableURL = appURL.appendingPathComponent("Contents/MacOS/Google Chrome")
        process.arguments = settings.chromeArguments
        // Chrome diagnostics may contain the private address.
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do { try process.run() }
        catch {
            hide()
            report("Не удалось открыть Chrome. Можно повторить попытку или пропустить утренний этап.")
            return false
        }
        return true
    }

    /// Called on application activation, Space changes and every 100 ms.
    func enforce() -> Bool {
        guard settings != nil else { return false }
        let current = allWindows()
        let snapshot = current.map { BrowserWindowSnapshot(id: identifier($0), documentURL: documentURL(of: $0)) }
        guard var gate else { return false }
        let decision = gate.evaluate(snapshot, at: ProcessInfo.processInfo.systemUptime)
        hasVerifiedTaskWindow = decision.allowedID != nil && !decision.loading
        self.gate = gate
        enforcementFailed = false
        attempts.retain(decision.minimizeIDs)
        for window in current {
            let id = identifier(window)
            if decision.minimizeIDs.contains(id) { minimize(window, id: id) }
            if decision.allowedID == id && !decision.loading {
                if taskWindow == nil || !CFEqual(taskWindow!, window) {
                    AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
                }
                taskWindow = window
                attempts.cancel(id)
            }
        }
        let issue = health.observe(at: ProcessInfo.processInfo.systemUptime, verified: hasVerifiedTaskWindow,
                                   loading: decision.loading, windowControlFailed: enforcementFailed)
        report(issue?.message)
        if hasVerifiedTaskWindow && restoreSuppressedTask, let taskWindow {
            AXUIElementSetAttributeValue(taskWindow, kAXMinimizedAttribute as CFString, kCFBooleanFalse)
            if let owner = chromeApplications.first(where: { app in windows(of: app).contains(where: { CFEqual($0, taskWindow) }) }) {
                _ = owner.unhide()
            }
            restoreSuppressedTask = false
        }
        return !decision.shouldHideApplication
    }

    func update(remaining: TimeInterval) {
        if remaining <= 0 { hide() }
    }
    func hide() {
        // Do not close or quit Chrome. NightWatch resumes its ordinary app policy.
        settings = nil
        taskWindow = nil
        gate = nil
        handles = []
        attempts = HideAttempts()
        enforcementFailed = false
        hasVerifiedTaskWindow = false
        accessibilityPreparedPIDs = []
        health = BrowserHealth()
        report(nil)
        restoreSuppressedTask = false
    }
    func markSuppressed() { restoreSuppressedTask = true }
    func breakContinuity() { attempts = HideAttempts() }
    private var chromeApplications: [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter { $0.bundleIdentifier.map(Self.isChromeApplication) == true && $0.activationPolicy != .prohibited }
    }
    private func allWindows() -> [AXUIElement] {
        let apps = chromeApplications
        accessibilityPreparedPIDs.formIntersection(Set(apps.map(\.processIdentifier)))
        return apps.flatMap { windows(of: $0) }
    }

    private func identifier(_ window: AXUIElement) -> Int {
        if let index = handles.firstIndex(where: { CFEqual($0, window) }) { return index }
        handles.append(window)
        return handles.count - 1
    }
    private func minimize(_ window: AXUIElement, id: Int) {
        let minimized = boolean(window, kAXMinimizedAttribute) == true
        let fullscreen = boolean(window, "AXFullScreen") == true
        if minimized && !fullscreen {
            attempts.cancel(id)
            return
        }
        let uptime = ProcessInfo.processInfo.systemUptime
        let action = attempts.step(id, at: uptime, appHidden: minimized, visibleWindows: !minimized, fullScreenWindows: fullscreen)
        if action.exitFullScreen { AXUIElementSetAttributeValue(window, "AXFullScreen" as CFString, kCFBooleanFalse) }
        if action.requestHide { AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue) }
        if action.progress == .failed {
            enforcementFailed = true
        }
    }
    private func report(_ message: String?) {
        guard lastReportedError != message else { return }
        lastReportedError = message
        onError?(message)
    }
    private func boolean(_ element: AXUIElement, _ key: String) -> Bool? { value(element, key) as? Bool }
    private func value(_ element: AXUIElement, _ key: String) -> CFTypeRef? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, key as CFString, &result) == .success else { return nil }
        return result
    }
    private func windows(of app: NSRunningApplication) -> [AXUIElement] {
        let ax = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(ax, 0.04)
        if !accessibilityPreparedPIDs.contains(app.processIdentifier) {
            AXUIElementSetAttributeValue(ax, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
            accessibilityPreparedPIDs.insert(app.processIdentifier)
        }
        let result = value(ax, kAXWindowsAttribute) as? [AXUIElement] ?? []
        for window in result { AXUIElementSetMessagingTimeout(window, 0.04) }
        return result
    }
    private func url(_ value: CFTypeRef?) -> URL? {
        let result = (value as? URL) ?? (value as? String).flatMap(URL.init(string:))
        guard let result, result.scheme != nil, result.absoluteString != "about:blank" else { return nil }
        return result
    }
    func diagnosticCounts(settings: PrivateSettings? = nil) -> (running: Bool, windows: Int, readableDocuments: Int, matchingDocuments: Int) {
        guard !chromeApplications.isEmpty else { return (false, 0, 0, 0) }
        let all = allWindows()
        let urls = all.compactMap { documentURL(of: $0) }
        return (true, all.count, urls.count, urls.filter { settings?.permitsNavigation(to: $0) == true }.count)
    }
    func diagnosticAccess(settings: PrivateSettings? = nil) -> [[String: Any]] {
        chromeApplications.map { app in
            let ax = AXUIElementCreateApplication(app.processIdentifier)
            AXUIElementSetMessagingTimeout(ax, 0.5)
            var result: CFTypeRef?
            let error = AXUIElementCopyAttributeValue(ax, kAXWindowsAttribute as CFString, &result)
            let states = ((result as? [AXUIElement]) ?? []).map { window -> [String: Any] in
                var minimized: CFTypeRef?
                let read = AXUIElementCopyAttributeValue(window, kAXMinimizedAttribute as CFString, &minimized)
                var settable = DarwinBoolean(false)
                let write = AXUIElementIsAttributeSettable(window, kAXMinimizedAttribute as CFString, &settable)
                return ["taskDocument": documentURL(of: window).map { settings?.permitsNavigation(to: $0) == true } ?? false,
                        "minimized": (minimized as? Bool).map { $0 as Any } ?? NSNull(),
                        "minimizedReadError": read.rawValue,
                        "fullScreen": boolean(window, "AXFullScreen").map { $0 as Any } ?? NSNull(),
                        "minimizedSettable": settable.boolValue,
                        "settableReadError": write.rawValue]
            }
            return ["mainApplication": app.bundleIdentifier == Self.chromeID,
                    "windowReadError": error.rawValue,
                    "windowsWithLongTimeout": (result as? [AXUIElement])?.count ?? 0,
                    "windowStates": states]
        }
    }
    private func documentURL(of window: AXUIElement) -> URL? {
        if let result = url(value(window, kAXDocumentAttribute)) { return result }
        if let result = url(value(window, kAXURLAttribute)) { return result }
        // Chromium exposes the page URL on AXWebArea on versions where the window
        // lacks AXDocument. Bound the traversal so a slow renderer cannot stall UI.
        var queue: [(AXUIElement, Int)] = [(window, 0)]
        var index = 0
        let start = ProcessInfo.processInfo.systemUptime
        while index < queue.count && index < 150 && ProcessInfo.processInfo.systemUptime - start < 0.08 {
            let (element, depth) = queue[index]; index += 1
            if value(element, kAXRoleAttribute) as? String == "AXWebArea", let result = url(value(element, kAXURLAttribute)) { return result }
            if depth < 7, let children = value(element, kAXChildrenAttribute) as? [AXUIElement] {
                queue.append(contentsOf: children.prefix(40).map { ($0, depth + 1) })
            }
        }
        return nil
    }
}
