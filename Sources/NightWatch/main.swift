import AppKit
import SwiftUI
import Carbon
import ApplicationServices
import Combine
import NightWatchCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    var controller: Controller!
    var window: NSWindow!
    var status: NSStatusItem!
    private var timerSubscription: AnyCancellable?
    let demo = CommandLine.arguments.contains("--demo")
    let selfCheck = CommandLine.arguments.contains("--self-check")

    func applicationDidFinishLaunching(_ notification: Notification) {
        if !demo && !selfCheck, NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "local.nightwatch.app")
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSApp.terminate(nil)
            return
        }
        controller = Controller(demo: demo || selfCheck)
        controller.onShowDashboard = { [weak self] in self?.showWindow() }
        let menu = NSMenu()
        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "Закрыть окно", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        appMenu.addItem(withTitle: "Завершить NightWatch", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        menu.addItem(appItem)
        NSApp.mainMenu = menu
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 790),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        window.title = "NightWatch"
        window.minSize = NSSize(width: 620, height: 680)
        window.contentView = NSHostingView(rootView: Dashboard(controller: controller))
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        status.button?.image = NSImage(systemSymbolName: "moon.zzz", accessibilityDescription: "NightWatch")
        status.button?.imagePosition = .imageLeading
        status.button?.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        status.button?.target = self
        status.button?.action = #selector(showWindow)
        timerSubscription = controller.$trayTimer.removeDuplicates().sink { [weak self] timer in
            self?.updateStatusItem(timer)
        }
        if !selfCheck { controller.start() }
        if (!controller.enabled || demo) && !selfCheck { showWindow() }
        if selfCheck {
            DispatchQueue.main.async { [self] in
                // Exercise the actual termination delegate without changing real saved state.
                controller.start() // Isolated demo controller; starts no enforcement.
                precondition(status.button?.title == " 17:42")
                precondition(status.button?.toolTip?.contains("ChatGPT") == true)
                controller.suspend()
                precondition(status.button?.title == "")
                precondition(applicationShouldTerminate(NSApp) == .terminateCancel)
                precondition(!windowShouldClose(window))
                precondition(!window.isVisible)
                controller.shuttingDown = true
                precondition(applicationShouldTerminate(NSApp) == .terminateNow)
                print("PASS menu-bar timer updates and clears; ordinary Quit refused; window closure keeps app alive; system shutdown allowed.")
                NSApp.terminate(nil)
            }
        }
        if let idx = CommandLine.arguments.firstIndex(of: "--snapshot"), CommandLine.arguments.count > idx + 1 {
            let path = CommandLine.arguments[idx + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let view = self?.window.contentView,
                      let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
                view.cacheDisplay(in: view.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
                // Preview runs never install, enforce, or modify saved allowances.
                if self?.demo == true { NSApp.terminate(nil) }
            }
        }
    }
    private func updateStatusItem(_ timer: TrayTimer?) {
        status.button?.title = timer?.title ?? ""
        status.button?.toolTip = timer?.tooltip ?? "NightWatch"
        status.button?.setAccessibilityLabel(timer?.tooltip ?? "NightWatch")
    }
    @objc func showWindow() {
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showWindow(); return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller else { return .terminateNow }
        if demo { return .terminateNow }
        _ = controller.persist()
        let event = NSAppleEventManager.shared().currentAppleEvent
        let reason = event?.paramDescriptor(forKeyword: AEKeyword(kAEQuitReason))?.enumCodeValue ?? 0
        let systemReasons: [OSType] = [OSType(kAEShutDown), OSType(kAERestart), OSType(kAEReallyLogOut), OSType(kAELogOut), OSType(kAEQuitAll)]
        let removed = !FileManager.default.fileExists(atPath: Bundle.main.bundleURL.path)
        if controller.shuttingDown || removed || systemReasons.contains(reason) { return .terminateNow }
        window.orderOut(nil)
        return .terminateCancel
    }
    func windowShouldClose(_ sender: NSWindow) -> Bool { sender.orderOut(nil); return false }
}

if CommandLine.arguments.contains("--accessibility-status") {
    print(AXIsProcessTrusted() ? "Accessibility: granted" : "Accessibility: required")
    exit(0)
}
if CommandLine.arguments.contains("--chrome-accessibility-check") {
    MainActor.assumeIsolated {
        _ = NSApplication.shared
        guard AXIsProcessTrusted() else { print("Accessibility: required"); exit(77) }
        let result = MorningWindow().diagnosticCounts()
        print("Chrome running: \(result.running); windows: \(result.windows); readable document URLs: \(result.readableDocuments)")
    }
    exit(0)
}

MainActor.assumeIsolated {
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.setActivationPolicy(.accessory)
    app.delegate = delegate
    withExtendedLifetime(delegate) { app.run() }
}
