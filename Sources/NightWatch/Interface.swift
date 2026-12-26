import AppKit
import SwiftUI
import NightWatchCore

func clockText(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(ceil(seconds)))
    return String(format: "%02d:%02d", total / 60, total % 60)
}

struct Dashboard: View {
    @ObservedObject var controller: Controller
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack(spacing: 14) {
                    Image(systemName: "moon.zzz.fill").font(.system(size: 34)).foregroundStyle(.indigo)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("NightWatch").font(.largeTitle.weight(.semibold))
                        Text("Ночь · 01:00–07:00 · Утро · 15 минут").foregroundStyle(.secondary)
                    }
                    Spacer()
                    Label(controller.statusTitle,
                          systemImage: controller.enabled ? "checkmark.circle.fill" : "pause.circle")
                        .foregroundStyle(controller.enabled ? Color.green : Color.secondary)
                }
                if let error = controller.safetyError {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 10) {
                            Label("Блокировка приостановлена", systemImage: "exclamationmark.triangle.fill").font(.headline)
                            Text(error).textSelection(.enabled)
                            Button("Показать файл с остатками", action: controller.revealData)
                        }.frame(maxWidth: .infinity, alignment: .leading).padding(6)
                    }
                } else if !controller.enabled {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            Text("Ночью — меньше приложений").font(.title3.weight(.semibold))
                            Text("Ночью приложения скрываются с сохранением документов. После 07:00 сначала доступна страница задач; остальные приложения откроются через 15 минут после нажатия кнопки.")
                            if !controller.autostartInstalled {
                                Label("Для автозапуска сначала запустите Install.command из комплекта.", systemImage: "info.circle")
                                    .foregroundStyle(.secondary)
                            }
                            if !controller.accessibilityGranted {
                                Text("Разрешите NightWatch управлять приложениями в «Конфиденциальность и безопасность → Универсальный доступ». Это нужно для скрытия окон.")
                                    .foregroundStyle(.secondary)
                                Text("Если переключатель уже включён, удалите старую запись кнопкой «−» и добавьте NightWatch из ~/Applications заново.")
                                    .font(.callout).foregroundStyle(.secondary)
                                Button("Открыть разрешение macOS", action: controller.requestAccessibility)
                                    .disabled(controller.demo)
                            }
                            Button("Включить расписание", action: controller.enable)
                                .buttonStyle(.borderedProminent)
                                .disabled(controller.demo || !controller.accessibilityGranted)
                        }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    }
                } else {
                    Text(controller.isNight ? "Открывайте приложения с лимитом, когда они нужны. Время идёт только на переднем плане." : (controller.accessPhase == .unrestricted ? "Все приложения доступны. Следующий ночной режим начнётся в 01:00." : "Остальные приложения остаются скрытыми до завершения утреннего этапа. Finder, Ghostty и системные настройки доступны для восстановления."))
                        .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                if controller.accessPhase == .awaitingMorning || controller.accessPhase == .morningFocus {
                    GroupBox {
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text(controller.accessPhase == .awaitingMorning ? "Сначала — задачи на сегодня" : "15 минут на задачи").font(.title3.weight(.semibold))
                                Spacer()
                                if controller.accessPhase == .morningFocus {
                                    Text(clockText(controller.morningRemaining)).monospacedDigit().font(.title2.weight(.semibold))
                                }
                            }
                            Text(controller.accessPhase == .awaitingMorning ? "Нажмите кнопку, чтобы открыть страницу задач отдельным окном Chrome в вашем профиле и запустить 15-минутный отсчёт." : "Страница задач открыта в вашем Chrome. Остальные окна браузера сворачиваются до окончания отсчёта. Таймер отображается у края экрана.")
                                .fixedSize(horizontal: false, vertical: true)
                            if let error = controller.morningError { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
                            HStack {
                                Button(controller.accessPhase == .awaitingMorning ? "Начать утро · 15 минут" : "Открыть задачи", action: controller.startMorning)
                                    .buttonStyle(.borderedProminent).disabled(!controller.enabled)
                                Spacer()
                                Button("Пропустить и открыть всё", action: controller.skipMorning)
                                    .disabled(controller.demo)
                            }
                        }.padding(6).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        Text("По 30 минут за ночь").font(.headline)
                        Spacer()
                        Text("Осталось").foregroundStyle(.secondary)
                    }
                    ForEach(Policy.timed) { rule in
                        HStack(spacing: 12) {
                            AppIcon(id: rule.id)
                            Text(rule.name)
                            if controller.activeTimedID == rule.id { Image(systemName: "timer").foregroundStyle(.orange) }
                            Spacer()
                            Text(clockText(controller.engine.ledger.remaining(rule.id)))
                                .font(.system(.body, design: .monospaced).weight(.medium))
                                .foregroundStyle(controller.engine.ledger.remaining(rule.id) <= 60 ? Color.red : Color.primary)
                            Button { controller.open(rule) } label: { Image(systemName: "arrow.up.forward.app") }
                                .buttonStyle(.borderless).help("Открыть \(rule.name)")
                                .disabled(controller.enabled && controller.engine.blocked(rule.id, at: controller.now))
                        }.frame(height: 32)
                        if rule.id != Policy.timed.last?.id { Divider() }
                    }
                }
                Divider()
                VStack(alignment: .leading, spacing: 8) {
                    Text("Без лимита ночью").font(.headline)
                    Text(Policy.unlimited.map(\.name).joined(separator: " · "))
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Системные настройки и системный интерфейс macOS доступны для восстановления. Остальные приложения ночью скрываются.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Напоминания").font(.headline)
                    Text("До 01:00: за 60, 30, 15 и 5 минут.\nОстаток лимита: 15, 10, 5 и 1 минута.")
                    Button("Показать пример напоминания", action: controller.previewReminder)
                }
                Divider()
                Text("Закрытие этого окна оставит расписание работающим. Для удаления используйте Uninstall.command или инструкцию в README. Ghostty и Finder всегда доступны.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(28)
        }.frame(minWidth: 600, minHeight: 640).background(Color(nsColor: .windowBackgroundColor))
    }
}

struct AppIcon: View {
    let id: String
    var body: some View {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 26, height: 26)
        } else {
            Image(systemName: "app").frame(width: 26, height: 26)
        }
    }
}

final class PassivePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class OverlayManager {
    private var timerPanel: NSPanel?
    private var timerLabel: NSTextField?
    private var timerName: NSTextField?
    private var reminderPanel: NSPanel?
    private var shields: [NSPanel] = []
    private var shieldDismiss: DispatchWorkItem?
    private var reminderDismiss: DispatchWorkItem?
    private func panel(size: NSSize, level: NSWindow.Level, mouse: Bool = false) -> NSPanel {
        let p = PassivePanel(contentRect: NSRect(origin: .zero, size: size),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        p.level = level
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = true
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.ignoresMouseEvents = !mouse
        p.isReleasedWhenClosed = false
        return p
    }
    func showTimer(name: String, seconds: TimeInterval) {
        if timerPanel == nil {
            let p = panel(size: NSSize(width: 210, height: 78), level: .statusBar)
            let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 210, height: 78))
            bg.material = .hudWindow
            bg.state = .active
            bg.wantsLayer = true
            bg.layer?.cornerRadius = 12
            let nameField = NSTextField(labelWithString: name)
            nameField.font = .systemFont(ofSize: 13, weight: .medium)
            nameField.frame = NSRect(x: 18, y: 48, width: 175, height: 18)
            let timeField = NSTextField(labelWithString: clockText(seconds))
            timeField.font = .monospacedDigitSystemFont(ofSize: 30, weight: .semibold)
            timeField.frame = NSRect(x: 17, y: 9, width: 175, height: 38)
            bg.addSubview(nameField); bg.addSubview(timeField)
            p.contentView = bg
            timerPanel = p; timerName = nameField; timerLabel = timeField
        }
        timerName?.stringValue = name
        timerLabel?.stringValue = clockText(seconds)
        timerLabel?.textColor = seconds <= 60 ? .systemRed : (seconds <= 300 ? .systemOrange : .labelColor)
        timerPanel?.setAccessibilityLabel("\(name), осталось \(clockText(seconds))")
        if let screen = NSScreen.main {
            timerPanel?.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 226, y: screen.visibleFrame.minY + 18))
        }
        timerPanel?.orderFrontRegardless()
    }
    func hideTimer() { timerPanel?.orderOut(nil) }
    func showReminder(title: String, message: String, urgent: Bool) {
        reminderDismiss?.cancel()
        reminderPanel?.orderOut(nil)
        let p = panel(size: NSSize(width: 560, height: 180), level: .screenSaver, mouse: true)
        p.contentView = NSHostingView(rootView: ReminderView(title: title, message: message, urgent: urgent) { [weak p] in p?.orderOut(nil) })
        if let screen = NSScreen.main {
            p.setFrameOrigin(NSPoint(x: screen.visibleFrame.midX - 280, y: screen.visibleFrame.maxY - 204))
        }
        reminderPanel = p
        p.orderFrontRegardless()
        NSSound(named: urgent ? "Glass" : "Tink")?.play()
        let work = DispatchWorkItem { [weak p] in p?.orderOut(nil) }
        reminderDismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 9, execute: work)
    }
    func shield(name: String, timedOnEntry: Bool, morning: Bool = false) {
        shieldDismiss?.cancel()
        for p in shields { p.orderOut(nil) }
        shields = NSScreen.screens.map { screen in
            let p = panel(size: screen.visibleFrame.size, level: NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue - 1), mouse: true)
            p.hasShadow = false
            p.setFrame(screen.visibleFrame, display: false)
            p.contentView = NSHostingView(rootView: ShieldView(name: name, timedOnEntry: timedOnEntry, morning: morning))
            p.orderFrontRegardless()
            return p
        }
        // The shield is always temporary; it cannot strand the user behind a fullscreen window.
        let work = DispatchWorkItem { [weak self] in self?.shields.forEach { $0.orderOut(nil) }; self?.shields = [] }
        shieldDismiss = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }
    func hideAll() {
        shieldDismiss?.cancel(); reminderDismiss?.cancel()
        shields.forEach { $0.orderOut(nil) }; shields = []
        timerPanel?.orderOut(nil); reminderPanel?.orderOut(nil)
    }
}

struct ReminderView: View {
    let title: String
    let message: String
    let urgent: Bool
    let dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            Image(systemName: urgent ? "exclamationmark.circle.fill" : "moon.fill")
                .font(.system(size: 34)).foregroundStyle(urgent ? Color.orange : Color.indigo)
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.system(size: 23, weight: .semibold)).fixedSize(horizontal: false, vertical: true)
                Text(message).font(.system(size: 15)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button(action: dismiss) { Image(systemName: "xmark").padding(4) }
                .buttonStyle(.borderless).accessibilityLabel("Закрыть напоминание")
        }.padding(24).frame(width: 560, height: 180, alignment: .center)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct ShieldView: View {
    let name: String
    let timedOnEntry: Bool
    let morning: Bool
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "moon.zzz.fill").font(.system(size: 40)).foregroundStyle(.indigo)
            Text(timedOnEntry ? "Начался ночной режим" : "\(name) скрывается").font(.title.weight(.semibold))
            Text(morning ? "Начните утренние задачи или пропустите этап через значок NightWatch." : (timedOnEntry ? "Приложения с лимитом можно открыть снова." : "Приложение станет доступно после утреннего этапа.")).foregroundStyle(.secondary)
            Button("Открыть Finder") {
                _ = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first?.activate(options: [])
            }.buttonStyle(.bordered)
        }.frame(maxWidth: .infinity, maxHeight: .infinity).background(Color(nsColor: .windowBackgroundColor))
    }
}
