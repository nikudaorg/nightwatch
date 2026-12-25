import Foundation

public enum AccessPhase: String, Sendable {
    case night, awaitingMorning, morningFocus, unrestricted
}

public struct MorningState: Codable, Equatable, Sendable {
    public static let duration: TimeInterval = 15 * 60
    public var cycleAt: Date
    public var unlockAt: Date?
    public var completed = false
    public init(cycleAt: Date) { self.cycleAt = cycleAt }
    public var isValid: Bool {
        cycleAt.timeIntervalSince1970.isFinite && (unlockAt?.timeIntervalSince1970.isFinite ?? true)
    }
}

/// Keeps the private task URL in a separate, local settings file. No production URL
/// or credential belongs in source, tests, diagnostics, or the usage ledger.
public struct PrivateSettings: Codable, Equatable, Sendable {
    public var morningURL: URL
    public init(morningURL: URL) { self.morningURL = morningURL }
    public var isValid: Bool {
        morningURL.scheme?.lowercased() == "https" && morningURL.host != nil &&
        morningURL.user == nil && morningURL.password == nil
    }
    public func permitsNavigation(to destination: URL) -> Bool {
        guard isValid, destination.scheme?.lowercased() == "https",
              destination.host?.lowercased() == morningURL.host?.lowercased(),
              (destination.port ?? 443) == (morningURL.port ?? 443),
              destination.user == nil, destination.password == nil else { return false }
        // Permit the application's own hash routes, but never another private path
        // on the same host, a sibling path, an external site, or a local file.
        return destination.path == morningURL.path
    }
}
