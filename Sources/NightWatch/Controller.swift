import AppKit
import SwiftUI
import NightWatchCore
import Carbon
import ApplicationServices

@MainActor
final class Controller: ObservableObject {
    @Published var revision = 0
    @Published var safetyError: String?
    @Published var activeTimedID: String?
    @Published var isNight = false
    @Published var accessibilityGranted = AXIsProcessTrusted()
    @Published var now = Date()
    let store: LedgerStore
    var engine: UsageEngine
    let demo: Bool
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var lastTick = Date()
    private var lastSave = Date.distantPast
    private var lastNightStart: Date?
    private var interactive = true
    private var failures: [pid_t: Int] = [:]
    private var exhaustionShown: Set<String> = []
    private var ui: OverlayManager?
    private let hider = AppHider()
    private var visibleOwners: Set<pid_t> = []
    private var permissionCheckedAt = Date.distantPast
    private let ownID = Bundle.main.bundleIdentifier ?? "local.nightwatch.app"
    private var pendingReminders: [(String, String, Bool)] = []
    private var nextReminderAt = Date.distantPast
    var shuttingDown = false

    init(demo: Bool = false) {
        self.demo = demo
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/NightWatch")
        store = LedgerStore(url: dir.appendingPathComponent("usage.json"))
        let fallback = Ledger(resetAt: NightSchedule().resetAnchor(at: Date()))
        do { engine = UsageEngine(ledger: try store.load(fallback: fallback)) }
        catch { engine = UsageEngine(ledger: fallback); safetyError = "Не удалось прочитать остатки. Расписание приостановлено. Данные сохранены для восстановления: \(store.url.path)" }
    }
    var enabled: Bool { engine.ledger.enabled && accessibilityGranted && safetyError == nil && !demo }
    var autostartInstalled: Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/local.nightwatch.agent.plist")
    }
    func start() {
        ui = OverlayManager()
        if demo {
            ui?.showTimer(name: "Safari", seconds: 17 * 60 + 42)
            return
        }
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.didLaunchApplicationNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            })
        }
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.screensDidSleepNotification,
                     NSWorkspace.sessionDidResignActiveNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.suspend() }
            })
        }
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification,
                     NSWorkspace.sessionDidBecomeActiveNotification] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.resume() }
            })
        }
        observers.append(nc.addObserver(forName: NSWorkspace.willPowerOffNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.shuttingDown = true; self?.suspend() }
        })
        let dc = DistributedNotificationCenter.default()
        observers.append(dc.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.suspend() }
        })
        observers.append(dc.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resume() }
        })
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        tick()
    }
    func enable() {
        accessibilityGranted = AXIsProcessTrusted()
        guard !demo, safetyError == nil, accessibilityGranted else { return }
        engine.ledger.enabled = true
        engine.breakContinuity()
        lastNightStart = nil
        if persist() { tick() }
    }
    func suspend() {
        tick()
        interactive = false
        engine.breakContinuity()
        _ = persist()
        ui?.hideAll()
    }
    func resume() {
        interactive = true
        engine.breakContinuity()
        lastTick = Date()
        tick()
    }
    @discardableResult
    func persist() -> Bool {
        guard !demo, safetyError == nil else { return false }
        do { try store.save(engine.ledger); lastSave = Date(); return true }
        catch { failOpen("Не удалось сохранить остатки. Блокировка приостановлена: \(error.localizedDescription)"); return false }
    }
    private func failOpen(_ message: String) {
        guard safetyError == nil else { return }
        safetyError = message
        engine.breakContinuity()
        ui?.hideAll()
        ui?.showReminder(title: "Расписание приостановлено", message: message, urgent: true)
        revision += 1
    }
    private func exempt(_ app: NSRunningApplication) -> Bool {
        if app.processIdentifier == ProcessInfo.processInfo.processIdentifier ||
            app.bundleIdentifier == ownID || app.bundleIdentifier == "com.apple.systempreferences" { return true }
        if app.activationPolicy == .prohibited { return true }
        if app.activationPolicy == .accessory {
            // System agents and invisible menu-bar utilities are not ordinary app windows.
            if app.bundleURL?.path.hasPrefix("/System/Library/") == true { return true }
            return !visibleOwners.contains(app.processIdentifier)
        }
        return false
    }
    private var ticking = false
    func tick() {
        guard !demo, !ticking else { return }
        ticking = true
        defer { ticking = false }
        let date = Date()
        if date.timeIntervalSince(permissionCheckedAt) >= 1 {
            accessibilityGranted = AXIsProcessTrusted()
            permissionCheckedAt = date
        }
        if !FileManager.default.fileExists(atPath: Bundle.main.bundleURL.path) {
            shuttingDown = true
            NSApp.terminate(nil)
            return
        }
        now = date
        let night = engine.schedule.interval(at: date)
        isNight = night != nil
        let front = NSWorkspace.shared.frontmostApplication
        let enteredNight = enabled && night != nil && lastNightStart != night?.start
        if enteredNight {
            // Never charge an app left open overnight or during a restart.
            engine.breakContinuity()
            engine.resetIfNeeded(at: date)
            lastNightStart = night?.start
            exhaustionShown = []
        }
        if night == nil { lastNightStart = nil }
        let id = front?.bundleIdentifier
        let reminders = engine.sample(at: date, uptime: ProcessInfo.processInfo.systemUptime,
                                      activeApp: id, interactive: interactive && enabled && !enteredNight && front?.isHidden == false)
        for r in reminders { enqueue(r) }
        for r in engine.preNightReminders(from: lastTick, to: date) { enqueue(r) }
        lastTick = date
        if enabled && interactive, night != nil {
            visibleOwners = hider.visibleOwners()
            for app in NSWorkspace.shared.runningApplications where !exempt(app) {
                let appID = app.bundleIdentifier ?? "unknown.\(app.processIdentifier)"
                if engine.blocked(appID, at: date) || (enteredNight && Policy.isTimed(appID)) {
                    hide(app, timedOnEntry: enteredNight && Policy.isTimed(appID))
                }
            }
        }
        if enabled, interactive, !enteredNight, let id, Policy.isTimed(id),
           front?.isHidden == false, night != nil, engine.ledger.remaining(id) > 0 {
            activeTimedID = id
            ui?.showTimer(name: Policy.timed.first { $0.id == id }!.name, seconds: engine.ledger.remaining(id))
        } else { activeTimedID = nil; ui?.hideTimer() }
        if enabled && date.timeIntervalSince(lastSave) >= 1 { _ = persist() }
        if date >= nextReminderAt && !pendingReminders.isEmpty && interactive {
            let r = pendingReminders.removeFirst()
            ui?.showReminder(title: r.0, message: r.1, urgent: r.2)
            nextReminderAt = date.addingTimeInterval(10)
        }
        // All displays update at 10 Hz; the status window uses whole-second labels.
        revision += 1
    }
    private func hide(_ app: NSRunningApplication, timedOnEntry: Bool) {
        guard enabled, !app.isTerminated, !app.isHidden || visibleOwners.contains(app.processIdentifier) else { return }
        let front = app.isActive
        if front { ui?.shield(name: app.localizedName ?? "Приложение", timedOnEntry: timedOnEntry) }
        let success = hider.hide(app)
        if success {
            failures[app.processIdentifier] = nil
        } else if !app.isTerminated {
            failures[app.processIdentifier, default: 0] += 1
            if failures[app.processIdentifier, default: 0] >= 3 {
                failOpen("macOS не разрешила скрыть \(app.localizedName ?? "приложение"). Откройте NightWatch для диагностики.")
            }
        }
        if front {
            let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
            _ = finder?.activate(options: [])
            engine.breakContinuity()
        }
        if !timedOnEntry, let id = app.bundleIdentifier, Policy.isTimed(id), exhaustionShown.insert(id).inserted {
            pendingReminders.append(("\(app.localizedName ?? "Приложение"): время закончилось", "Приложение скрыто. Следующий лимит — в 01:00. Без ограничений — с 07:00.", true))
        }
    }
    private func enqueue(_ reminder: Reminder) {
        if let id = reminder.appID {
            let name = Policy.timed.first { $0.id == id }?.name ?? id
            pendingReminders.append(("\(name) · осталось \(reminder.minutes) мин", "Лимит расходуется, пока приложение на переднем плане. После окончания оно будет скрыто.", reminder.minutes <= 5))
        } else {
            pendingReminders.append(("До ночного режима — \(reminder.minutes) мин", "В 01:00 приложения будут скрыты. У пяти приложений останется по 30 минут до 07:00.", reminder.minutes <= 5))
        }
    }
    func previewReminder() {
        ui?.showReminder(title: "ChatGPT · осталось 5 мин", message: "Пример напоминания. Оно появится поверх окон и исчезнет автоматически.", urgent: true)
    }
    func open(_ rule: AppRule) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rule.id) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }
    func revealData() { NSWorkspace.shared.activateFileViewerSelecting([store.url]) }
    func requestAccessibility() {
        guard !demo else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        accessibilityGranted = AXIsProcessTrustedWithOptions(options)
        if !accessibilityGranted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
