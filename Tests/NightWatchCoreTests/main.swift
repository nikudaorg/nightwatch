import Foundation
import NightWatchCore

final class PolicyTests {
    let chat = Policy.timed[0].id
    let signal = Policy.timed[1].id
    func schedule(_ zone: String = "America/Los_Angeles") -> NightSchedule {
        var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: zone)!
        return NightSchedule(calendar: c)
    }
    func date(_ string: String) -> Date { ISO8601DateFormatter().date(from: string)! }
    func engine(at now: Date, schedule s: NightSchedule? = nil) -> UsageEngine {
        let s = s ?? schedule()
        var ledger = Ledger(resetAt: s.resetAnchor(at: now)); ledger.enabled = true
        return UsageEngine(ledger: ledger, schedule: s)
    }
    func testExactBoundariesAndMidnight() {
        let s = schedule()
        expectNil(s.interval(at: date("2026-12-18T00:59:59-08:00")))
        expectNotNil(s.interval(at: date("2026-12-18T01:00:00-08:00")))
        expectNotNil(s.interval(at: date("2026-12-18T06:59:59-08:00")))
        expectNil(s.interval(at: date("2026-12-18T07:00:00-08:00")))
        expectNil(s.interval(at: date("2026-12-19T00:00:00-08:00")))
        expectEqual(s.resetAnchor(at: date("2026-12-19T00:30:00-08:00")), date("2026-12-18T01:00:00-08:00"))
    }
    func testIndependentForegroundBudgetsAndUnlimitedApps() {
        let t = date("2026-12-18T02:00:00-08:00")
        var e = engine(at: t)
        e.sample(at: t, uptime: 0, activeApp: chat, interactive: true)
        e.sample(at: t.addingTimeInterval(90), uptime: 90, activeApp: signal, interactive: true)
        e.sample(at: t.addingTimeInterval(150), uptime: 150, activeApp: "com.apple.finder", interactive: true)
        e.sample(at: t.addingTimeInterval(450), uptime: 450, activeApp: nil, interactive: true)
        expectEqual(e.ledger.remaining(chat), 1710, accuracy: 0.001)
        expectEqual(e.ledger.remaining(signal), 1740, accuracy: 0.001)
        expectNil(e.ledger.used["com.apple.finder"])
    }
    func testNoDaytimeUsageAndClipAtSeven() {
        let t = date("2026-12-18T06:59:50-08:00")
        var e = engine(at: t)
        e.sample(at: t, uptime: 0, activeApp: chat, interactive: true)
        e.sample(at: t.addingTimeInterval(20), uptime: 20, activeApp: chat, interactive: true)
        e.sample(at: t.addingTimeInterval(600), uptime: 600, activeApp: chat, interactive: true)
        expectEqual(e.ledger.remaining(chat), 1790, accuracy: 0.001)
    }
    func testSleepLockAndNightEntryDoNotChargeAFKApp() {
        let t = date("2026-12-18T00:59:59-08:00")
        var e = engine(at: t)
        e.sample(at: t, uptime: 0, activeApp: chat, interactive: true)
        e.breakContinuity() // Controller hides timed apps at the boundary.
        e.sample(at: t.addingTimeInterval(2), uptime: 2, activeApp: nil, interactive: true)
        e.sample(at: t.addingTimeInterval(400), uptime: 400, activeApp: nil, interactive: true)
        expectEqual(e.ledger.remaining(chat), 1800)
        e.sample(at: t.addingTimeInterval(500), uptime: 500, activeApp: chat, interactive: true)
        e.sample(at: t.addingTimeInterval(510), uptime: 510, activeApp: chat, interactive: false)
        e.breakContinuity()
        e.sample(at: t.addingTimeInterval(3600), uptime: 3600, activeApp: chat, interactive: false)
        expectEqual(e.ledger.remaining(chat), 1790)
    }
    func testExhaustionAndReopeningCannotRefillQuota() {
        let t = date("2026-12-18T02:00:00-08:00")
        var e = engine(at: t)
        e.sample(at: t, uptime: 0, activeApp: chat, interactive: true)
        e.sample(at: t.addingTimeInterval(1801), uptime: 1801, activeApp: chat, interactive: true)
        for n in 1...1000 {
            e.sample(at: t.addingTimeInterval(Double(1801 + n)), uptime: Double(1801 + n), activeApp: chat, interactive: true)
            expectTrue(e.blocked(chat, at: t.addingTimeInterval(Double(1801 + n))))
        }
        expectEqual(e.ledger.remaining(chat), 0)
        expectFalse(e.blocked("com.apple.Terminal", at: t))
        expectTrue(e.blocked("example.blocked-app", at: t))
        expectFalse(e.blocked("example.blocked-app", at: date("2026-12-18T07:00:00-08:00")))
    }
    func testRemainingWarningsAreDeliveredOnce() {
        let t = date("2026-12-18T02:00:00-08:00")
        var e = engine(at: t)
        e.sample(at: t, uptime: 0, activeApp: chat, interactive: true)
        var notices: [Int] = []
        for elapsed in stride(from: 30, through: 1830, by: 30) {
            notices += e.sample(at: t.addingTimeInterval(Double(elapsed)), uptime: Double(elapsed), activeApp: chat, interactive: true).map(\.minutes)
        }
        expectEqual(notices, [15, 10, 5, 1])
        let restored = e.ledger
        var restarted = UsageEngine(ledger: restored, schedule: schedule())
        expectTrue(restarted.sample(at: t.addingTimeInterval(1840), uptime: 0, activeApp: chat, interactive: true).isEmpty)
        expectEqual(restarted.ledger.remaining(chat), 0)
    }
    func testResetOnlyAtOneIncludingRestartBeforeOne() throws {
        let t = date("2026-12-18T02:00:00-08:00")
        var e = engine(at: t)
        e.ledger.used[chat] = 1200
        let encoded = try JSONEncoder().encode(e.ledger)
        let restored = try JSONDecoder().decode(Ledger.self, from: encoded)
        e = UsageEngine(ledger: restored, schedule: schedule())
        e.resetIfNeeded(at: date("2026-12-19T00:59:59-08:00"))
        expectEqual(e.ledger.remaining(chat), 600)
        e.resetIfNeeded(at: date("2026-12-19T01:00:00-08:00"))
        expectEqual(e.ledger.remaining(chat), 1800)
        e.ledger.used[chat] = 15
        e.resetIfNeeded(at: date("2026-12-19T01:00:01-08:00"))
        expectEqual(e.ledger.remaining(chat), 1785)
    }
    func testPreNightRemindersCrossMidnightAndDoNotRepeat() {
        var e = engine(at: date("2026-12-18T23:59:59-08:00"))
        for (time, minutes) in [("2026-12-19T00:00:00-08:00", 60), ("2026-12-19T00:30:00-08:00", 30),
                                ("2026-12-19T00:45:00-08:00", 15), ("2026-12-19T00:55:00-08:00", 5)] {
            let now = date(time)
            expectEqual(e.preNightReminders(from: now.addingTimeInterval(-1), to: now).map(\.minutes), [minutes])
            expectTrue(e.preNightReminders(from: now.addingTimeInterval(-1), to: now).isEmpty)
        }
    }
    func testDSTSpringAndRepeatedAutumnHour() {
        let s = schedule()
        let spring = s.interval(at: date("2026-03-08T01:00:00-08:00"))!
        expectEqual(spring.duration, 5 * 3600)
        expectEqual(spring.end, date("2026-03-08T07:00:00-07:00"))
        let first = date("2026-11-01T01:30:00-07:00")
        let second = date("2026-11-01T01:30:00-08:00")
        expectEqual(s.interval(at: first)?.start, s.interval(at: second)?.start)
        expectEqual(s.interval(at: first)?.duration, 7 * 3600)
        var e = engine(at: first)
        e.ledger.used[chat] = 100
        e.resetIfNeeded(at: second)
        expectEqual(e.ledger.remaining(chat), 1700)
    }
    func testClockJumpDoesNotInventUsageOrRefill() {
        let t = date("2026-12-18T02:00:00-08:00")
        var e = engine(at: t)
        e.ledger.used[chat] = 100
        e.sample(at: t, uptime: 0, activeApp: chat, interactive: true)
        e.sample(at: t.addingTimeInterval(3600), uptime: 1, activeApp: chat, interactive: true)
        expectEqual(e.ledger.remaining(chat), 1700)
        e.resetIfNeeded(at: t.addingTimeInterval(-86400))
        expectEqual(e.ledger.remaining(chat), 1700)
    }
    func testAtomicPersistenceAndInvalidData() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let store = LedgerStore(url: folder.appendingPathComponent("usage.json"))
        var ledger = Ledger(resetAt: Date()); ledger.enabled = true; ledger.used[chat] = 123.45
        try store.save(ledger)
        expectEqual(try store.load(fallback: Ledger(resetAt: Date())), ledger)
        try Data("{broken".utf8).write(to: store.url)
        expectThrows(try store.load(fallback: ledger))
        ledger.used[chat] = -100
        expectThrows(try store.save(ledger))
    }
}

func expectTrue(_ value: Bool, file: StaticString = #file, line: UInt = #line) { precondition(value, "Expected true", file: file, line: line) }
func expectFalse(_ value: Bool, file: StaticString = #file, line: UInt = #line) { precondition(!value, "Expected false", file: file, line: line) }
func expectNil<T>(_ value: T?, file: StaticString = #file, line: UInt = #line) { precondition(value == nil, "Expected nil", file: file, line: line) }
func expectNotNil<T>(_ value: T?, file: StaticString = #file, line: UInt = #line) { precondition(value != nil, "Expected non-nil", file: file, line: line) }
func expectEqual<T: Equatable>(_ value: @autoclosure () throws -> T, _ expected: T, file: StaticString = #file, line: UInt = #line) {
    do { let actual = try value(); precondition(actual == expected, "Expected \(expected), got \(actual)", file: file, line: line) }
    catch { preconditionFailure("Unexpected error: \(error)", file: file, line: line) }
}
func expectEqual(_ value: Double, _ expected: Double, accuracy: Double, file: StaticString = #file, line: UInt = #line) {
    precondition(abs(value - expected) <= accuracy, "Expected \(expected), got \(value)", file: file, line: line)
}
func expectThrows<T>(_ body: @autoclosure () throws -> T, file: StaticString = #file, line: UInt = #line) {
    do { _ = try body() } catch { return }
    preconditionFailure("Expected error", file: file, line: line)
}

let suite = PolicyTests()
suite.testExactBoundariesAndMidnight()
print("PASS testExactBoundariesAndMidnight")
suite.testIndependentForegroundBudgetsAndUnlimitedApps()
print("PASS testIndependentForegroundBudgetsAndUnlimitedApps")
suite.testNoDaytimeUsageAndClipAtSeven()
print("PASS testNoDaytimeUsageAndClipAtSeven")
suite.testSleepLockAndNightEntryDoNotChargeAFKApp()
print("PASS testSleepLockAndNightEntryDoNotChargeAFKApp")
suite.testExhaustionAndReopeningCannotRefillQuota()
print("PASS testExhaustionAndReopeningCannotRefillQuota")
suite.testRemainingWarningsAreDeliveredOnce()
print("PASS testRemainingWarningsAreDeliveredOnce")
try suite.testResetOnlyAtOneIncludingRestartBeforeOne()
print("PASS testResetOnlyAtOneIncludingRestartBeforeOne")
suite.testPreNightRemindersCrossMidnightAndDoNotRepeat()
print("PASS testPreNightRemindersCrossMidnightAndDoNotRepeat")
suite.testDSTSpringAndRepeatedAutumnHour()
print("PASS testDSTSpringAndRepeatedAutumnHour")
suite.testClockJumpDoesNotInventUsageOrRefill()
print("PASS testClockJumpDoesNotInventUsageOrRefill")
try suite.testAtomicPersistenceAndInvalidData()
print("PASS testAtomicPersistenceAndInvalidData")
print("All 11 core checks passed.")
