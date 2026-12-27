import Foundation

public struct BrowserWindowSnapshot: Equatable, Sendable {
    public let id: Int
    public let documentURL: URL?
    public init(id: Int, documentURL: URL?) { self.id = id; self.documentURL = documentURL }
}
public struct BrowserWindowDecision: Equatable, Sendable {
    public let allowedID: Int?
    public let minimizeIDs: Set<Int>
    public let loading: Bool
    // A failed request for another window must never hide a verified task window.
    // Report that failure locally while preserving the usable task and schedule.
    public var shouldHideApplication: Bool { allowedID == nil && !loading }
}

/// A Chrome process can own many windows and profiles. An app-wide exemption
/// would unlock all of them, so the morning gate permits at most one window.
public struct ChromeGate: Sendable {
    private let settings: PrivateSettings
    private let baseline: Set<Int>
    private let launchedAt: TimeInterval
    private var selected: Int?
    private var pending: Int?
    public init(settings: PrivateSettings, existingWindowIDs: Set<Int>, at uptime: TimeInterval) {
        self.settings = settings; baseline = existingWindowIDs; launchedAt = uptime
    }
    public mutating func evaluate(_ windows: [BrowserWindowSnapshot], at uptime: TimeInterval) -> BrowserWindowDecision {
        let ids = Set(windows.map(\.id))
        if let selected, !ids.contains(selected) { self.selected = nil }
        if let pending, !ids.contains(pending) { self.pending = nil }
        let valid = windows.filter { $0.documentURL.map(settings.permitsNavigation) == true }
        if selected == nil { selected = valid.first(where: { !baseline.contains($0.id) })?.id ?? valid.first?.id }
        if let selected, valid.contains(where: { $0.id == selected }) {
            return BrowserWindowDecision(allowedID: selected, minimizeIDs: ids.subtracting([selected]), loading: false)
        }
        let loading = selected == nil && uptime - launchedAt < 10
        if loading && pending == nil {
            pending = windows.first(where: { !baseline.contains($0.id) && $0.documentURL == nil })?.id
        }
        if loading, let pending, windows.contains(where: { $0.id == pending && $0.documentURL == nil }) {
            return BrowserWindowDecision(allowedID: pending, minimizeIDs: ids.subtracting([pending]), loading: true)
        }
        return BrowserWindowDecision(allowedID: nil, minimizeIDs: ids, loading: loading)
    }
}
