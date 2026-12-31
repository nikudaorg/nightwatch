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
    @Published var accessPhase: AccessPhase = .unrestricted
    @Published var morningError: String?
    @Published private(set) var hideFailures: [pid_t: String] = [:]
    @Published private(set) var trayTimer: TrayTimer?
    let store: LedgerStore
    var engine: UsageEngine
    let demo: Bool
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var lastTick = Date()
    private var lastSave = Date.distantPast
    private var lastNightStart: Date?
    private var interactive = true
    private var nightEntryHides: Set<pid_t> = []
    private var exhaustionShown: Set<String> = []
    private var ui: OverlayManager?
    private let hider = AppHider()
    private var hideRecovery = HideRecovery<pid_t>()
    private var visibleOwners: Set<pid_t> = []
    private var permissionCheckedAt = Date.distantPast
    private let ownID = Bundle.main.bundleIdentifier ?? "local.nightwatch.app"
    private var pendingReminders: [(String, String, Bool)] = []
    private var nextReminderAt = Date.distantPast
    private var lastAccessPhase: AccessPhase?
    private var lastStatusWrite = Date.distantPast
    private let morningWindow = MorningWindow()
    var shuttingDown = false

    init(demo: Bool = false) {
        self.demo = demo
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/NightWatch")
        store = LedgerStore(url: dir.appendingPathComponent("usage.json"))
        let fallback = Ledger(resetAt: NightSchedule().resetAnchor(at: Date()))
        do {
            var loaded = try store.load(fallback: fallback)
            // An update during the existing unrestricted day must not hide the user's
            // current work. The next 01:00 cycle arms the first morning gate.
            if loaded.enabled && loaded.morning == nil && NightSchedule().interval(at: Date()) == nil {
                var migration = MorningState(cycleAt: NightSchedule().resetAnchor(at: Date()))
                migration.completed = true
                loaded.morning = migration
            }
            engine = UsageEngine(ledger: loaded)
        }
        catch { engine = UsageEngine(ledger: fallback); safetyError = "Не удалось прочитать остатки. Расписание приостановлено. Данные сохранены для восстановления: \(store.url.path)" }
    }
    var enabled: Bool { engine.ledger.enabled && accessibilityGranted && safetyError == nil && !demo }
    var morningRemaining: TimeInterval { engine.morningRemaining(at: now) }
    var isMorning: Bool { accessPhase == .awaitingMorning || accessPhase == .morningFocus }
    var statusTitle: String {
        guard enabled else { return "Не включено" }
        switch accessPhase {
        case .night: return "Ночной режим"
        case .awaitingMorning: return "Начните утро"
        case .morningFocus: return "Утренние задачи"
        case .unrestricted: return "Всё доступно"
        }
    }
    var privateSettingsURL: URL { store.url.deletingLastPathComponent().appendingPathComponent("private-settings.json") }
    var autostartInstalled: Bool {
        FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/local.nightwatch.agent.plist")
    }
    func start() {
        ui = OverlayManager()
        morningWindow.onError = { [weak self] message in self?.morningError = message }
        if demo {
            if CommandLine.arguments.contains("--demo-morning") {
                now = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: Date())!
                engine.ledger.enabled = true
                engine.resetIfNeeded(at: now)
                engine.ledger.morning = MorningState(cycleAt: engine.ledger.resetAt)
                _ = engine.startMorning(at: now.addingTimeInterval(-120))
                accessPhase = .morningFocus
                setTrayTimer(name: "Утренние задачи", remaining: morningRemaining)
            } else { setTrayTimer(name: "ChatGPT", remaining: 17 * 60 + 42) }
            if CommandLine.arguments.contains("--demo-hide-error") {
                engine.ledger.enabled = true
                hideFailures = [123: "Google Chrome"]
            }
            return
        }
        _ = persist()
        let nc = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didUnhideApplicationNotification,
                     NSWorkspace.didHideApplicationNotification, NSWorkspace.didTerminateApplicationNotification,
                     NSWorkspace.didLaunchApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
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
        // Resume a persisted, already running morning session. Opening a task here
        // reuses its existing Chrome window and never restarts the saved deadline.
        if enabled, engine.phase(at: Date()) == .morningFocus { startMorning() }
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
        hider.reset()
        morningWindow.breakContinuity()
        engine.breakContinuity()
        _ = persist()
        ui?.hideAll()
        trayTimer = nil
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
        trayTimer = nil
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
        defer { ticking = false; writeRuntimeStatus() }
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
        engine.resetIfNeeded(at: date)
        accessPhase = engine.phase(at: date)
        let enteringMorning = enabled && (accessPhase == .awaitingMorning || accessPhase == .morningFocus) &&
            (lastAccessPhase != accessPhase && lastAccessPhase != .morningFocus && lastAccessPhase != .awaitingMorning)
        if accessPhase == .night { morningWindow.hide() }
        if enabled && lastAccessPhase == .morningFocus && accessPhase == .unrestricted {
            ui?.showReminder(title: "Утренний этап завершён", message: "Прошло 15 минут. Все приложения доступны.", urgent: false)
        }
        lastAccessPhase = accessPhase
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
            nightEntryHides = Set(NSWorkspace.shared.runningApplications.filter {
                $0.bundleIdentifier.map(Policy.isTimed) == true
            }.map(\.processIdentifier))
        }
        if night == nil || !enabled {
            if night == nil { lastNightStart = nil }
            nightEntryHides = []
            if accessPhase == .unrestricted || !enabled { hider.reset() }
        }
        if accessPhase == .unrestricted || !enabled {
            hideFailures = [:]
            hideRecovery = HideRecovery()
        }
        let id = front?.bundleIdentifier
        let reminders = engine.sample(at: date, uptime: ProcessInfo.processInfo.systemUptime,
                                      activeApp: id, interactive: interactive && enabled && !enteredNight &&
                                      !nightEntryHides.contains(front?.processIdentifier ?? -1) && front?.isHidden == false)
        for r in reminders { enqueue(r) }
        for r in engine.preNightReminders(from: lastTick, to: date) { enqueue(r) }
        lastTick = date
        if enabled && interactive, accessPhase != .unrestricted {
            guard let owners = hider.visibleOwners() else {
                failOpen("Не удалось проверить видимость окон macOS. Блокировка приостановлена.")
                return
            }
            visibleOwners = owners
            let running = NSWorkspace.shared.runningApplications
            let pids = Set(running.map(\.processIdentifier))
            nightEntryHides.formIntersection(pids)
            hider.retainApplications(pids)
            var chromeAllowed: Bool?
            var restrictedPIDs: Set<pid_t> = []
            for app in running where !exempt(app) {
                let appID = app.bundleIdentifier ?? "unknown.\(app.processIdentifier)"
                if accessPhase == .morningFocus && morningWindow.isActive && MorningWindow.isChromeApplication(appID) {
                    if chromeAllowed == nil { chromeAllowed = morningWindow.enforce() }
                    if chromeAllowed == false {
                        restrictedPIDs.insert(app.processIdentifier)
                        morningWindow.markSuppressed()
                        hide(app, timedOnEntry: false)
                    } else {
                        hider.cancel(app.processIdentifier)
                        clearHideFailure(app.processIdentifier)
                    }
                    continue
                }
                if engine.blocked(appID, at: date) || nightEntryHides.contains(app.processIdentifier) {
                    restrictedPIDs.insert(app.processIdentifier)
                    hide(app, timedOnEntry: nightEntryHides.contains(app.processIdentifier))
                } else {
                    hider.cancel(app.processIdentifier)
                    clearHideFailure(app.processIdentifier)
                }
            }
            hider.retainApplications(restrictedPIDs)
            hideRecovery.retain(restrictedPIDs)
            hideFailures = hideFailures.filter { restrictedPIDs.contains($0.key) }
        }
        if enabled, interactive, accessPhase == .morningFocus {
            activeTimedID = nil
            setTrayTimer(name: "Утренние задачи", remaining: morningRemaining)
        } else if enabled, interactive, !enteredNight, let id, Policy.isTimed(id),
           !nightEntryHides.contains(front?.processIdentifier ?? -1),
           front?.isHidden == false, night != nil, engine.ledger.remaining(id) > 0 {
            activeTimedID = id
            setTrayTimer(name: Policy.timed.first { $0.id == id }!.name, remaining: engine.ledger.remaining(id))
        } else { activeTimedID = nil; trayTimer = nil }
        if enabled && date.timeIntervalSince(lastSave) >= 1 { _ = persist() }
        morningWindow.update(remaining: morningRemaining)
        if enteringMorning && interactive { onShowDashboard?() }
        if date >= nextReminderAt && !pendingReminders.isEmpty && interactive {
            let r = pendingReminders.removeFirst()
            ui?.showReminder(title: r.0, message: r.1, urgent: r.2)
            nextReminderAt = date.addingTimeInterval(10)
        }
        // All displays update at 10 Hz; the status window uses whole-second labels.
        revision += 1
    }
    private func hide(_ app: NSRunningApplication, timedOnEntry: Bool) {
        guard enabled, !app.isTerminated else { return }
        let pid = app.processIdentifier
        let uptime = ProcessInfo.processInfo.systemUptime
        guard hideRecovery.shouldAttempt(pid, at: uptime) else { return }
        let front = app.isActive
        let progress = hider.hide(app, visibleOwners: visibleOwners, verify: timedOnEntry)
        if progress == .hidden {
            nightEntryHides.remove(pid)
            clearHideFailure(pid)
        }
        if progress == .failed {
            let name = app.localizedName ?? "Приложение"
            let firstFailure = hideFailures[pid] == nil
            hideFailures[pid] = name
            hideRecovery.failed(pid, at: uptime)
            // Store only boolean/count/error metadata, never titles or page URLs.
            var diagnostic = hider.failureDiagnostic(for: app)
            diagnostic["phase"] = accessPhase.rawValue
            diagnostic["sourceRevision"] = Bundle.main.object(forInfoDictionaryKey: "NightWatchSourceRevision") as? String ?? "unknown"
            if let data = try? JSONSerialization.data(withJSONObject: diagnostic) {
                try? data.write(to: store.url.deletingLastPathComponent().appendingPathComponent("hiding-diagnostic.json"), options: .atomic)
            }
            hider.cancel(pid)
            ui?.hideShields()
            if firstFailure {
                ui?.showReminder(title: "Не удалось скрыть \(name)",
                                 message: "Остальные ограничения работают. NightWatch повторит попытку через 30 секунд. Повторить сейчас можно в его окне.", urgent: false)
            }
            return
        }
        if front && progress == .pending {
            ui?.shield(name: app.localizedName ?? "Приложение", timedOnEntry: timedOnEntry,
                       morning: accessPhase == .awaitingMorning || accessPhase == .morningFocus)
            let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first
            _ = finder?.activate(options: [])
            engine.breakContinuity()
        }
        if accessPhase == .night, !timedOnEntry, let id = app.bundleIdentifier, Policy.isTimed(id),
           engine.ledger.remaining(id) <= 0, exhaustionShown.insert(id).inserted {
            pendingReminders.append(("\(app.localizedName ?? "Приложение"): время закончилось", "Приложение скрыто. Следующий лимит — в 01:00. Без ограничений — с 07:00.", true))
        }
    }
    private func clearHideFailure(_ pid: pid_t) {
        if hideFailures[pid] != nil { hideFailures[pid] = nil }
        hideRecovery.resolve(pid)
    }
    func retryHiding() {
        hider.reset()
        hideRecovery = HideRecovery()
        // Keep the warning until an observation confirms recovery.
        tick()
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
    var onShowDashboard: (() -> Void)?
    private func setTrayTimer(name: String, remaining: TimeInterval) {
        let value = TrayTimer(name: name, remaining: remaining)
        if trayTimer != value { trayTimer = value }
    }
    private func writeRuntimeStatus() {
        guard !demo, Date().timeIntervalSince(lastStatusWrite) >= 5 else { return }
        lastStatusWrite = Date()
        runRequestedChromeDiagnostic()
        let status = RuntimeStatus(version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
                                   sourceRevision: Bundle.main.object(forInfoDictionaryKey: "NightWatchSourceRevision") as? String ?? "unknown",
                                   phase: accessPhase.rawValue, scheduleRequested: engine.ledger.enabled,
                                   accessibilityGranted: accessibilityGranted, enforcementActive: enabled,
                                   interactive: interactive, privatePageConfigured: FileManager.default.fileExists(atPath: privateSettingsURL.path),
                                   chromeTaskWindowVerified: morningWindow.hasVerifiedTaskWindow, morningError: morningError,
                                   degradedApplications: hideFailures.values.sorted(),
                                   timerLocation: "menuBar", trayTimerActive: trayTimer != nil,
                                   safetyError: safetyError, updatedAt: Date())
        guard let data = try? JSONEncoder().encode(status) else { return }
        try? data.write(to: store.url.deletingLastPathComponent().appendingPathComponent("status.json"), options: .atomic)
    }
    private func runRequestedChromeDiagnostic() {
        let folder = store.url.deletingLastPathComponent()
        let request = folder.appendingPathComponent("chrome-check.request")
        guard FileManager.default.fileExists(atPath: request.path) else { return }
        try? FileManager.default.removeItem(at: request)
        let settings = (try? Data(contentsOf: privateSettingsURL)).flatMap { try? JSONDecoder().decode(PrivateSettings.self, from: $0) }
        let trusted = AXIsProcessTrusted()
        let result = trusted ? morningWindow.diagnosticCounts(settings: settings) : (running: false, windows: 0, readableDocuments: 0, matchingDocuments: 0)
        // Runs in the actual LaunchAgent process, whose TCC identity can differ
        // from a diagnostic binary launched by a terminal/automation parent.
        let summary: [String: Any] = ["trusted": trusted, "running": result.running,
                                      "windows": result.windows, "readableDocuments": result.readableDocuments,
                                      "matchingDocuments": result.matchingDocuments,
                                      "access": trusted ? morningWindow.diagnosticAccess(settings: settings) : [],
                                      "sourceRevision": Bundle.main.object(forInfoDictionaryKey: "NightWatchSourceRevision") as? String ?? "unknown"]
        guard let data = try? JSONSerialization.data(withJSONObject: summary) else { return }
        try? data.write(to: folder.appendingPathComponent("chrome-diagnostic.json"), options: .atomic)
    }
    func startMorning() {
        guard enabled, !isNight else { return }
        guard let data = try? Data(contentsOf: privateSettingsURL),
              let settings = try? JSONDecoder().decode(PrivateSettings.self, from: data), settings.isValid else {
            morningError = "Страница задач не настроена. Локальные настройки находятся в Library/Application Support/NightWatch/private-settings.json. Можно пропустить утренний этап."
            return
        }
        morningError = nil
        let started = engine.startMorning(at: Date())
        guard persist() else { return }
        guard morningWindow.open(settings: settings, remaining: engine.morningRemaining(at: Date())) else {
            if started { engine.ledger.morning?.unlockAt = nil; _ = persist() }
            tick()
            return
        }
        tick()
    }
    func skipMorning() {
        guard !isNight, engine.ledger.enabled else { return }
        engine.skipMorning(at: Date())
        morningError = nil
        guard persist() else { return }
        engine.breakContinuity()
        hider.reset()
        ui?.hideAll()
        tick()
    }
    func requestAccessibility() {
        guard !demo else { return }
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        accessibilityGranted = AXIsProcessTrustedWithOptions(options)
        if !accessibilityGranted, let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}
