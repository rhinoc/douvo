import AppKit
import Foundation

enum ASRSessionProbeResult: Equatable, Sendable {
    case valid(refreshedCookies: [HTTPCookie])
    case authExpired(code: Int)
    case inconclusive
}

enum ASRSessionRenewalOutcome: String, Equatable, Sendable {
    case skipped
    case upToDate
    case renewed
    case failed
}

enum DoubaoWebSessionKeepalive {
    static let keepaliveURL = URL(string: "https://www.doubao.com/samantha/user/preference/get")!
    private static let authExpiredBusinessCodes: Set<Int> = [
        401,
        709_599_054,
        710_012_001,
        710_022_013
    ]
    private static let timeout: TimeInterval = 8

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    static func makeRequest(params: DoubaoASRParams) -> URLRequest {
        var request = URLRequest(url: keepaliveURL)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.httpShouldHandleCookies = false
        request.setValue(params.cookieHeader, forHTTPHeaderField: "Cookie")
        request.setValue("https://www.doubao.com", forHTTPHeaderField: "Origin")
        request.setValue("https://www.doubao.com/chat", forHTTPHeaderField: "Referer")
        request.setValue(DoubaoClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Data("{}".utf8)
        return request
    }

    static func authExpiredCode(httpStatus: Int, bodyData: Data) -> Int? {
        if httpStatus == 401 {
            return 401
        }
        guard let object = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] else {
            return nil
        }
        let code = intValue(object["code"]) ?? intValue(object["status_code"]) ?? 0
        let message = (stringValue(object["message"]) ?? stringValue(object["msg"]) ?? "").lowercased()
        if authExpiredBusinessCodes.contains(code) {
            return code
        }
        if code != 0 && DoubaoASRClient.isAuthLikeError(code: code, message: message) {
            return code
        }
        return nil
    }

    static func probe(
        params: DoubaoASRParams,
        urlSession: URLSession? = nil
    ) async -> ASRSessionProbeResult {
        let request = makeRequest(params: params)
        let session = urlSession ?? defaultSession

        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .inconclusive
            }
            if let expiredCode = authExpiredCode(httpStatus: httpResponse.statusCode, bodyData: data) {
                AppLog.info("Doubao Web keepalive detected auth expiry code=\(expiredCode)")
                return .authExpired(code: expiredCode)
            }
            guard (200..<300).contains(httpResponse.statusCode) else {
                AppLog.info("Doubao Web keepalive inconclusive httpStatus=\(httpResponse.statusCode)")
                return .inconclusive
            }
            let refreshedCookies = BageshuoInstalledAppCredentialImporter.cookies(
                from: httpResponse,
                url: keepaliveURL
            )
            return .valid(refreshedCookies: refreshedCookies)
        } catch is CancellationError {
            return .inconclusive
        } catch {
            AppLog.info("Doubao Web keepalive failed error=\(error.localizedDescription)")
            return .inconclusive
        }
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let intValue = value as? Int { return intValue }
        if let number = value as? NSNumber { return number.intValue }
        if let string = value as? String { return Int(string) }
        return nil
    }

    private static func stringValue(_ value: Any?) -> String? {
        value as? String
    }
}

enum BageshuoSessionKeepalive {
    static let accountInfoURL = URL(string: "https://dict.youdao.com/login/acc/query/accountinfo")!
    private static let timeout: TimeInterval = 8

    private static let defaultSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    static func probe(
        params: BageshuoASRParams,
        urlSession: URLSession? = nil
    ) async -> ASRSessionProbeResult {
        var request = URLRequest(url: accountInfoURL)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.httpShouldHandleCookies = false
        request.setValue(params.cookieHeader, forHTTPHeaderField: "Cookie")
        if let typelessUser = params.typelessUser {
            request.setValue(typelessUser, forHTTPHeaderField: "X-Typeless-User")
        }
        request.setValue(DoubaoClient.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")

        let session = urlSession ?? defaultSession
        do {
            let (data, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse else {
                return .inconclusive
            }
            if httpResponse.statusCode == 401 {
                return .authExpired(code: 401)
            }
            guard (200..<300).contains(httpResponse.statusCode) else {
                return .inconclusive
            }
            if let loginValue = BageshuoInstalledAppCredentialImporter.sessionRehydrateLoginValue(from: data) {
                if !loginValue {
                    return .authExpired(code: 401)
                }
            }
            let refreshedCookies = BageshuoInstalledAppCredentialImporter.cookies(
                from: httpResponse,
                url: accountInfoURL
            )
            return .valid(refreshedCookies: refreshedCookies)
        } catch is CancellationError {
            return .inconclusive
        } catch {
            return .inconclusive
        }
    }
}

enum ChatterflySessionRefresher {
    static func refreshToken(
        rejectedToken: String? = nil,
        forceRefresh: Bool = false,
        encryptWallClient: ChatterflyEncryptWallClient = ChatterflyEncryptWallClient()
    ) async -> String? {
        if let stored = ChatterflyAuthTokenStore.load() {
            let isRejected = rejectedToken != nil && stored.accessToken == rejectedToken
            if !forceRefresh && !isRejected && stored.isUsable && !stored.needsProactiveRenewal() {
                return stored.accessToken
            }

            if let refreshToken = stored.refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines),
               !refreshToken.isEmpty {
                do {
                    let refreshed = try await encryptWallClient.refreshAccessToken(
                        refreshToken: refreshToken,
                        existingUserID: stored.userID
                    )
                    let merged = stored.mergedWithRefreshed(refreshed)
                    if merged.isUsable && (rejectedToken == nil || merged.accessToken != rejectedToken) {
                        ChatterflyAuthTokenStore.save(merged)
                        AppLog.info("Chatterfly token refreshed via refresh_token \(merged.debugInfo)")
                        return merged.accessToken
                    }
                } catch {
                    AppLog.info("Chatterfly refresh_token exchange failed error=\(error.localizedDescription)")
                }
            }

            if let nativeToken = ChatterflyAuthTokenStore.reloadNativeAccessToken(),
               !nativeToken.isEmpty,
               (rejectedToken == nil || nativeToken != rejectedToken) {
                ChatterflyAuthTokenStore.clearStoredTokenOnly()
                AppLog.info("Chatterfly session recovered from installed input method credentials")
                return nativeToken
            }

            return nil
        }

        if let nativeToken = ChatterflyAuthTokenStore.reloadNativeAccessToken(),
           !nativeToken.isEmpty,
           (rejectedToken == nil || nativeToken != rejectedToken) {
            return nativeToken
        }

        return nil
    }
}

@MainActor
final class ASRSessionRenewalManager {
    private static let launchDelaySeconds: UInt64 = 3
    private static let periodicIntervalSeconds: UInt64 = 6 * 3600
    private static let proactiveCooldownSeconds: TimeInterval = 30 * 60

    private let webViewManager: WebViewManager
    private let bageshuoWebViewManager: BageshuoWebViewManager
    private var periodicTask: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private var inFlightTasks: [ASRProvider: Task<ASRSessionRenewalOutcome, Never>] = [:]
    private var lastProactiveAttemptAt: [ASRProvider: Date] = [:]

    var onLoginStateChanged: (() -> Void)?

    init(
        webViewManager: WebViewManager,
        bageshuoWebViewManager: BageshuoWebViewManager
    ) {
        self.webViewManager = webViewManager
        self.bageshuoWebViewManager = bageshuoWebViewManager
    }

    func start() {
        guard periodicTask == nil else { return }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.renewSelectedProvidersProactively(reason: "wake")
            }
        }

        periodicTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.launchDelaySeconds * 1_000_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.renewSelectedProvidersProactively(reason: "launch")

            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: Self.periodicIntervalSeconds * 1_000_000_000)
                guard !Task.isCancelled else { return }
                await self.renewSelectedProvidersProactively(reason: "periodic")
            }
        }
    }

    func stop() {
        periodicTask?.cancel()
        periodicTask = nil
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
            self.wakeObserver = nil
        }
        for task in inFlightTasks.values {
            task.cancel()
        }
        inFlightTasks.removeAll()
    }

    func renewSelectedProvidersProactively(reason: String, force: Bool = false) async {
        let providers = ASRProviderStore.selected.sortedProviders.filter(\.requiresLogin)
        guard !providers.isEmpty else { return }
        AppLog.info(
            "ASR proactive session renewal started reason=\(reason) force=\(force) providers=\(providers.map(\.rawValue).joined(separator: ","))"
        )
        for provider in providers {
            guard !Task.isCancelled else { return }
            let outcome = await renewProactively(provider: provider, reason: reason, force: force)
            AppLog.info(
                "ASR proactive session renewal finished provider=\(provider.rawValue) reason=\(reason) outcome=\(outcome.rawValue)"
            )
            if outcome == .renewed {
                onLoginStateChanged?()
            }
        }
    }

    func renewProactively(
        provider: ASRProvider,
        reason: String,
        force: Bool = false
    ) async -> ASRSessionRenewalOutcome {
        guard provider.requiresLogin else { return .skipped }
        if let existing = inFlightTasks[provider] {
            return await existing.value
        }

        if !force && !shouldAttemptProactiveRenewal(for: provider) {
            return .skipped
        }

        lastProactiveAttemptAt[provider] = Date()
        let task = Task<ASRSessionRenewalOutcome, Never> { @MainActor [weak self] in
            guard let self else { return .skipped }
            defer { self.inFlightTasks[provider] = nil }
            switch provider {
            case .web:
                return await self.renewDoubaoWebProactively(force: force)
            case .bageshuo:
                return await self.renewBageshuoProactively(force: force)
            case .chatterfly:
                return await self.renewChatterflyProactively(force: force)
            case .android:
                return .skipped
            }
        }
        inFlightTasks[provider] = task
        return await task.value
    }

    func recoverFromAuthFailure(
        provider: ASRProvider,
        rejectedCredentialSignature: String? = nil,
        rejectedAccessToken: String? = nil
    ) async -> Bool {
        guard provider.requiresLogin else { return false }
        AppLog.info("ASR reactive session recovery started provider=\(provider.rawValue)")

        let recovered: Bool
        switch provider {
        case .web:
            let signature = rejectedCredentialSignature
                ?? ASRParamsStore.loadSnapshot(allowExpired: true)?.authCookieSignature()
            recovered = await webViewManager.refreshSessionSilently(
                rejectedCookieSignature: signature,
                validateSession: { params in
                    if case .valid = await DoubaoWebSessionKeepalive.probe(params: params) {
                        return true
                    }
                    return false
                }
            )
        case .bageshuo:
            recovered = await recoverBageshuoFromAuthFailure(
                rejectedCookieSignature: rejectedCredentialSignature
            )
        case .chatterfly:
            let rejected = rejectedAccessToken ?? ChatterflyAuthTokenStore.accessToken
            let refreshed = await ChatterflySessionRefresher.refreshToken(
                rejectedToken: rejected,
                forceRefresh: true
            )
            recovered = refreshed != nil
        case .android:
            recovered = false
        }

        AppLog.info("ASR reactive session recovery finished provider=\(provider.rawValue) recovered=\(recovered)")
        if recovered {
            lastProactiveAttemptAt[provider] = Date()
            onLoginStateChanged?()
        }
        return recovered
    }

    private func shouldAttemptProactiveRenewal(for provider: ASRProvider) -> Bool {
        if hasExpiredOrExpiringCredentials(for: provider) {
            return true
        }
        guard let lastAttempt = lastProactiveAttemptAt[provider] else {
            return true
        }
        return Date().timeIntervalSince(lastAttempt) >= Self.proactiveCooldownSeconds
    }

    private func hasExpiredOrExpiringCredentials(for provider: ASRProvider) -> Bool {
        switch provider {
        case .web:
            guard let snapshot = ASRParamsStore.loadSnapshot(allowExpired: true) else { return false }
            return snapshot.needsProactiveRenewal()
        case .bageshuo:
            guard let snapshot = BageshuoASRParamsStore.loadStoredSnapshot(allowExpired: true) else {
                return false
            }
            return snapshot.needsProactiveRenewal()
        case .chatterfly:
            guard let token = ChatterflyAuthTokenStore.load() else { return false }
            return token.needsProactiveRenewal()
        case .android:
            return false
        }
    }

    private func renewDoubaoWebProactively(force: Bool) async -> ASRSessionRenewalOutcome {
        guard let snapshot = ASRParamsStore.loadSnapshot(allowExpired: true) else {
            return .skipped
        }

        if snapshot.hasRequiredAuthCookies {
            let probeResult = await DoubaoWebSessionKeepalive.probe(params: snapshot)
            switch probeResult {
            case let .valid(refreshedCookies):
                let merged = ASRParamsStore.mergeCookies(refreshedCookies) ?? snapshot
                let didUpdateCookies = !refreshedCookies.isEmpty
                    && merged.authCookieSignature() != snapshot.authCookieSignature()
                if !force && !merged.needsProactiveRenewal() {
                    return didUpdateCookies ? .renewed : .upToDate
                }
                let refreshed = await webViewManager.refreshSessionSilently()
                return refreshed ? .renewed : (didUpdateCookies ? .renewed : .upToDate)
            case .authExpired:
                let refreshed = await webViewManager.refreshSessionSilently(
                    rejectedCookieSignature: snapshot.authCookieSignature(),
                    validateSession: { params in
                        if case .valid = await DoubaoWebSessionKeepalive.probe(params: params) {
                            return true
                        }
                        return false
                    }
                )
                return refreshed ? .renewed : .failed
            case .inconclusive:
                if !force && !snapshot.needsProactiveRenewal() {
                    return .upToDate
                }
                let refreshed = await webViewManager.refreshSessionSilently()
                return refreshed ? .renewed : .failed
            }
        }

        let refreshed = await webViewManager.refreshSessionSilently(
            rejectedCookieSignature: snapshot.authCookieSignature(),
            validateSession: { params in
                if case .valid = await DoubaoWebSessionKeepalive.probe(params: params) {
                    return true
                }
                return false
            }
        )
        return refreshed ? .renewed : .failed
    }

    private func renewBageshuoProactively(force: Bool) async -> ASRSessionRenewalOutcome {
        let source = BageshuoASRParamsStore.credentialSource
        if source == .installedApp {
            let current = BageshuoASRParamsStore.loadStoredSnapshot(allowExpired: true)
                ?? BageshuoASRParamsStore.load()
            guard let current else { return .skipped }
            if !force && !current.needsProactiveRenewal() {
                return .upToDate
            }
            if let refreshed = await BageshuoASRParamsStore.rehydrateInstalledApp() {
                BageshuoASRParamsStore.updateRehydratedInstalledParams(refreshed)
                return .renewed
            }
            return current.hasRequiredAuthCookies ? .upToDate : .failed
        }

        guard let snapshot = BageshuoASRParamsStore.loadStoredSnapshot(allowExpired: true) else {
            return .skipped
        }

        if snapshot.hasRequiredAuthCookies {
            let probeResult = await BageshuoSessionKeepalive.probe(params: snapshot)
            switch probeResult {
            case let .valid(refreshedCookies):
                let merged = BageshuoASRParamsStore.mergeCookies(refreshedCookies) ?? snapshot
                if !force && !merged.needsProactiveRenewal() {
                    return refreshedCookies.isEmpty ? .upToDate : .renewed
                }
            case .authExpired:
                break
            case .inconclusive:
                if !force && !snapshot.needsProactiveRenewal() {
                    return .upToDate
                }
            }
        }

        if await BageshuoASRParamsStore.rehydrateStoredSession() != nil {
            return .renewed
        }

        let refreshed = await bageshuoWebViewManager.refreshSessionSilently(
            rejectedCookieSignature: snapshot.hasRequiredAuthCookies ? nil : snapshot.authCookieSignature(),
            validateSession: { params in
                if case .valid = await BageshuoSessionKeepalive.probe(params: params) {
                    return true
                }
                return false
            }
        )
        return refreshed ? .renewed : (snapshot.hasRequiredAuthCookies ? .upToDate : .failed)
    }

    private func recoverBageshuoFromAuthFailure(rejectedCookieSignature: String?) async -> Bool {
        let existingSnapshot = BageshuoASRParamsStore.loadStoredSnapshot(allowExpired: true)
        let signature = rejectedCookieSignature ?? existingSnapshot?.authCookieSignature()

        if let rehydrated = await BageshuoASRParamsStore.rehydrateStoredSession() {
            if signature == nil || rehydrated.authCookieSignature() != signature {
                return true
            }
            if case .valid = await BageshuoSessionKeepalive.probe(params: rehydrated) {
                return true
            }
        }

        guard BageshuoASRParamsStore.credentialSource != .installedApp else {
            return false
        }

        return await bageshuoWebViewManager.refreshSessionSilently(
            rejectedCookieSignature: signature,
            validateSession: { params in
                if case .valid = await BageshuoSessionKeepalive.probe(params: params) {
                    return true
                }
                return false
            }
        )
    }

    private func renewChatterflyProactively(force: Bool) async -> ASRSessionRenewalOutcome {
        if let stored = ChatterflyAuthTokenStore.load() {
            if !force && stored.isUsable && !stored.needsProactiveRenewal() {
                return .upToDate
            }
            if !stored.isUsable || stored.needsProactiveRenewal() {
                let refreshed = await ChatterflySessionRefresher.refreshToken(
                    rejectedToken: stored.isUsable ? nil : stored.accessToken,
                    forceRefresh: true
                )
                return refreshed != nil ? .renewed : (stored.isUsable ? .upToDate : .failed)
            }
            // Forced validation check when user explicitly requests login repair
            let client = ChatterflyEncryptWallClient()
            if await client.validateAccessToken(stored.accessToken) {
                return .upToDate
            }
            let refreshed = await ChatterflySessionRefresher.refreshToken(
                rejectedToken: stored.accessToken,
                forceRefresh: true,
                encryptWallClient: client
            )
            return refreshed != nil ? .renewed : .failed
        }

        if ChatterflyAuthTokenStore.reloadNativeAccessToken() != nil {
            return .upToDate
        }
        return .skipped
    }
}
