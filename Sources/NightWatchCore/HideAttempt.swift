import Foundation

public enum HideProgress: Equatable, Sendable { case pending, hidden, failed }

public struct HideDecision: Equatable, Sendable {
    public let progress: HideProgress
    public let exitFullScreen: Bool
    public let requestHide: Bool
}

/// An eight-second deadline belongs to one uninterrupted restriction. An app
/// becoming allowed, or a window leaving the restricted set, ends that attempt.
public struct HideAttempts<Key: Hashable> {
    private var values: [Key: HideAttempt] = [:]
    public init() {}
    public func contains(_ key: Key) -> Bool { values[key] != nil }
    public mutating func cancel(_ key: Key) { values[key] = nil }
    public mutating func retain(_ keys: Set<Key>) { values = values.filter { keys.contains($0.key) } }
    public mutating func step(_ key: Key, at uptime: TimeInterval, appHidden: Bool,
                              visibleWindows: Bool, fullScreenWindows: Bool,
                              windowsMinimized: Bool = false) -> HideDecision {
        var attempt = values[key] ?? HideAttempt(at: uptime)
        let decision = attempt.step(at: uptime, appHidden: appHidden,
                                    visibleWindows: visibleWindows, fullScreenWindows: fullScreenWindows,
                                    windowsMinimized: windowsMinimized)
        values[key] = decision.progress == .hidden ? nil : attempt
        return decision
    }
}

/// Uses observations, never the acknowledgement of a hide request, as proof of success.
/// The caller supplies monotonic time so clock changes cannot reset a failing attempt.
public struct HideAttempt: Sendable {
    private let startedAt: TimeInterval
    private var lastFullScreenRequest: TimeInterval?
    private var lastHideRequest: TimeInterval?
    private var hiddenSince: TimeInterval?
    private var lastObservedHiddenAt: TimeInterval?
    public init(at uptime: TimeInterval) { startedAt = uptime }

    public mutating func step(at uptime: TimeInterval, appHidden: Bool,
                              visibleWindows: Bool, fullScreenWindows: Bool,
                              windowsMinimized: Bool = false) -> HideDecision {
        // Fullscreen is a window mode, not proof that its content is visible.
        // Hidden apps can retain that flag on another Space. macOS may also keep
        // isActive true after hiding until another app takes focus. The actual
        // window inventory takes precedence over these mode/focus attributes.
        if !visibleWindows && (appHidden || windowsMinimized) {
            lastObservedHiddenAt = uptime
            if hiddenSince == nil { hiddenSince = uptime }
            return HideDecision(progress: uptime - hiddenSince! >= 0.2 ? .hidden : .pending,
                                exitFullScreen: false, requestHide: false)
        }
        hiddenSince = nil
        guard uptime - (lastObservedHiddenAt ?? startedAt) < 8 else {
            return HideDecision(progress: .failed, exitFullScreen: false, requestHide: false)
        }
        let exit = fullScreenWindows && (lastFullScreenRequest == nil || uptime - lastFullScreenRequest! >= 1.5)
        if exit { lastFullScreenRequest = uptime }
        // Let the fullscreen animation finish before hiding. A bounded fallback still
        // requests hiding if an app refuses to update its fullscreen attribute.
        let hide = (!fullScreenWindows || uptime - startedAt >= 1) &&
            (lastHideRequest == nil || uptime - lastHideRequest! >= 0.2)
        if hide { lastHideRequest = uptime }
        return HideDecision(progress: .pending, exitFullScreen: exit, requestHide: hide)
    }
}
