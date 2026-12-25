import Foundation

public struct AppRule: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public init(_ id: String, _ name: String) { self.id = id; self.name = name }
}

public enum Policy {
    public static let allowance: TimeInterval = 30 * 60
    public static let unlimited = [
        AppRule("com.mitchellh.ghostty", "Ghostty"), AppRule("com.spotify.client", "Spotify"),
        AppRule("com.apple.finder", "Finder"), AppRule("org.hammerspoon.Hammerspoon", "Hammerspoon"),
        AppRule("com.apple.Maps", "Maps"), AppRule("com.apple.MobileSMS", "Messages"),
        AppRule("com.apple.mobilephone", "Phone"), AppRule("com.raycast.macos", "Raycast")
    ]
    public static let timed = [
        AppRule("com.openai.codex", "ChatGPT"), AppRule("local.notes-app.desktop", "My Notes"),
        AppRule("org.whispersystems.signal-desktop", "Signal"), AppRule("com.tdesktop.Telegram", "Telegram Desktop"),
        AppRule("net.whatsapp.WhatsApp", "WhatsApp")
    ]
    public static func isTimed(_ id: String) -> Bool { timed.contains { $0.id == id } }
    public static func isUnlimited(_ id: String) -> Bool { unlimited.contains { $0.id == id } }
    public static func isMorningRecovery(_ id: String) -> Bool {
        id == "com.apple.finder" || id == "com.mitchellh.ghostty"
    }
}

public struct NightSchedule: Sendable {
    public var calendar: Calendar
    public init(calendar: Calendar = .autoupdatingCurrent) { self.calendar = calendar }

    public func start(on date: Date) -> Date {
        calendar.date(bySettingHour: 1, minute: 0, second: 0, of: date,
                      matchingPolicy: .nextTime, repeatedTimePolicy: .first, direction: .forward)!
    }
    public func interval(at date: Date) -> DateInterval? {
        let start = start(on: date)
        let end = calendar.date(bySettingHour: 7, minute: 0, second: 0, of: date)!
        return date >= start && date < end ? DateInterval(start: start, end: end) : nil
    }
    public func resetAnchor(at date: Date) -> Date {
        let today = start(on: date)
        return date >= today ? today : start(on: calendar.date(byAdding: .day, value: -1, to: date)!)
    }
    public func nextStart(after date: Date) -> Date {
        let today = start(on: date)
        return today > date ? today : start(on: calendar.date(byAdding: .day, value: 1, to: date)!)
    }
}

public struct Ledger: Codable, Equatable, Sendable {
    public var version: Int = 1
    public var resetAt: Date
    public var used: [String: TimeInterval] = [:]
    public var delivered: Set<String> = []
    public var enabled = false
    public var morning: MorningState?
    public init(resetAt: Date) { self.resetAt = resetAt }
    public func remaining(_ id: String) -> TimeInterval { max(0, Policy.allowance - (used[id] ?? 0)) }
    public var isValid: Bool {
        version == 1 && resetAt.timeIntervalSince1970.isFinite && (morning?.isValid ?? true) &&
        used.values.allSatisfy { $0.isFinite && $0 >= 0 && $0 <= Policy.allowance }
    }
}

public struct Reminder: Equatable, Sendable {
    public let id: String
    public let minutes: Int
    public let appID: String?
}

/// All time accounting is independent of AppKit and can be tested with a virtual clock.
public struct UsageEngine: Sendable {
    public var ledger: Ledger
    public var schedule: NightSchedule
    private var previous: Sample?
    private struct Sample: Sendable { var date: Date; var uptime: TimeInterval; var appID: String? }
    public init(ledger: Ledger, schedule: NightSchedule = NightSchedule()) {
        self.ledger = ledger; self.schedule = schedule
    }
    public mutating func resetIfNeeded(at date: Date) {
        let anchor = schedule.resetAnchor(at: date)
        if anchor > ledger.resetAt {
            ledger.resetAt = anchor
            ledger.used = [:]
            // Keep pre-night reminders, which refer to the upcoming night's start.
            ledger.delivered = ledger.delivered.filter { $0.hasPrefix("before:") }
        }
        if ledger.morning == nil || ledger.morning!.cycleAt < ledger.resetAt {
            ledger.morning = MorningState(cycleAt: ledger.resetAt)
        }
        if let deadline = ledger.morning?.unlockAt, deadline <= date {
            ledger.morning?.completed = true
        }
    }
    public func phase(at date: Date) -> AccessPhase {
        guard ledger.enabled else { return .unrestricted }
        if schedule.interval(at: date) != nil { return .night }
        let morning = ledger.morning
        if morning?.completed == true || (morning?.unlockAt.map { $0 <= date } ?? false) { return .unrestricted }
        return morning?.unlockAt == nil ? .awaitingMorning : .morningFocus
    }
    public func morningRemaining(at date: Date) -> TimeInterval {
        guard phase(at: date) == .morningFocus else { return phase(at: date) == .awaitingMorning ? MorningState.duration : 0 }
        return max(0, ledger.morning!.unlockAt!.timeIntervalSince(date))
    }
    @discardableResult
    public mutating func startMorning(at date: Date) -> Bool {
        resetIfNeeded(at: date)
        guard phase(at: date) == .awaitingMorning else { return false }
        ledger.morning?.unlockAt = date.addingTimeInterval(MorningState.duration)
        return true
    }
    public mutating func skipMorning(at date: Date) {
        resetIfNeeded(at: date)
        guard ledger.enabled, schedule.interval(at: date) == nil else { return }
        ledger.morning?.completed = true
    }
    public mutating func breakContinuity() { previous = nil }

    @discardableResult
    public mutating func sample(at now: Date, uptime: TimeInterval, activeApp: String?, interactive: Bool) -> [Reminder] {
        resetIfNeeded(at: now)
        var reminders: [Reminder] = []
        if ledger.enabled, let p = previous, let id = p.appID,
           let night = schedule.interval(at: max(p.date, ledger.resetAt)),
           now > p.date, uptime >= p.uptime {
            let wall = now.timeIntervalSince(p.date)
            let elapsed = uptime - p.uptime
            // Clock corrections must not invent hours of usage.
            if abs(wall - elapsed) < 5 {
                let overlap = max(0, min(now, night.end).timeIntervalSince(max(p.date, night.start)))
                let before = ledger.remaining(id)
                ledger.used[id] = min(Policy.allowance, (ledger.used[id] ?? 0) + elapsed * min(1, overlap / wall))
                let after = ledger.remaining(id)
                for minute in [15, 10, 5, 1] where before > Double(minute * 60) && after <= Double(minute * 60) {
                    let key = "quota:\(id):\(minute)"
                    if ledger.delivered.insert(key).inserted { reminders.append(Reminder(id: key, minutes: minute, appID: id)) }
                }
            }
        }
        let eligible = ledger.enabled && interactive && schedule.interval(at: now) != nil && activeApp.map(Policy.isTimed) == true
        previous = Sample(date: now, uptime: uptime, appID: eligible ? activeApp : nil)
        return reminders
    }

    public mutating func preNightReminders(from previousDate: Date, to now: Date) -> [Reminder] {
        guard ledger.enabled, now >= previousDate, now.timeIntervalSince(previousDate) < 120,
              schedule.interval(at: now) == nil else { return [] }
        let start = schedule.nextStart(after: now)
        let prefix = "before:\(Int(start.timeIntervalSince1970)):"
        ledger.delivered = ledger.delivered.filter { !$0.hasPrefix("before:") || $0.hasPrefix(prefix) }
        return [60, 30, 15, 5].compactMap { minute in
            let due = start.addingTimeInterval(-Double(minute * 60))
            let key = prefix + String(minute)
            guard previousDate < due, now >= due, ledger.delivered.insert(key).inserted else { return nil }
            return Reminder(id: key, minutes: minute, appID: nil)
        }
    }

    public func blocked(_ id: String, at now: Date) -> Bool {
        guard ledger.enabled else { return false }
        switch phase(at: now) {
        case .unrestricted: return false
        case .awaitingMorning, .morningFocus: return !Policy.isMorningRecovery(id)
        case .night: break
        }
        if Policy.isUnlimited(id) { return false }
        if Policy.isTimed(id) { return ledger.remaining(id) <= 0 }
        return true
    }
}

public final class LedgerStore {
    public let url: URL
    public init(url: URL) { self.url = url }
    public func load(fallback: Ledger) throws -> Ledger {
        guard FileManager.default.fileExists(atPath: url.path) else { return fallback }
        let result = try JSONDecoder().decode(Ledger.self, from: Data(contentsOf: url))
        guard result.isValid else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }
    public func save(_ ledger: Ledger) throws {
        guard ledger.isValid else { throw CocoaError(.fileWriteUnknown) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONEncoder().encode(ledger)
        try data.write(to: url, options: .atomic)
    }
}
