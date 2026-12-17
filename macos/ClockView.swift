import WebKit

/// Each surface renders the unmodified offline clock through its existing wallpaper API.
/// Native controls only send data into the page. No JavaScript-to-native commands are exposed.
@MainActor
final class ClockView: WKWebView, WKNavigationDelegate {
    private let page: URL
    private var current: Appearance
    private var paused = false
    private(set) var ready = false
    private var retries = 0
    var onFailure: ((String) -> Void)?

    init(appearance: Appearance, frame: NSRect = .zero) {
        current = appearance
        page = Bundle.main.resourceURL!.appendingPathComponent("Web/index.html").absoluteURL
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        super.init(frame: frame, configuration: configuration)
        navigationDelegate = self
        underPageBackgroundColor = .black
        loadClock()
    }

    required init?(coder: NSCoder) { fatalError("Use init(appearance:)") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var acceptsFirstResponder: Bool { false }

    func loadClock() {
        ready = false
        loadFileURL(page, allowingReadAccessTo: page.deletingLastPathComponent())
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction,
                 decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // Bundle resource URLs may be relative to the .app; WebKit submits absolute file URLs.
        let isClock = action.request.url?.absoluteURL == page
        decisionHandler(action.targetFrame?.isMainFrame == true && isClock ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        set(current, paused: paused, resync: true, initial: true)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!,
                 withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { report(error) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        report(error)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if retries < 2 {
            retries += 1
            loadClock()
        } else {
            ready = false
            onFailure?("时钟绘制进程已停止。请从菜单栏重新加载时钟。")
        }
    }

    private func report(_ error: Error) {
        ready = false
        onFailure?("无法显示时钟。请从菜单栏重新加载时钟。\n" + error.localizedDescription)
    }

    func set(_ next: Appearance, paused: Bool, resync: Bool = false, initial: Bool = false) {
        let changePause = self.paused != paused
        let changed = next != current
        self.paused = paused
        current = next
        guard ready, changed || changePause || resync else { return }
        // Avoid replaying resume() on every material/FPS change. That would interrupt a live score.
        callAsyncJavaScript("""
            const host = window.wallpaperPropertyListener;
            if (!window.CC24 || !host) throw new Error("ClockClock 24 did not load");
            // A new or reloaded, already paused surface still needs its first painted frame.
            if (window.cc24FreezeFrame && (!paused || initial)) {
                cancelAnimationFrame(window.cc24FreezeFrame);
                window.cc24FreezeFrame = null;
            }
            if (resync) host.setPaused(true);
            host.applyUserProperties(properties);
            if (initial && paused) {
                host.setPaused(false);
                window.cc24FreezeFrame = requestAnimationFrame(() => {
                    window.cc24FreezeFrame = null;
                    host.setPaused(true);
                });
            } else if (changePause || resync) {
                host.setPaused(paused);
            }
            """, arguments: ["properties": next.webProperties, "paused": paused,
                             "resync": resync, "changePause": changePause, "initial": initial],
            in: nil, in: .page) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success: self.retries = 0
                case .failure(let error): if self.ready { self.report(error) }
                }
            }
    }

    func demo() {
        guard ready, !paused else { return }
        evaluateJavaScript("window.CC24.showDemo()")
    }
}
