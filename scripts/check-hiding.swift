// Only the fixture created by this diagnostic is ever hidden.
import AppKit
import ApplicationServices

@MainActor
final class Probe: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let fixture = CommandLine.arguments.contains("--fixture")
    let fullScreen = CommandLine.arguments.contains("--fullscreen")
    var window: NSWindow?
    var timer: Timer?
    var child: NSRunningApplication?
    var observers: [NSObjectProtocol] = []
    let hider = AppHider()
    var started = Date()
    var observedHidden = 0
    var settledHidden = 0
    var enteredFullScreen = false
    var exitedFullScreen = false
    var completed = false
    var receipt: URL {
        let binary = fixture ? CommandLine.arguments[0] : CommandLine.arguments[1]
        return URL(fileURLWithPath: binary).deletingLastPathComponent().appendingPathComponent("probe-receipt.json")
    }
    func writeReceipt() {
        let object = ["enteredFullScreen": enteredFullScreen, "exitedFullScreen": exitedFullScreen, "completed": completed]
        if let data = try? JSONSerialization.data(withJSONObject: object) { try? data.write(to: receipt, options: .atomic) }
    }
    func applicationDidFinishLaunching(_ notification: Notification) {
        if fixture {
            NSApp.setActivationPolicy(.regular)
            let menu = NSMenu(); let top = NSMenuItem(); let sub = NSMenu()
            sub.addItem(withTitle: "Hide Fixture", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
            top.submenu = sub; menu.addItem(top); NSApp.mainMenu = menu
            let w = NSWindow(contentRect: NSRect(x: 40, y: 40, width: 320, height: 140),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "NightWatch: тест скрытия"
            w.contentView = NSTextField(labelWithString: "Тестовое окно, закроется само.")
            w.collectionBehavior = [.fullScreenPrimary]
            w.delegate = self
            w.makeKeyAndOrderFront(nil)
            window = w
            writeReceipt()
            if fullScreen {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { w.toggleFullScreen(nil) }
            } else {
                timer = Timer.scheduledTimer(withTimeInterval: 0.025, repeats: true) { [weak self] _ in
                    MainActor.assumeIsolated {
                        guard let self else { return }
                        if Date().timeIntervalSince(self.started) > 3 { self.timer?.invalidate(); return }
                        NSApp.unhide(nil); self.window?.makeKeyAndOrderFront(nil); NSApp.activate(ignoringOtherApps: true)
                    }
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (fullScreen ? 8 : 5)) { [self] in
                completed = true; writeReceipt(); NSApp.terminate(nil)
            }
        } else {
            NSApp.setActivationPolicy(.accessory)
            guard AXIsProcessTrusted() else {
                print("SKIP: Accessibility permission for this test executable is required. No permission is requested automatically.")
                exit(77)
            }
            try? FileManager.default.removeItem(at: receipt)
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.arguments = ["--fixture"] + (fullScreen ? ["--fullscreen"] : [])
            let appURL = URL(fileURLWithPath: CommandLine.arguments[1]).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            NSWorkspace.shared.openApplication(at: appURL, configuration: configuration) { [weak self] application, error in
                DispatchQueue.main.async {
                    guard let application else { print("FAIL launching fixture: \(String(describing: error))"); exit(1) }
                    self?.child = application
                }
            }
            for name in [NSWorkspace.didActivateApplicationNotification, NSWorkspace.didHideApplicationNotification,
                         NSWorkspace.didUnhideApplicationNotification, NSWorkspace.activeSpaceDidChangeNotification] {
                observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.check() }
                })
            }
            timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.check() }
            }
        }
    }
    func windowDidEnterFullScreen(_ notification: Notification) { enteredFullScreen = true; writeReceipt() }
    func windowDidExitFullScreen(_ notification: Notification) { exitedFullScreen = true; writeReceipt() }
    private var checking = false
    func check() {
        guard !checking else { return }
        checking = true
        defer { checking = false }
        if Date().timeIntervalSince(started) > 15 { print("FAIL probe timeout"); exit(1) }
        guard let child else { return }
        let report = (try? Data(contentsOf: receipt)).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Bool] } ?? [:]
        if child.isTerminated {
            guard report["completed"] == true, observedHidden > 0, settledHidden > 0,
                  !fullScreen || (report["enteredFullScreen"] == true && report["exitedFullScreen"] == true) else {
                print("FAIL: hidden=\(observedHidden), settled=\(settledHidden), receipt=\(report)"); exit(1)
            }
            print("PASS \(fullScreen ? "fullscreen exit and verified hiding" : "repeated activation and verified hiding"); fixture completed normally.")
            NSApp.terminate(nil)
            return
        }
        if fullScreen && report["enteredFullScreen"] != true { return }
        guard let visible = hider.visibleOwners() else { print("FAIL: window inventory unavailable"); exit(1) }
        if child.isHidden && !visible.contains(child.processIdentifier) { observedHidden += 1 }
        switch hider.hide(child, visibleOwners: visible) {
        case .hidden: settledHidden += 1
        case .pending: break
        case .failed: print("FAIL: no observed hiding within timeout"); exit(1)
        }
    }
}
MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = Probe()
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
