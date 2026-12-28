import AppKit
import WebKit

@MainActor
final class WebViewManager: NSObject {
    private let appState: AppState
    private var webView: WKWebView?
    private var window: NSWindow?
    private var silentWebView: WKWebView?
    private var silentWindow: NSWindow?
    private var silentNavigationDelegate: SilentWebNavigationDelegate?
    private var silentCookieObserver: SilentWebCookieObserver?
    private var silentRefreshTask: Task<Bool, Never>?

    init(appState: AppState) {
        self.appState = appState
        super.init()
    }

    func showLoginWindow() {
        AppLog.info("Showing Doubao login window")
        cancelSilentRefresh()
        ensureWebView()
        guard let window else { return }
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func logOut() {
        AppLog.info("Logging out")
        cancelSilentRefresh()
        ASRParamsStore.clear()
        appState.loginStatus = .notLoggedIn
        window?.orderOut(nil)
        webView?.loadHTMLString("", baseURL: nil)

        let dataStore = WKWebsiteDataStore.default()
        dataStore.httpCookieStore.getAllCookies { cookies in
            for cookie in cookies where cookie.domain.contains("doubao.com") {
                dataStore.httpCookieStore.delete(cookie)
            }
        }
        dataStore.fetchDataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) { records in
            let doubaoRecords = records.filter { $0.displayName.localizedCaseInsensitiveContains("doubao") }
            guard !doubaoRecords.isEmpty else { return }
            dataStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: doubaoRecords) {
                AppLog.info("Doubao website data cleared records=\(doubaoRecords.count)")
            }
        }
    }

    func refreshSessionSilently(
        rejectedCookieSignature: String? = nil,
        timeout: TimeInterval = 12,
        validateSession: (@Sendable (DoubaoASRParams) async -> Bool)? = nil
    ) async -> Bool {
        if window?.isVisible == true {
            AppLog.info("Doubao silent refresh skipped reason=login_window_visible")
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

    private func ensureWebView() {
        if webView != nil { return }
        AppLog.info("Creating Doubao WKWebView")

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 760), configuration: configuration)
        webView.navigationDelegate = self
        webView.customUserAgent = DoubaoClient.userAgent
        self.webView = webView

        let window = NSWindow(
            contentRect: webView.frame,
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        window.title = L10n.text(en: "Login to Doubao", zh: "登录豆包")
        window.contentView = webView
        window.isReleasedWhenClosed = false
        window.delegate = self
        self.window = window

        let url = URL(string: "https://www.doubao.com/chat")!
        AppLog.info("Loading Doubao login URL \(url.absoluteString)")
        webView.load(URLRequest(url: url))
    }

    func extractAndSaveASRParams() async -> Bool {
        guard let webView, window?.isVisible == true else {
            AppLog.info("Extract ASR params deferred until login window is visible")
            return false
        }
        AppLog.info("Extracting ASR params from WebView")

        guard let params = await extractASRParams(from: webView, fallbackSnapshot: nil) else {
            return false
        }

        ASRParamsStore.save(params)
        appState.loginStatus = .loggedIn
        teardownWebView()
        AppLog.info("ASR params extracted and saved")
        return true
    }

    private func performSilentRefresh(
        rejectedCookieSignature: String?,
        timeout: TimeInterval,
        validateSession: (@Sendable (DoubaoASRParams) async -> Bool)?
    ) async -> Bool {
        AppLog.info("Doubao silent WebView refresh started rejectedSignatureSet=\(rejectedCookieSignature != nil)")
        let fallbackSnapshot = ASRParamsStore.loadSnapshot(allowExpired: true)
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()

        let silentWebView = WKWebView(
            frame: NSRect(x: 0, y: 0, width: 1100, height: 760),
            configuration: configuration
        )
        silentWebView.customUserAgent = DoubaoClient.userAgent

        let navDelegate = SilentWebNavigationDelegate()
        let cookieObserver = SilentWebCookieObserver()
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

        let url = URL(string: "https://www.doubao.com/chat")!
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
                AppLog.info("Doubao silent WebView refresh navigation failed")
                return false
            }

            if let currentURL = silentWebView.url?.absoluteString.lowercased(),
               currentURL.contains("/login") || currentURL.contains("passport") {
                AppLog.info("Doubao silent WebView refresh redirected to login")
                return false
            }

            guard let finishedAt = navDelegate.finishedAt else {
                continue
            }

            // Wait briefly after initial page load so frontend JS can complete any cookie refresh.
            if Date().timeIntervalSince(finishedAt) < 1.0 && !cookieObserver.didChange {
                continue
            }

            if let params = await extractASRParams(from: silentWebView, fallbackSnapshot: fallbackSnapshot) {
                if let rejectedCookieSignature {
                    if params.authCookieSignature() != rejectedCookieSignature {
                        ASRParamsStore.save(params)
                        appState.loginStatus = .loggedIn
                        AppLog.info("Doubao silent WebView refresh succeeded reason=new_auth_cookies")
                        return true
                    }
                    if !didValidateSameSignature, let validateSession {
                        didValidateSameSignature = true
                        if await validateSession(params) {
                            ASRParamsStore.save(params)
                            appState.loginStatus = .loggedIn
                            AppLog.info("Doubao silent WebView refresh succeeded reason=validated_session")
                            return true
                        }
                    }
                } else {
                    ASRParamsStore.save(params)
                    appState.loginStatus = .loggedIn
                    AppLog.info("Doubao silent WebView refresh succeeded reason=proactive_refresh")
                    return true
                }
            }

            if Date().timeIntervalSince(finishedAt) >= 3.5 {
                AppLog.info("Doubao silent WebView refresh ended without usable fresh session")
                return false
            }
        }

        AppLog.info("Doubao silent WebView refresh timed out")
        return false
    }

    private func extractASRParams(
        from webView: WKWebView,
        fallbackSnapshot: DoubaoASRParams?
    ) async -> DoubaoASRParams? {
        let cookies = await withCheckedContinuation { continuation in
            webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { cookies in
                continuation.resume(returning: cookies)
            }
        }
        let doubaoCookies = cookies.filter { $0.domain.contains("doubao.com") }
        let cookieNames = doubaoCookies.map(\.name).sorted().joined(separator: ",")
        AppLog.info("Doubao cookie candidates count=\(doubaoCookies.count) names=\(cookieNames)")

        var deviceId = ""
        if let raw = try? await webView.evaluateJavaScript("localStorage.getItem('samantha_web_web_id')") as? String,
           let data = raw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            deviceId = json["web_id"] as? String ?? ""
        }
        if deviceId.isEmpty, let fallbackDeviceId = fallbackSnapshot?.deviceId {
            deviceId = fallbackDeviceId
        }

        var webId = ""
        if let raw = try? await webView.evaluateJavaScript("localStorage.getItem('__tea_cache_tokens_497858')") as? String,
           let data = raw.data(using: .utf8),
           let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            webId = json["web_id"] as? String ?? ""
        }
        if webId.isEmpty, let fallbackWebId = fallbackSnapshot?.webId {
            webId = fallbackWebId
        }

        let params = DoubaoASRParams(httpCookies: doubaoCookies, deviceId: deviceId, webId: webId)
        guard !doubaoCookies.isEmpty, !deviceId.isEmpty, !webId.isEmpty, params.hasRequiredAuthCookies else {
            AppLog.error("Extract ASR params failed cookieCount=\(doubaoCookies.count) hasAuthCookies=\(params.hasRequiredAuthCookies) deviceIdSet=\(!deviceId.isEmpty) webIdSet=\(!webId.isEmpty)")
            return nil
        }
        return params
    }

    private func teardownWebView() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        window?.delegate = nil
        window?.orderOut(nil)
        window?.contentView = nil
        window = nil
        webView = nil
        AppLog.info("Doubao WebView torn down to free resources")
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
}

@MainActor
private final class SilentWebNavigationDelegate: NSObject, WKNavigationDelegate {
    var finishedAt: Date?
    var didFailNavigation = false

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
private final class SilentWebCookieObserver: NSObject, WKHTTPCookieStoreObserver {
    var didChange = false

    nonisolated func cookiesDidChange(in cookieStore: WKHTTPCookieStore) {
        Task { @MainActor in
            self.didChange = true
        }
    }
}

extension WebViewManager: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        teardownWebView()
    }
}

extension WebViewManager: WKNavigationDelegate {
    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in
            AppLog.info("Doubao WebView navigation finished")
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            _ = await self.extractAndSaveASRParams()
        }
    }
}
