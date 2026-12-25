import AppKit
import SwiftUI
import WebKit
import NightWatchCore

@MainActor
final class MorningWindow: NSObject, WKNavigationDelegate, WKUIDelegate {
    private var window: NSWindow?
    private var webView: WKWebView?
    private var settings: PrivateSettings?
    private var notice: NSTextField?
    private var countdown: NSTextField?
    private var needsReload = false

    func open(settings: PrivateSettings, remaining: TimeInterval) {
        guard settings.isValid else { return }
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1040, height: 760),
                             styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
            w.title = "Утренние задачи — NightWatch"
            w.minSize = NSSize(width: 640, height: 480)
            w.isReleasedWhenClosed = false
            let container = NSView()
            let header = NSTextField(labelWithString: "")
            header.font = .monospacedDigitSystemFont(ofSize: 15, weight: .medium)
            let note = NSTextField(wrappingLabelWithString: "Доступна страница задач. Другие сайты открываются после утреннего этапа.")
            note.font = .systemFont(ofSize: 12)
            note.textColor = .secondaryLabelColor
            let configuration = WKWebViewConfiguration()
            configuration.websiteDataStore = .default()
            let web = WKWebView(frame: .zero, configuration: configuration)
            web.navigationDelegate = self
            web.uiDelegate = self
            for view in [header, note, web] { view.translatesAutoresizingMaskIntoConstraints = false; container.addSubview(view) }
            NSLayoutConstraint.activate([
                header.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: 16),
                header.topAnchor.constraint(equalTo: container.topAnchor, constant: 12),
                note.leadingAnchor.constraint(equalTo: header.leadingAnchor),
                note.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -16),
                note.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 6),
                web.topAnchor.constraint(equalTo: note.bottomAnchor, constant: 12),
                web.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                web.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                web.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
            w.contentView = container
            w.center()
            window = w; webView = web; notice = note; countdown = header
        }
        if self.settings != settings || webView?.url == nil || needsReload {
            self.settings = settings
            needsReload = false
            webView?.load(URLRequest(url: settings.morningURL))
        }
        update(remaining: remaining)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
    func update(remaining: TimeInterval) {
        countdown?.stringValue = remaining > 0 ? "Все приложения откроются через \(clockText(remaining))" : "Утренний этап завершён · все приложения доступны"
    }
    func hide() { window?.orderOut(nil) }
    private func rejectNavigation() {
        notice?.stringValue = "Во время утреннего этапа доступна только страница задач. Пропуск — в окне NightWatch через значок луны."
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        guard let url = navigationAction.request.url else { decisionHandler(.cancel); return }
        if navigationAction.targetFrame?.isMainFrame == false && url.absoluteString == "about:blank" { decisionHandler(.allow); return }
        guard settings?.permitsNavigation(to: url) == true else {
            rejectNavigation(); decisionHandler(.cancel); return
        }
        if navigationAction.targetFrame == nil {
            webView.load(URLRequest(url: url)); decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, decidePolicyFor navigationResponse: WKNavigationResponse,
                 decisionHandler: @escaping (WKNavigationResponsePolicy) -> Void) {
        if navigationResponse.isForMainFrame,
           (!navigationResponse.canShowMIMEType || settings?.permitsNavigation(to: navigationResponse.response.url ?? URL(fileURLWithPath: "/")) != true) {
            rejectNavigation(); decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
                 for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        // NSError descriptions may contain the private URL. Never log or display them.
        notice?.stringValue = "Страница не загрузилась. Проверьте соединение и снова нажмите «Открыть задачи» в NightWatch. Утренний этап можно пропустить."
        needsReload = true
    }
}
