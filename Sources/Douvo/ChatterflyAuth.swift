import CryptoKit
import Foundation

struct ChatterflyAuthToken: Codable, Equatable, Sendable {
    let accessToken: String
    let refreshToken: String?
    let tokenType: String?
    let userID: String?
    let expiresAt: Date?

    var isUsable: Bool {
        isUsable(at: Date())
    }

    func isUsable(at date: Date) -> Bool {
        !accessToken.isEmpty && (expiresAt == nil || expiresAt! > date)
    }

    func needsProactiveRenewal(
        at date: Date = Date(),
        leadTime: TimeInterval = 10 * 60
    ) -> Bool {
        guard !accessToken.isEmpty else { return true }
        guard let expiresAt else { return false }
        return expiresAt <= date.addingTimeInterval(leadTime)
    }

    func mergedWithRefreshed(_ refreshed: ChatterflyAuthToken) -> ChatterflyAuthToken {
        ChatterflyAuthToken(
            accessToken: refreshed.accessToken,
            refreshToken: refreshed.refreshToken?.isEmpty == false ? refreshed.refreshToken : refreshToken,
            tokenType: refreshed.tokenType?.isEmpty == false ? refreshed.tokenType : tokenType,
            userID: refreshed.userID?.isEmpty == false ? refreshed.userID : userID,
            expiresAt: refreshed.expiresAt
        )
    }

    func tokenSignature() -> String {
        SHA256.hash(data: Data(accessToken.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func withUserID(_ userID: String) -> ChatterflyAuthToken {
        ChatterflyAuthToken(
            accessToken: accessToken,
            refreshToken: refreshToken,
            tokenType: tokenType,
            userID: userID,
            expiresAt: expiresAt
        )
    }

    static func from(payload: [String: Any]) -> ChatterflyAuthToken? {
        let values = flattened(payload)
        guard let accessToken = stringValue(values["access_token"] ?? values["accessToken"]),
              !accessToken.isEmpty else {
            return nil
        }

        let expiresAt: Date?
        if let expiresIn = numberValue(values["expires_in"] ?? values["expiresIn"]) {
            expiresAt = Date().addingTimeInterval(expiresIn)
        } else {
            expiresAt = nil
        }

        return ChatterflyAuthToken(
            accessToken: accessToken,
            refreshToken: stringValue(values["refresh_token"] ?? values["refreshToken"]),
            tokenType: stringValue(values["token_type"] ?? values["tokenType"]),
            userID: stringValue(values["uid"] ?? values["user_id"] ?? values["userId"] ?? values["oneid"]),
            expiresAt: expiresAt
        )
    }

    var debugInfo: String {
        let expiry = expiresAt.map { String(Int($0.timeIntervalSince1970)) } ?? "none"
        return "Chatterfly: accessTokenSet=\(!accessToken.isEmpty) refreshTokenSet=\(refreshToken?.isEmpty == false) expiresAt=\(expiry)"
    }

    private static func flattened(_ payload: [String: Any]) -> [String: Any] {
        var values = payload
        for key in ["data", "result", "token"] {
            if let nested = payload[key] as? [String: Any] {
                values.merge(nested) { current, _ in current }
            }
        }
        return values
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }

    private static func numberValue(_ value: Any?) -> TimeInterval? {
        if let value = value as? NSNumber { return value.doubleValue }
        if let value = value as? String { return TimeInterval(value) }
        return nil
    }
}

/// In-memory file-mtime cache for Chatterfly's installed `accs.dat` credentials,
/// avoiding repeated file reads, AES decryption, and `NSKeyedUnarchiver` decoding
/// on every recording start.
enum ChatterflyNativeIdentityCache {
    private static let accsRelativePath = "Library/Application Support/Chatterfly/InputMethod/ChatterflyPY.users/accs.dat"

    private struct Entry: Sendable {
        let stamp: FileContentStamp
        let accessToken: String?
        let userID: String?
    }

    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var entriesByPath: [String: Entry] = [:]
        var missCount = 0
    }

    private static let storage = Storage()

    static func defaultAccsURL(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> URL {
        homeDirectory.appendingPathComponent(accsRelativePath)
    }

    static func currentAccessToken(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        currentAccessToken(at: defaultAccsURL(homeDirectory: homeDirectory))
    }

    static func currentAccessToken(at url: URL) -> String? {
        entry(at: url).accessToken
    }

    static func currentUserID(
        homeDirectory: URL = FileManager.default.homeDirectoryForCurrentUser
    ) -> String? {
        currentUserID(at: defaultAccsURL(homeDirectory: homeDirectory))
    }

    static func currentUserID(at url: URL) -> String? {
        entry(at: url).userID
    }

    static func invalidate() {
        storage.lock.lock()
        storage.entriesByPath.removeAll()
        storage.lock.unlock()
    }

    static var cacheMissCountForTesting: Int {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.missCount
    }

    private static func entry(at url: URL) -> Entry {
        let path = url.path
        let stamp = FileContentStamp.forURL(url)
        storage.lock.lock()
        if let cached = storage.entriesByPath[path], cached.stamp == stamp {
            storage.lock.unlock()
            return cached
        }
        storage.lock.unlock()

        let loaded: Entry
        if stamp.exists {
            loaded = Entry(
                stamp: stamp,
                accessToken: ChatterflyNativeIdentityStore.currentAccessToken(at: url),
                userID: ChatterflyNativeIdentityStore.currentUserID(at: url)
            )
        } else {
            loaded = Entry(stamp: stamp, accessToken: nil, userID: nil)
        }

        storage.lock.lock()
        storage.entriesByPath[path] = loaded
        storage.missCount += 1
        storage.lock.unlock()
        return loaded
    }
}

enum ChatterflyAuthTokenStore {
    private static let nativeIdentityDisabledKey = "chatterflyNativeIdentityDisabled"

    private final class TokenCache: @unchecked Sendable {
        let lock = NSLock()
        var cachedStamp: FileContentStamp?
        var cachedToken: ChatterflyAuthToken?
        var hasCachedValue = false
    }

    private static let tokenCache = TokenCache()

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("Douvo", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("chatterfly_auth.json")
    }

    static var isNativeIdentityEnabled: Bool {
        !UserDefaults.standard.bool(forKey: nativeIdentityDisabledKey)
    }

    static var accessToken: String? {
        if let token = load(), token.isUsable {
            return token.accessToken
        }
        guard isNativeIdentityEnabled else {
            return nil
        }
        return ChatterflyNativeIdentityCache.currentAccessToken()
    }

    static func reloadNativeAccessToken() -> String? {
        guard isNativeIdentityEnabled else {
            return nil
        }
        ChatterflyNativeIdentityCache.invalidate()
        return ChatterflyNativeIdentityCache.currentAccessToken()
    }

    static var hasUsableCredentials: Bool {
        accessToken?.isEmpty == false
    }

    static func load() -> ChatterflyAuthToken? {
        let url = fileURL
        let stamp = FileContentStamp.forURL(url)
        tokenCache.lock.lock()
        if tokenCache.hasCachedValue, tokenCache.cachedStamp == stamp {
            let cached = tokenCache.cachedToken
            tokenCache.lock.unlock()
            return cached
        }
        tokenCache.lock.unlock()

        let decoded: ChatterflyAuthToken?
        if stamp.exists, let data = try? Data(contentsOf: url) {
            decoded = try? JSONDecoder().decode(ChatterflyAuthToken.self, from: data)
        } else {
            decoded = nil
        }

        tokenCache.lock.lock()
        tokenCache.cachedStamp = stamp
        tokenCache.cachedToken = decoded
        tokenCache.hasCachedValue = true
        tokenCache.lock.unlock()
        return decoded
    }

    static func save(_ token: ChatterflyAuthToken) {
        guard let data = try? JSONEncoder().encode(token) else { return }
        UserDefaults.standard.set(false, forKey: nativeIdentityDisabledKey)
        try? data.write(to: fileURL, options: [.atomic])
        invalidateCaches()
    }

    static func clear() {
        UserDefaults.standard.set(true, forKey: nativeIdentityDisabledKey)
        try? FileManager.default.removeItem(at: fileURL)
        invalidateCaches()
    }

    /// Removes only Douvo's stored token file after an authentication rejection
    /// without permanently suppressing the installed Chatterfly input method's
    /// `accs.dat` credentials.
    static func clearStoredTokenOnly() {
        try? FileManager.default.removeItem(at: fileURL)
        invalidateCaches()
    }

    static func invalidateCaches() {
        tokenCache.lock.lock()
        tokenCache.cachedStamp = nil
        tokenCache.cachedToken = nil
        tokenCache.hasCachedValue = false
        tokenCache.lock.unlock()
        ChatterflyNativeIdentityCache.invalidate()
    }

    static func debugInfo() -> String {
        if let token = load(), token.isUsable {
            return token.debugInfo
        }
        if !UserDefaults.standard.bool(forKey: nativeIdentityDisabledKey),
           ChatterflyNativeIdentityCache.currentAccessToken() != nil {
            return "Chatterfly: using installed input method credentials"
        }
        return "Chatterfly: not logged in"
    }
}

enum ChatterflyAuthBridgeParser {
    static let bridgeNames = [
        "ime.common.goBack",
        "ime.common.encryptWallRequest",
        "ime.common.closeLoading",
        "ime.common.beaconReport",
        "ime.common.getImeHRV",
        "ime.common.getQ36",
        "ime.login.notifyClientLoginSuccess",
        "ime.login.notifyClientLoginFailed"
    ]

    static func dictionary(bodyData: Data?, bodyString: String?) -> [String: Any]? {
        if let bodyData, let object = try? JSONSerialization.jsonObject(with: bodyData),
           let dictionary = object as? [String: Any] {
            return dictionary
        }
        if let bodyString, let data = bodyString.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data),
           let dictionary = object as? [String: Any] {
            return dictionary
        }
        return nil
    }

    static func parameter(bodyData: Data?, bodyString: String?) -> [String: Any]? {
        guard let dictionary = dictionary(bodyData: bodyData, bodyString: bodyString) else {
            return nil
        }
        return object(from: dictionary["param"]) ?? dictionary
    }

    static func callback(bodyData: Data?, bodyString: String?) -> String? {
        dictionary(bodyData: bodyData, bodyString: bodyString)?["callback"] as? String
    }

    static func token(bodyData: Data?, bodyString: String?) -> ChatterflyAuthToken? {
        guard let parameter = parameter(bodyData: bodyData, bodyString: bodyString) else {
            return nil
        }
        return ChatterflyAuthToken.from(payload: parameter)
    }

    private static func object(from value: Any?) -> [String: Any]? {
        if let dictionary = value as? [String: Any] { return dictionary }
        guard let string = value as? String,
              let data = string.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        if let dictionary = object as? [String: Any] { return dictionary }
        if let nestedString = object as? String,
           let nestedData = nestedString.data(using: .utf8),
           let nestedObject = try? JSONSerialization.jsonObject(with: nestedData) {
            return nestedObject as? [String: Any]
        }
        return nil
    }
}
