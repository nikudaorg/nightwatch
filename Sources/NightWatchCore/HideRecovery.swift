import Foundation

/// A target that refuses hiding gets a bounded pause, without disabling other
/// targets. Explicit retry and leaving the restricted set both clear the pause.
public struct HideRecovery<Key: Hashable> {
    public static var retryDelay: TimeInterval { 30 }
    private var retryAt: [Key: TimeInterval] = [:]
    public init() {}
    public mutating func failed(_ key: Key, at uptime: TimeInterval) {
        retryAt[key] = uptime + Self.retryDelay
    }
    public func shouldAttempt(_ key: Key, at uptime: TimeInterval) -> Bool {
        retryAt[key].map { uptime >= $0 } ?? true
    }
    public mutating func resolve(_ key: Key) { retryAt[key] = nil }
    public mutating func retain(_ keys: Set<Key>) { retryAt = retryAt.filter { keys.contains($0.key) } }
}
