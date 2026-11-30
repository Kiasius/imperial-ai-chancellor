import AppKit
import WebKit

/// Hosts persistent WKWebView instances for web-only AI providers (e.g., DeepSeek)
/// so switching tabs preserves scroll position, login state, and streaming responses.
@MainActor
final class WebProviderWindowController: NSObject, WKUIDelegate, WKNavigationDelegate {
    private let window: NSWindow
    private var webViews: [String: WKWebView] = [:]
    private var loadedURLs: [String: String] = [:]
    private var currentProviderId: String?
    private let containerView: NSView

    var isVisible: Bool { window.isVisible }
    var windowFrame: NSRect { window.frame }
    var windowNumber: Int { window.windowNumber }

    var onWindowMovedOrResized: ((NSRect) -> Void)?

    override init() {
        let initialRect = NSRect(x: 200, y: 120, width: 1120, height: 760)
        window = NSWindow(
            contentRect: initialRect,
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 360)
        window.backgroundColor = NSColor.windowBackgroundColor

        containerView = NSView(frame: NSRect(origin: .zero, size: initialRect.size))
        containerView.autoresizingMask = [.width, .height]
        window.contentView = containerView

        super.init()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowGeometryChange),
            name: NSWindow.didMoveNotification,
            object: window
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowGeometryChange),
            name: NSWindow.didResizeNotification,
            object: window
        )
    }

    func show(provider: AIProvider, frame: NSRect) {
        let webView = webViewFor(provider: provider)

        if currentProviderId != provider.id || webView.superview == nil || webView.isHidden {
            containerView.subviews.forEach { $0.isHidden = true }
            if webView.superview == nil {
                webView.frame = containerView.bounds
                webView.autoresizingMask = [.width, .height]
                containerView.addSubview(webView)
            }
            webView.isHidden = false
            currentProviderId = provider.id
        }

        window.title = provider.name
        window.setFrame(frame, display: true)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func setFrame(_ frame: NSRect) {
        guard window.isVisible else { return }
        window.setFrame(frame, display: true)
    }

    func reloadCurrent() {
        guard let id = currentProviderId, let webView = webViews[id] else { return }
        webView.reload()
    }

    func hide() {
        window.orderOut(nil)
    }

    /// Removes and stops a specific cached WebView (e.g., when the tab is deleted or its URL changes).
    func removeWebView(for providerId: String) {
        if let webView = webViews.removeValue(forKey: providerId) {
            webView.stopLoading()
            webView.uiDelegate = nil
            webView.navigationDelegate = nil
            webView.removeFromSuperview()
        }
        loadedURLs.removeValue(forKey: providerId)
        if currentProviderId == providerId {
            currentProviderId = nil
            window.orderOut(nil)
        }
    }

    /// Tears down cached WebViews for providers that were removed, disabled, or had their URL changed.
    func pruneWebViews(keeping activeWebProviders: [AIProvider]) {
        let activeById = Dictionary(uniqueKeysWithValues: activeWebProviders.map { ($0.id, $0) })
        let existingIds = Array(webViews.keys)
        for id in existingIds {
            guard let provider = activeById[id] else {
                removeWebView(for: id)
                continue
            }
            if let expectedURL = provider.url, loadedURLs[id] != expectedURL {
                removeWebView(for: id)
            }
        }
    }

    private func webViewFor(provider: AIProvider) -> WKWebView {
        if let existing = webViews[provider.id] {
            if loadedURLs[provider.id] == provider.url {
                return existing
            }
            removeWebView(for: provider.id)
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default()
        config.preferences.javaScriptCanOpenWindowsAutomatically = false

        let webView = WKWebView(frame: containerView.bounds, configuration: config)
        webView.uiDelegate = self
        webView.navigationDelegate = self
        webView.allowsBackForwardNavigationGestures = true
        webView.customUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

        if let urlStr = provider.url,
           AddProviderValidation.isValidWebURL(urlStr),
           let url = URL(string: urlStr) {
            webView.load(URLRequest(url: url))
            loadedURLs[provider.id] = urlStr
        }

        webViews[provider.id] = webView
        return webView
    }

    @objc private func handleWindowGeometryChange(_ notification: Notification) {
        guard window.isVisible else { return }
        onWindowMovedOrResized?(window.frame)
    }

    // Handle target="_blank" links safely: only allow explicit user link clicks with http/https URLs.
    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if navigationAction.targetFrame == nil,
           navigationAction.navigationType == .linkActivated,
           let url = navigationAction.request.url,
           AddProviderValidation.isValidWebURL(url.absoluteString) {
            NSWorkspace.shared.open(url)
        }
        return nil
    }
}
