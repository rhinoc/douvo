import AppKit
import WebKit

@MainActor
final class BageshuoWebViewManager: NSObject {
    private let appState: AppState
    private var webView: WKWebView?
    private var window: NSWindow?
    private var loginMonitorTask: Task<Void, Never>?
    private var silentWebView: WKWebView?
    private var silentWindow: NSWindow?
    private var silentNavigationDelegate: BageshuoSilentNavigationDelegate?
    private var silentCookieObserver: BageshuoSilentCookieObserver?
    private var silentRefreshTask: Task<Bool, Never>?

    init(appState: AppState) {
        self.appState = appState
        super.init()
    }

    func showLoginWindow() {
        AppLog.info("Showing Bage Shuo login window")
        cancelSilentRefresh()
        ensureWebView()
        guard let window else { return }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        startLoginMonitor()
    }

    func extractAndSaveASRParams() async -> Bool {
        guard webView != nil, window?.isVisible == true else {
            AppLog.info("Extract Bage Shuo params deferred until login window is visible")
            return false
        }

        guard let params = await currentASRParams() else {
            AppLog.error("Extract Bage Shuo params failed: official login page has no usable Youdao session")
            return false
        }

        BageshuoASRParamsStore.save(params)
        appState.loginStatus = .loggedIn
        teardownWebView()
        AppLog.info("Bage Shuo params extracted and saved")
        return true
    }

    func refreshSessionSilently(
        rejectedCookieSignature: String? = nil,
        timeout: TimeInterval = 12,
        validateSession: (@Sendable (BageshuoASRParams) async -> Bool)? = nil
    ) async -> Bool {
        if window?.isVisible == true {
            AppLog.info("Bage Shuo silent refresh skipped reason=login_window_visible")
            return false
        }
        if let existingTask = silentRefreshTask {
            return await existingTask.value
        }

        let task = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            defer {
                self.teardownSilentWebView()
                self.silentRefreshTask = nil
            }
            return await self.performSilentRefresh(
                rejectedCookieSignature: rejectedCookieSignature,
                timeout: timeout,
                validateSession: validateSession
            )
        }
        silentRefreshTask = task
        return await task.value
    }

    func cancelSilentRefresh() {
        silentRefreshTask?.cancel()
        silentRefreshTask = nil
        teardownSilentWebView()
    }

    func logOut() {
        AppLog.info("Logging out of Bage Shuo")
        cancelSilentRefresh()
        loginMonitorTask?.cancel()
        loginMonitorTask = nil
        BageshuoASRParamsStore.clear()
        BageshuoVocabularyStore.clear()
        appState.loginStatus = .notLoggedIn
        window?.orderOut(nil)
        webView?.loadHTMLString("", baseURL: nil)

        let dataStore = WKWebsiteDataStore.default()
        dataStore.httpCookieStore.getAllCookies { cookies in
            for cookie in cookies where Self.isYoudaoDomain(cookie.domain) {
                dataStore.httpCookieStore.delete(cookie)
            }
        }
        dataStore.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let youdaoRecords = records.filter {
                $0.displayName.localizedCaseInsensitiveContains("youdao")
            }
            guard !youdaoRecords.isEmpty else { return }
            dataStore.removeData(
                ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
                for: youdaoRecords
            ) {
                AppLog.info("Bage Shuo website data cleared records=\(youdaoRecords.count)")
            }
        }
        teardownWebView()
    }

    private func ensureWebView() {
        if webView != nil { return }
        AppLog.info("Creating Bage Shuo WKWebView")

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        let webView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1100, height: 760),
            configuration: configuration
        )
        webView.navigationDelegate = self
        webView.customUserAgent = DoubaoClient.userAgent
        self.webView = webView

        let window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.text(en: "Login to Bage Shuo", zh: "登录叭哥说")
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window

        let url = URL(string: "https://shared.youdao.com/dict/application/bageshuo-login-h5/index.html")!
        AppLog.info("Loading Bage Shuo login URL \(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    private func performSilentRefresh(
        rejectedCookieSignature: String?,
        timeout: TimeInterval,
        validateSession: (@Sendable (BageshuoASRParams) async -> Bool)?
    ) async -> Bool {
        AppLog.info("Bage Shuo silent WebView refresh started rejectedSignatureSet=\(rejectedCookieSignature != nil)")
        let existingSnapshot = BageshuoASRParamsStore.loadStoredSnapshot(allowExpired: true)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()

        let silentWebView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1100, height: 760),
            configuration: configuration
        )
        silentWebView.customUserAgent = DoubaoClient.userAgent

        let navDelegate = BageshuoSilentNavigationDelegate()
        let cookieObserver = BageshuoSilentCookieObserver()
        silentWebView.navigationDelegate = navDelegate
        configuration.websiteDataStore.httpCookieStore.add(cookieObserver)

        let offscreenWindow = NSWindow(
            contentRect: NSRect(x: -16_000, y: -16_000, width: 1100, height: 760),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        offscreenWindow.alphaValue = 0
        offscreenWindow.ignoresMouseEvents = true
        offscreenWindow.isExcludedFromWindowsMenu = true
        offscreenWindow.isReleasedWhenClosed = false
        offscreenWindow.contentView = silentWebView
        offscreenWindow.orderBack(nil)

        self.silentWebView = silentWebView
        self.silentWindow = offscreenWindow
        self.silentNavigationDelegate = navDelegate
        self.silentCookieObserver = cookieObserver

        let url = URL(string: "https://shared.youdao.com/dict/application/bageshuo-login-h5/index.html")!
        silentWebView.load(URLRequest(url: url))

        let deadline = Date().addingTimeInterval(max(timeout, 2))
        var didValidateSameSignature = false

        while Date() < deadline {
            if Task.isCancelled || window?.isVisible == true {
                return false
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
            if Task.isCancelled || window?.isVisible == true {
                return false
            }

            if navDelegate.didFailNavigation {
                AppLog.info("Bage Shuo silent WebView refresh navigation failed")
                return false
            }

            guard navDelegate.didReceiveLoginCallback || navDelegate.finishedAt != nil else {
                continue
            }

            if let finishedAt = navDelegate.finishedAt,
               !navDelegate.didReceiveLoginCallback,
               Date().timeIntervalSince(finishedAt) < 1.0 && !cookieObserver.didChange {
                continue
            }

            if let params = await extractASRParams(from: silentWebView, deviceID: existingSnapshot?.deviceID) {
                if let rejectedCookieSignature {
                    if params.authCookieSignature() != rejectedCookieSignature {
                        BageshuoASRParamsStore.updateRehydratedWebViewParams(params)
                        appState.loginStatus = .loggedIn
                        AppLog.info("Bage Shuo silent WebView refresh succeeded reason=new_auth_cookies")
                        return true
                    }
                    if !didValidateSameSignature, let validateSession {
                        didValidateSameSignature = true
                        if await validateSession(params) {
                            BageshuoASRParamsStore.updateRehydratedWebViewParams(params)
                            appState.loginStatus = .loggedIn
                            AppLog.info("Bage Shuo silent WebView refresh succeeded reason=validated_session")
                            return true
                        }
                    }
                } else {
                    BageshuoASRParamsStore.updateRehydratedWebViewParams(params)
                    appState.loginStatus = .loggedIn
                    AppLog.info("Bage Shuo silent WebView refresh succeeded reason=proactive_refresh")
                    return true
                }
            }

            if let finishedAt = navDelegate.finishedAt, Date().timeIntervalSince(finishedAt) >= 3.5 {
                AppLog.info("Bage Shuo silent WebView refresh ended without usable fresh session")
                return false
            }
        }

        AppLog.info("Bage Shuo silent WebView refresh timed out")
        return false
    }

    private func startLoginMonitor() {
        loginMonitorTask?.cancel()
        loginMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                guard let self, self.window?.isVisible == true else { return }
                if await self.extractAndSaveASRParams() {
                    return
                }
            }
        }
    }

    private func currentASRParams() async -> BageshuoASRParams? {
        guard let webView, window?.isVisible == true else {
            return nil
        }
        return await extractASRParams(from: webView, deviceID: nil)
    }

    private func extractASRParams(
        from webView: WKWebView,
        deviceID: String?
    ) async -> BageshuoASRParams? {
        let cookies = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        let youdaoCookies = cookies.filter { Self.isYoudaoDomain($0.domain) }
        let params = BageshuoASRParams(httpCookies: youdaoCookies, deviceID: deviceID)
        guard !youdaoCookies.isEmpty, params.hasRequiredAuthCookies else {
            return nil
        }
        return params
    }

    private func teardownWebView() {
        loginMonitorTask?.cancel()
        loginMonitorTask = nil
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        webView = nil
        AppLog.info("Bage Shuo WebView torn down")
    }

    private func teardownSilentWebView() {
        if let observer = silentCookieObserver {
            silentWebView?.configuration.websiteDataStore.httpCookieStore.remove(observer)
        }
        silentWebView?.stopLoading()
        silentWebView?.navigationDelegate = nil
        silentWindow?.orderOut(nil)
        silentWindow?.contentView = nil
        silentWindow = nil
        silentWebView = nil
        silentNavigationDelegate = nil
        silentCookieObserver = nil
    }

    private static func isYoudaoDomain(_ domain: String) -> Bool {
        let normalized = domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
        return normalized == "youdao.com" || normalized.hasSuffix(".youdao.com")
    }
}

@MainActor
private final class BageshuoSilentNavigationDelegate: NSObject, WKNavigationDelegate {
    var finishedAt: Date?
    var didReceiveLoginCallback = false
    var didFailNavigation = false

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.request.url?.scheme == "bageshuo-login" {
            didReceiveLoginCallback = true
            decisionHandler(.cancel)
            return
        }
        decisionHandler(.allow)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            if self.finishedAt == nil {
                self.finishedAt = Date()
            }
        }
    }

    nonisolated func webView(
        _ webView: WKWebView,
        didFailProvisionalNavigation navigation: WKNavigation!,
        withError error: Error
    ) {
        let nsError = error as NSError
        guard nsError.code != NSURLErrorCancelled else { return }
        Task { @MainActor in
            self.didFailNavigation = true
        }
    }

    nonisolated func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        Task { @MainActor in
            self.didFailNavigation = true
        }
    }
}

@MainActor
private final class BageshuoSilentCookieObserver: NSObject, WKHTTPCookieStoreObserver {
    var didChange = false

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in
            self.didChange = true
        }
    }
}

extension BageshuoWebViewManager: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        teardownWebView()
    }
}

extension BageshuoWebViewManager: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.request.url?.scheme == "bageshuo-login" {
            decisionHandler(.cancel)
            Task { @MainActor in
                _ = await self.extractAndSaveASRParams()
            }
            return
        }
        decisionHandler(.allow)
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            AppLog.info("Bage Shuo WebView navigation finished")
        }
    }
}
