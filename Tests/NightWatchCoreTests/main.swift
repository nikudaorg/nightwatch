import Foundation
import NightWatchCore

final class PolicyTests {
    let chat = Policy.timed[0].id
    let signal = "org.whispersystems.signal-desktop"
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
        e.sample(at: t.addingTimeInterval(150), uptime: 150, activeApp: "com.spotify.client", interactive: true)
        e.sample(at: t.addingTimeInterval(450), uptime: 450, activeApp: nil, interactive: true)
        expectEqual(e.ledger.remaining(chat), 1710, accuracy: 0.001)
        expectEqual(e.ledger.remaining(signal), 1740, accuracy: 0.001)
        expectNil(e.ledger.used["com.spotify.client"])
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
        expectFalse(e.blocked("com.mitchellh.ghostty", at: t))
        expectTrue(e.blocked("com.apple.Safari", at: t))
        expectTrue(e.blocked("com.apple.Safari", at: date("2026-12-18T07:00:00-08:00")))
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
    func testRaycastIsUnlimitedDuringNight() {
        let t = date("2026-12-18T02:00:00-08:00")
        let e = engine(at: t)
        expectTrue(Policy.isUnlimited("com.raycast.macos"))
        expectFalse(e.blocked("com.raycast.macos", at: t))
        expectFalse(Policy.isTimed("com.raycast.macos"))
    }
    func testFullScreenExitThenVerifiedHide() {
        var attempt = HideAttempt(at: 0)
        let first = attempt.step(at: 0, appHidden: false, visibleWindows: true, fullScreenWindows: true)
        expectTrue(first.exitFullScreen)
        expectFalse(first.requestHide)
        expectEqual(first.progress, .pending)
        let animation = attempt.step(at: 0.5, appHidden: false, visibleWindows: true, fullScreenWindows: true)
        expectFalse(animation.exitFullScreen)
        expectFalse(animation.requestHide)
        let normalWindow = attempt.step(at: 0.8, appHidden: false, visibleWindows: true, fullScreenWindows: false)
        expectTrue(normalWindow.requestHide)
        // An acknowledged hidden flag while the fullscreen window is visible is not success.
        expectEqual(attempt.step(at: 1, appHidden: true, visibleWindows: true, fullScreenWindows: false).progress, .pending)
        expectEqual(attempt.step(at: 1.1, appHidden: true, visibleWindows: false, fullScreenWindows: false).progress, .pending)
        expectEqual(attempt.step(at: 1.4, appHidden: true, visibleWindows: false, fullScreenWindows: false).progress, .hidden)
    }
    func testFullScreenRetriesDoNotToggleOrExtendDeadline() {
        var attempt = HideAttempt(at: 100)
        expectTrue(attempt.step(at: 100, appHidden: false, visibleWindows: true, fullScreenWindows: true).exitFullScreen)
        let retry = attempt.step(at: 101.5, appHidden: true, visibleWindows: true, fullScreenWindows: true)
        expectTrue(retry.exitFullScreen)
        expectTrue(retry.requestHide)
        for i in 16..<80 {
            expectEqual(attempt.step(at: 100 + Double(i) / 10, appHidden: true, visibleWindows: true, fullScreenWindows: true).progress, .pending)
        }
        expectEqual(attempt.step(at: 108, appHidden: true, visibleWindows: true, fullScreenWindows: true).progress, .failed)
    }
    func testReopeningDuringHideConfirmationMustBeHiddenAgain() {
        var attempt = HideAttempt(at: 0)
        _ = attempt.step(at: 0, appHidden: false, visibleWindows: true, fullScreenWindows: false)
        expectEqual(attempt.step(at: 0.1, appHidden: true, visibleWindows: false, fullScreenWindows: false).progress, .pending)
        let reopened = attempt.step(at: 0.2, appHidden: false, visibleWindows: true, fullScreenWindows: false)
        expectTrue(reopened.requestHide)
        expectEqual(reopened.progress, .pending)
        expectEqual(attempt.step(at: 0.3, appHidden: true, visibleWindows: false, fullScreenWindows: false).progress, .pending)
        expectEqual(attempt.step(at: 0.6, appHidden: true, visibleWindows: false, fullScreenWindows: false).progress, .hidden)
    }
    func testRepeatedReopeningDoesNotDisableWorkingHiding() {
        var attempt = HideAttempt(at: 0)
        for i in 0..<200 {
            let t = Double(i) / 10
            // Actual hide notifications alternate with activations: hiding works, but
            // the application is reopened before the stable confirmation interval.
            let hidden = i % 2 == 1
            expectEqual(attempt.step(at: t, appHidden: hidden, visibleWindows: !hidden, fullScreenWindows: false).progress, .pending)
        }
        // Merely acknowledging hide requests without any observed hiding still fails.
        expectEqual(attempt.step(at: 28, appHidden: false, visibleWindows: true, fullScreenWindows: false).progress, .failed)
    }
    func testMorningWaitsForButtonAfterSeven() {
        let t = date("2026-12-18T07:00:00-08:00")
        var e = engine(at: t); e.resetIfNeeded(at: t)
        expectEqual(e.phase(at: t), .awaitingMorning)
        expectEqual(e.phase(at: t.addingTimeInterval(3600)), .awaitingMorning)
        for id in ["com.apple.Safari", "com.google.Chrome", "com.apple.Notes"] {
            expectTrue(e.blocked(id, at: t))
        }
        for rule in Policy.unlimited + Policy.timed { expectFalse(e.blocked(rule.id, at: t)) }
        expectFalse(e.blocked("com.apple.finder", at: t))
        expectFalse(e.blocked("com.mitchellh.ghostty", at: t))
    }
    func testAllowedChromeCancelsPreviousHideDeadline() {
        var attempts = HideAttempts<Int>()
        _ = attempts.step(1, at: 0, appHidden: false, visibleWindows: true, fullScreenWindows: false)
        _ = attempts.step(1, at: 0.1, appHidden: true, visibleWindows: false, fullScreenWindows: false)
        // The task is verified, so Chrome is allowed for several minutes.
        attempts.cancel(1)
        let next = attempts.step(1, at: 300, appHidden: false, visibleWindows: true, fullScreenWindows: false)
        expectEqual(next.progress, .pending)
        expectTrue(next.requestHide)
        expectEqual(attempts.step(1, at: 307.9, appHidden: false, visibleWindows: true, fullScreenWindows: false).progress, .pending)
        expectEqual(attempts.step(1, at: 308, appHidden: false, visibleWindows: true, fullScreenWindows: false).progress, .failed)
        expectEqual(attempts.step(1, at: 309, appHidden: false, visibleWindows: true, fullScreenWindows: false).progress, .failed)
    }
    func testHiddenFullscreenFlagDoesNotCauseFalseTimeout() {
        var attempt = HideAttempt(at: 0)
        _ = attempt.step(at: 0, appHidden: false, visibleWindows: true, fullScreenWindows: true)
        // macOS can retain fullscreen mode on another Space after app hiding.
        let hidden = attempt.step(at: 1, appHidden: true, visibleWindows: false, fullScreenWindows: true)
        expectEqual(hidden.progress, .pending)
        expectFalse(hidden.exitFullScreen)
        expectFalse(hidden.requestHide)
        expectEqual(attempt.step(at: 1.3, appHidden: true, visibleWindows: false, fullScreenWindows: true).progress, .hidden)
        expectEqual(attempt.step(at: 300, appHidden: true, visibleWindows: false, fullScreenWindows: true).progress, .hidden)
    }
    func testMinimizedFallbackRequiresObservedSuppression() {
        var attempt = HideAttempt(at: 0)
        expectEqual(attempt.step(at: 0, appHidden: false, visibleWindows: true, fullScreenWindows: false).progress, .pending)
        expectEqual(attempt.step(at: 1, appHidden: false, visibleWindows: false, fullScreenWindows: false, windowsMinimized: true).progress, .pending)
        expectEqual(attempt.step(at: 1.3, appHidden: false, visibleWindows: false, fullScreenWindows: false, windowsMinimized: true).progress, .hidden)
        // A reopened window must be hidden again, even if an old flag says minimized.
        let reopened = attempt.step(at: 1.4, appHidden: false, visibleWindows: true, fullScreenWindows: false, windowsMinimized: true)
        expectEqual(reopened.progress, .pending)
        expectTrue(reopened.requestHide)
    }
    func testVisibleWindowOverridesHiddenAndMinimizedFlags() {
        var visible = HideAttempt(at: 0)
        for time in [0.0, 1.0, 7.9] {
            expectEqual(visible.step(at: time, appHidden: true, visibleWindows: true, fullScreenWindows: false, windowsMinimized: true).progress, .pending)
        }
        expectEqual(visible.step(at: 8, appHidden: true, visibleWindows: true, fullScreenWindows: false).progress, .failed)
    }
    func testFailedTargetDoesNotPauseOtherTargetsOrQuotas() {
        var recovery = HideRecovery<String>()
        let t = date("2026-12-18T02:00:00-08:00")
        var e = engine(at: t)
        recovery.failed("com.google.Chrome", at: 8)
        expectFalse(recovery.shouldAttempt("com.google.Chrome", at: 8.1))
        expectTrue(recovery.shouldAttempt("com.apple.Safari", at: 8.1))
        expectTrue(e.blocked("com.apple.Safari", at: t))
        expectTrue(e.ledger.enabled)
        e.sample(at: t, uptime: 8, activeApp: chat, interactive: true)
        e.sample(at: t.addingTimeInterval(10), uptime: 18, activeApp: chat, interactive: true)
        expectEqual(e.ledger.remaining(chat), 1790)
        expectFalse(recovery.shouldAttempt("com.google.Chrome", at: 37.9))
        expectTrue(recovery.shouldAttempt("com.google.Chrome", at: 38))
    }
    func testHideRecoveryClearsOnSuccessRetryAndPolicyChange() {
        var recovery = HideRecovery<Int>()
        recovery.failed(1, at: 0); recovery.failed(2, at: 0)
        recovery.resolve(1)
        expectTrue(recovery.shouldAttempt(1, at: 1))
        expectFalse(recovery.shouldAttempt(2, at: 1))
        recovery.retain([])
        expectTrue(recovery.shouldAttempt(2, at: 2))
        recovery.failed(2, at: 3)
        recovery = HideRecovery()
        expectTrue(recovery.shouldAttempt(2, at: 3.1))
    }
    func testRemovedRestrictionsAndSleepDiscardOnlyTheirAttempts() {
        var attempts = HideAttempts<Int>()
        for id in [1, 2] { _ = attempts.step(id, at: 0, appHidden: false, visibleWindows: true, fullScreenWindows: false) }
        attempts.retain([2])
        expectEqual(attempts.step(1, at: 300, appHidden: false, visibleWindows: true, fullScreenWindows: false).progress, .pending)
        expectEqual(attempts.step(2, at: 300, appHidden: false, visibleWindows: true, fullScreenWindows: false).progress, .failed)
        attempts = HideAttempts()
        expectEqual(attempts.step(1, at: 3600, appHidden: false, visibleWindows: true, fullScreenWindows: true).progress, .pending)
    }
    func testOtherChromeWindowFailurePreservesVerifiedTaskAndSchedule() {
        let settings = PrivateSettings(morningURL: URL(string: "https://example.org/tasks/")!)
        var gate = ChromeGate(settings: settings, existingWindowIDs: [1, 2], at: 0)
        let windows = [BrowserWindowSnapshot(id: 1, documentURL: settings.morningURL),
                       BrowserWindowSnapshot(id: 2, documentURL: URL(string: "https://example.net/"))]
        var health = BrowserHealth()
        let t = date("2026-12-18T09:00:00-08:00")
        var e = engine(at: t); e.startMorning(at: t)
        for time in [0.0, 8.1, 300.0, 600.0] {
            let decision = gate.evaluate(windows, at: time)
            expectEqual(decision.allowedID, 1)
            expectEqual(decision.minimizeIDs, [2])
            expectFalse(decision.shouldHideApplication)
            expectEqual(health.observe(at: time, verified: true, loading: false, windowControlFailed: true), .windowControlUnavailable)
            expectTrue(e.ledger.enabled)
            expectTrue(e.blocked("com.apple.Safari", at: t.addingTimeInterval(time)))
        }
        expectNil(health.observe(at: 601, verified: true, loading: false, windowControlFailed: false))
        let navigated = gate.evaluate([BrowserWindowSnapshot(id: 1, documentURL: URL(string: "https://example.net/"))], at: 602)
        expectTrue(navigated.shouldHideApplication)
    }
    func testMorningStartOpensAfterExactlyFifteenMinutes() {
        let t = date("2026-12-18T09:00:00-08:00")
        var e = engine(at: t)
        expectTrue(e.startMorning(at: t))
        expectEqual(e.phase(at: t), .morningFocus)
        expectEqual(e.morningRemaining(at: t.addingTimeInterval(600)), 300)
        expectFalse(e.startMorning(at: t.addingTimeInterval(600)))
        expectTrue(e.blocked("com.apple.Safari", at: t.addingTimeInterval(899)))
        expectFalse(e.blocked("com.apple.Safari", at: t.addingTimeInterval(900)))
        e.resetIfNeeded(at: t.addingTimeInterval(900))
        expectEqual(e.phase(at: t.addingTimeInterval(900)), .unrestricted)
    }
    func testMorningStartAndSkipCannotBypassNight() {
        let t = date("2026-12-18T06:59:59-08:00")
        var e = engine(at: t)
        expectFalse(e.startMorning(at: t))
        e.skipMorning(at: t)
        expectEqual(e.phase(at: t), .night)
        expectTrue(e.blocked("com.apple.Safari", at: t))
        expectEqual(e.phase(at: t.addingTimeInterval(1)), .awaitingMorning)
    }
    func testMorningSkipOnlyAffectsCurrentCycle() {
        let t = date("2026-12-18T09:00:00-08:00")
        var e = engine(at: t); e.ledger.used[chat] = 700
        e.skipMorning(at: t)
        expectEqual(e.phase(at: t), .unrestricted)
        expectTrue(e.ledger.enabled)
        expectEqual(e.ledger.used[chat], 700)
        e.resetIfNeeded(at: date("2026-12-19T00:30:00-08:00"))
        expectEqual(e.phase(at: date("2026-12-19T00:30:00-08:00")), .unrestricted)
        e.resetIfNeeded(at: date("2026-12-19T01:00:00-08:00"))
        expectEqual(e.phase(at: date("2026-12-19T01:00:00-08:00")), .night)
        expectEqual(e.phase(at: date("2026-12-19T07:00:00-08:00")), .awaitingMorning)
    }
    func testMorningDeadlineSurvivesRestartAndSleep() throws {
        let t = date("2026-12-18T09:00:00-08:00")
        var e = engine(at: t); e.startMorning(at: t)
        let saved = try JSONEncoder().encode(e.ledger)
        var restored = UsageEngine(ledger: try JSONDecoder().decode(Ledger.self, from: saved), schedule: schedule())
        restored.resetIfNeeded(at: t.addingTimeInterval(400))
        expectEqual(restored.morningRemaining(at: t.addingTimeInterval(400)), 500)
        restored.resetIfNeeded(at: t.addingTimeInterval(1000))
        expectEqual(restored.phase(at: t.addingTimeInterval(1000)), .unrestricted)
    }
    func testLegacyLedgerMigratesWithoutLosingUsage() throws {
        let t = date("2026-12-18T09:00:00-08:00")
        var ledger = Ledger(resetAt: schedule().resetAnchor(at: t)); ledger.enabled = true; ledger.used[chat] = 400
        let data = try JSONEncoder().encode(ledger)
        expectFalse(String(decoding: data, as: UTF8.self).contains("morning"))
        var e = UsageEngine(ledger: try JSONDecoder().decode(Ledger.self, from: data), schedule: schedule())
        e.resetIfNeeded(at: t)
        expectEqual(e.ledger.remaining(chat), 1400)
        expectEqual(e.phase(at: t), .awaitingMorning)
    }
    func testPrivateTaskWindowCannotNavigateToOtherSites() throws {
        let settings = PrivateSettings(morningURL: URL(string: "https://example.org/private-tasks/#/next")!)
        expectTrue(settings.isValid)
        expectTrue(settings.permitsNavigation(to: URL(string: "https://example.org/private-tasks/#/today")!))
        for url in ["https://example.org/another-page/", "https://example.org/private-tasks-extra/", "https://other.example.org/private-tasks/", "https://example.org:444/private-tasks/", "https://name:secret@example.org/private-tasks/", "http://example.org/private-tasks/", "file:///tmp/private-tasks/", "javascript:alert(1)"] {
            expectFalse(settings.permitsNavigation(to: URL(string: url)!))
        }
        expectFalse(PrivateSettings(morningURL: URL(string: "http://example.org/")!).isValid)
        let decoded = try JSONDecoder().decode(PrivateSettings.self, from: JSONEncoder().encode(settings))
        expectEqual(decoded, settings)
        let ledgerData = try JSONEncoder().encode(engine(at: date("2026-12-18T09:00:00-08:00")).ledger)
        expectFalse(String(decoding: ledgerData, as: UTF8.self).contains("example.org"))
    }
    func testChromeUsesExistingProfileWithoutIsolatedStorage() {
        let url = URL(string: "https://example.org/tasks/#/next")!
        let current = PrivateSettings(morningURL: url)
        expectEqual(current.chromeArguments, ["--app=" + url.absoluteString])
        let selected = PrivateSettings(morningURL: url, chromeProfileDirectory: "Profile 1")
        expectEqual(selected.chromeArguments, ["--profile-directory=Profile 1", "--app=" + url.absoluteString])
        for profile in ["../Other", "", "/tmp/profile", "Profile\n1", "--guest"] {
            let settings = PrivateSettings(morningURL: url, chromeProfileDirectory: profile)
            expectFalse(settings.isValid)
        }
        expectFalse(current.chromeArguments.contains { $0.hasPrefix("--user-data-dir") || $0 == "--incognito" || $0 == "--guest" })
    }
    func testChromeOnlyTaskWindowIsAllowed() {
        let task = URL(string: "https://example.org/tasks/#/next")!
        let other = URL(string: "https://example.net/")!
        var gate = ChromeGate(settings: PrivateSettings(morningURL: task), existingWindowIDs: [1], at: 0)
        let windows = [BrowserWindowSnapshot(id: 1, documentURL: other), BrowserWindowSnapshot(id: 2, documentURL: task), BrowserWindowSnapshot(id: 3, documentURL: task)]
        let result = gate.evaluate(windows, at: 1)
        expectEqual(result.allowedID, 2)
        expectEqual(result.minimizeIDs, [1, 3])
        // Navigating the selected window elsewhere must not exempt all of Chrome.
        let changed = gate.evaluate([BrowserWindowSnapshot(id: 1, documentURL: other), BrowserWindowSnapshot(id: 2, documentURL: other)], at: 2)
        expectNil(changed.allowedID)
        expectEqual(changed.minimizeIDs, [1, 2])
    }
    func testChromeLoadingGraceIsBoundedAndOnlyForOneNewWindow() {
        let settings = PrivateSettings(morningURL: URL(string: "https://example.org/tasks/")!)
        var gate = ChromeGate(settings: settings, existingWindowIDs: [1], at: 0)
        let windows = [1, 2, 3].map { BrowserWindowSnapshot(id: $0, documentURL: nil) }
        expectEqual(gate.evaluate(windows, at: 1).allowedID, 2)
        let result = gate.evaluate(windows, at: 2)
        expectEqual(result.minimizeIDs, [1, 3])
        let expired = gate.evaluate(windows, at: 10)
        expectNil(expired.allowedID)
        expectFalse(expired.loading)
        expectEqual(expired.minimizeIDs, [1, 2, 3])
    }
    func testChromeGateReacquiresClosedTaskWindow() {
        let url = URL(string: "https://example.org/tasks/")!
        var gate = ChromeGate(settings: PrivateSettings(morningURL: url), existingWindowIDs: [], at: 0)
        expectEqual(gate.evaluate([BrowserWindowSnapshot(id: 1, documentURL: url)], at: 1).allowedID, 1)
        expectEqual(gate.evaluate([BrowserWindowSnapshot(id: 2, documentURL: url)], at: 12).allowedID, 2)
    }
    func testMorningNightExceptionsRemainUnlimitedEvenAfterQuotaExhaustion() {
        let t = date("2026-12-18T09:00:00-08:00")
        var e = engine(at: t)
        for rule in Policy.timed { e.ledger.used[rule.id] = Policy.allowance }
        e.resetIfNeeded(at: t)
        for rule in Policy.unlimited + Policy.timed { expectFalse(e.blocked(rule.id, at: t)) }
        expectTrue(e.startMorning(at: t))
        for rule in Policy.unlimited + Policy.timed { expectFalse(e.blocked(rule.id, at: t.addingTimeInterval(60))) }
        let before = e.ledger.used
        e.sample(at: t, uptime: 0, activeApp: chat, interactive: true)
        e.sample(at: t.addingTimeInterval(600), uptime: 600, activeApp: signal, interactive: true)
        expectEqual(e.ledger.used, before)
        expectTrue(e.blocked("com.google.Chrome", at: t.addingTimeInterval(600)))
        expectTrue(e.blocked("com.apple.Safari", at: t.addingTimeInterval(600)))
    }
    func testMorningAccessDoesNotDisableTheFollowingNightQuota() {
        let t = date("2026-12-18T09:00:00-08:00")
        var e = engine(at: t)
        e.skipMorning(at: t)
        let night = date("2026-12-19T01:00:00-08:00")
        e.sample(at: night, uptime: 0, activeApp: chat, interactive: true)
        e.sample(at: night.addingTimeInterval(1800), uptime: 1800, activeApp: chat, interactive: true)
        expectTrue(e.blocked(chat, at: night.addingTimeInterval(1800)))
        expectFalse(e.blocked("com.spotify.client", at: night))
        let morning = date("2026-12-19T07:00:00-08:00")
        expectFalse(e.blocked(chat, at: morning))
        expectEqual(e.ledger.remaining(chat), 0)
    }
    func testLateChromeWindowClearsEarlierError() {
        let settings = PrivateSettings(morningURL: URL(string: "https://example.org/tasks/")!)
        var gate = ChromeGate(settings: settings, existingWindowIDs: [], at: 0)
        var health = BrowserHealth()
        for time in [11.0, 13.1] {
            let decision = gate.evaluate([], at: time)
            health.observe(at: time, verified: decision.allowedID != nil && !decision.loading,
                           loading: decision.loading, windowControlFailed: false)
        }
        expectEqual(health.issue, .taskWindowUnavailable)
        let ready = gate.evaluate([BrowserWindowSnapshot(id: 7, documentURL: settings.morningURL)], at: 14)
        expectEqual(ready.allowedID, 7)
        expectNil(health.observe(at: 14, verified: true, loading: ready.loading, windowControlFailed: false))
    }
    func testChromeTransientReadDoesNotDisplayOrLatchAnError() {
        var health = BrowserHealth()
        expectNil(health.observe(at: 0, verified: true, loading: false, windowControlFailed: false))
        expectNil(health.observe(at: 1, verified: false, loading: false, windowControlFailed: false))
        expectNil(health.observe(at: 2.9, verified: false, loading: false, windowControlFailed: false))
        expectNil(health.observe(at: 3, verified: true, loading: false, windowControlFailed: false))
        expectNil(health.observe(at: 4, verified: false, loading: false, windowControlFailed: false))
        expectNil(health.observe(at: 5.9, verified: false, loading: false, windowControlFailed: false))
        expectEqual(health.observe(at: 6.1, verified: false, loading: false, windowControlFailed: false), .taskWindowUnavailable)
        expectNil(health.observe(at: 7, verified: true, loading: false, windowControlFailed: false))
    }
    func testChromeRealWindowControlFailureIsNotHiddenByAValidPage() {
        var health = BrowserHealth()
        expectEqual(health.observe(at: 0, verified: true, loading: false, windowControlFailed: true), .windowControlUnavailable)
        expectEqual(health.observe(at: 1, verified: true, loading: false, windowControlFailed: true), .windowControlUnavailable)
        expectNil(health.observe(at: 2, verified: true, loading: false, windowControlFailed: false))
    }
    func testTrayTimerOnlyChangesAtWholeSecondsOrOnAppSwitch() {
        let a = TrayTimer(name: "ChatGPT", remaining: 899.9)
        let b = TrayTimer(name: "ChatGPT", remaining: 899.1)
        expectEqual(a, b)
        expectEqual(a.title, " 15:00")
        expectEqual(TrayTimer(name: "ChatGPT", remaining: 899).clock, "14:59")
        expectFalse(a == TrayTimer(name: "Signal", remaining: 899.9))
        expectTrue(a.tooltip.contains("ChatGPT"))
        expectEqual(TrayTimer(name: "Test", remaining: -1).clock, "00:00")
        expectEqual(TrayTimer(name: "Test", remaining: .nan).seconds, 0)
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
suite.testRaycastIsUnlimitedDuringNight()
print("PASS testRaycastIsUnlimitedDuringNight")
suite.testFullScreenExitThenVerifiedHide()
print("PASS testFullScreenExitThenVerifiedHide")
suite.testFullScreenRetriesDoNotToggleOrExtendDeadline()
print("PASS testFullScreenRetriesDoNotToggleOrExtendDeadline")
suite.testReopeningDuringHideConfirmationMustBeHiddenAgain()
print("PASS testReopeningDuringHideConfirmationMustBeHiddenAgain")
suite.testRepeatedReopeningDoesNotDisableWorkingHiding()
print("PASS testRepeatedReopeningDoesNotDisableWorkingHiding")
suite.testMorningWaitsForButtonAfterSeven()
print("PASS testMorningWaitsForButtonAfterSeven")
suite.testMorningStartOpensAfterExactlyFifteenMinutes()
print("PASS testMorningStartOpensAfterExactlyFifteenMinutes")
suite.testMorningStartAndSkipCannotBypassNight()
print("PASS testMorningStartAndSkipCannotBypassNight")
suite.testMorningSkipOnlyAffectsCurrentCycle()
print("PASS testMorningSkipOnlyAffectsCurrentCycle")
try suite.testMorningDeadlineSurvivesRestartAndSleep()
print("PASS testMorningDeadlineSurvivesRestartAndSleep")
try suite.testLegacyLedgerMigratesWithoutLosingUsage()
print("PASS testLegacyLedgerMigratesWithoutLosingUsage")
try suite.testPrivateTaskWindowCannotNavigateToOtherSites()
print("PASS testPrivateTaskWindowCannotNavigateToOtherSites")
suite.testChromeUsesExistingProfileWithoutIsolatedStorage()
print("PASS testChromeUsesExistingProfileWithoutIsolatedStorage")
suite.testChromeOnlyTaskWindowIsAllowed()
print("PASS testChromeOnlyTaskWindowIsAllowed")
suite.testChromeLoadingGraceIsBoundedAndOnlyForOneNewWindow()
print("PASS testChromeLoadingGraceIsBoundedAndOnlyForOneNewWindow")
suite.testChromeGateReacquiresClosedTaskWindow()
print("PASS testChromeGateReacquiresClosedTaskWindow")
suite.testMorningNightExceptionsRemainUnlimitedEvenAfterQuotaExhaustion()
print("PASS testMorningNightExceptionsRemainUnlimitedEvenAfterQuotaExhaustion")
suite.testMorningAccessDoesNotDisableTheFollowingNightQuota()
print("PASS testMorningAccessDoesNotDisableTheFollowingNightQuota")
suite.testLateChromeWindowClearsEarlierError()
print("PASS testLateChromeWindowClearsEarlierError")
suite.testChromeTransientReadDoesNotDisplayOrLatchAnError()
print("PASS testChromeTransientReadDoesNotDisplayOrLatchAnError")
suite.testChromeRealWindowControlFailureIsNotHiddenByAValidPage()
print("PASS testChromeRealWindowControlFailureIsNotHiddenByAValidPage")
suite.testTrayTimerOnlyChangesAtWholeSecondsOrOnAppSwitch()
print("PASS testTrayTimerOnlyChangesAtWholeSecondsOrOnAppSwitch")
suite.testAllowedChromeCancelsPreviousHideDeadline()
print("PASS testAllowedChromeCancelsPreviousHideDeadline")
suite.testRemovedRestrictionsAndSleepDiscardOnlyTheirAttempts()
print("PASS testRemovedRestrictionsAndSleepDiscardOnlyTheirAttempts")
suite.testOtherChromeWindowFailurePreservesVerifiedTaskAndSchedule()
print("PASS testOtherChromeWindowFailurePreservesVerifiedTaskAndSchedule")
suite.testHiddenFullscreenFlagDoesNotCauseFalseTimeout()
print("PASS testHiddenFullscreenFlagDoesNotCauseFalseTimeout")
suite.testMinimizedFallbackRequiresObservedSuppression()
print("PASS testMinimizedFallbackRequiresObservedSuppression")
suite.testVisibleWindowOverridesHiddenAndMinimizedFlags()
print("PASS testVisibleWindowOverridesHiddenAndMinimizedFlags")
suite.testFailedTargetDoesNotPauseOtherTargetsOrQuotas()
print("PASS testFailedTargetDoesNotPauseOtherTargetsOrQuotas")
suite.testHideRecoveryClearsOnSuccessRetryAndPolicyChange()
print("PASS testHideRecoveryClearsOnSuccessRetryAndPolicyChange")
print("All 41 core checks passed.")
