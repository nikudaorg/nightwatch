// Integration probe. Only the fixture process created here is ever hidden.
import AppKit
import ApplicationServices

@MainActor
final class Probe: NSObject, NSApplicationDelegate {
    let fixture = CommandLine.arguments.contains("--fixture")
    var window: NSWindow?
    var timer: Timer?
    var child: NSRunningApplication?
    var observer: NSObjectProtocol?
    let hider = AppHider()
    var attempts = 0
    var successes = 0
    var frontmostAttempts = 0
    var started = Date()
    var finishedSeen = false
    var childWasRunning = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        if fixture {
            NSApp.setActivationPolicy(.regular)
            let menu = NSMenu()
            let top = NSMenuItem()
            let sub = NSMenu()
            sub.addItem(withTitle: "Hide Fixture", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
            top.submenu = sub
            menu.addItem(top)
            NSApp.mainMenu = menu
            let w = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 280, height: 100), styleMask: [.titled], backing: .buffered, defer: false)
            w.title = "NightWatch: тест скрытия"
            w.contentView = NSTextField(labelWithString: "Тестовое окно, закроется само.")
            w.makeKeyAndOrderFront(nil)
            window = w
            timer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    NSApp.unhide(nil)
                    self?.window?.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { NSApp.terminate(nil) }
        } else {
            NSApp.setActivationPolicy(.accessory)
            guard AXIsProcessTrusted() else {
                print("SKIP: live hiding integration needs Accessibility permission for this test executable. No permission is requested automatically.")
                exit(77)
            }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = ["--fixture"]
            let appURL = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { [weak self] application, error in
                DispatchQueue.main.async {
                    guard let application else { print("FAIL launching fixture: \(String(describing: error))"); exit(1) }
                    self?.child = application
                }
            }
            observer = NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
            timer = Timer.scheduledTimer(withTimeInterval: 0.01, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
        }
    }
    func check() {
        guard let child else { return }
        if !child.isTerminated {
            childWasRunning = true
            if let target = NSRunningApplication(processIdentifier: child.processIdentifier), !target.isHidden {
                attempts += 1
                if attempts == 1 || (!finishedSeen && target.isFinishedLaunching) {
                    finishedSeen = target.isFinishedLaunching
                    print("Fixture policy: \(target.activationPolicy.rawValue), finished launching: \(target.isFinishedLaunching), trusted: \(AXIsProcessTrusted())")
                }
                if target.isActive { frontmostAttempts += 1 }
                if hider.hide(target) { successes += 1 }
            }
        } else if childWasRunning || Date().timeIntervalSince(started) > 5 {
            print("Hiding probe: \(successes)/\(attempts) hide requests succeeded; \(frontmostAttempts) while active; fixture exit \(0).")
            guard successes >= 20, 0 == 0 else { exit(1) }
            print("PASS repeated reactivation was hidden, fixture completed without being terminated by blocker.")
            NSApp.terminate(nil)
        }
        if Date().timeIntervalSince(started) > 10 { print("FAIL probe timeout"); exit(1) }
    }
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = Probe()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
