import CryptoKit
import Foundation

struct BageshuoASRParams: Codable, Sendable {
    private static let authenticationCookieNames: Set<String> = [
        "DICT_UT",
        "DICT-PC",
        "cf7",
        "umurscookie"
    ]

    let cookies: [String: String]
    let cookieExpiresAt: [String: Date]
    let typelessUser: String?
    let deviceID: String?

    var hasRequiredAuthCookies: Bool {
        hasRequiredAuthCookies(at: Date())
    }

    func hasRequiredAuthCookies(at date: Date) -> Bool {
        guard let typelessUser,
              !typelessUser.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        return cookies.contains { name, value in
            guard Self.authenticationCookieNames.contains(name) else {
                return false
            }
            guard !name.isEmpty, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return false
            }
            guard let expiresAt = cookieExpiresAt[name] else { return true }
            return expiresAt > date
        }
    }

    var rehydrationToken: String? {
        guard let token = cookies["DICT-PC"]?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    func earliestAuthCookieExpiration(at date: Date = Date()) -> Date? {
        let expirations = Self.authenticationCookieNames.compactMap { name -> Date? in
            guard let value = cookies[name],
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let expiresAt = cookieExpiresAt[name],
                  expiresAt > date else {
                return nil
            }
            return expiresAt
        }
        return expirations.min()
    }

    func needsProactiveRenewal(
        at date: Date = Date(),
        leadTime: TimeInterval = 24 * 3600
    ) -> Bool {
        guard hasRequiredAuthCookies(at: date) else { return true }
        guard let earliest = earliestAuthCookieExpiration(at: date) else { return false }
        return earliest <= date.addingTimeInterval(leadTime)
    }

    func authCookieSignature() -> String {
        let canonical = Self.authenticationCookieNames.sorted().compactMap { name -> String? in
            guard let value = cookies[name],
                  !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                return nil
            }
            return "\(name)=\(value)"
        }.joined(separator: ";")
        return SHA256.hash(data: Data(canonical.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func merging(
        httpCookies: [HTTPCookie],
        at date: Date = Date()
    ) -> (params: BageshuoASRParams, didChange: Bool) {
        var updatedCookies = cookies
        var updatedExpirations = cookieExpiresAt
        var didChange = false

        for cookie in httpCookies {
            let domain = cookie.domain.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
            if !domain.isEmpty && domain != "youdao.com" && !domain.hasSuffix(".youdao.com") {
                continue
            }
            let trimmedValue = cookie.value.trimmingCharacters(in: .whitespacesAndNewlines)
            let isExplicitlyExpired = cookie.expiresDate.map { $0 <= date } ?? false
            if trimmedValue.isEmpty || isExplicitlyExpired {
                if updatedCookies.removeValue(forKey: cookie.name) != nil {
                    didChange = true
                }
                if updatedExpirations.removeValue(forKey: cookie.name) != nil {
                    didChange = true
                }
                continue
            }

            if updatedCookies[cookie.name] != cookie.value {
                updatedCookies[cookie.name] = cookie.value
                didChange = true
            }
            if let expiresDate = cookie.expiresDate {
                if updatedExpirations[cookie.name] != expiresDate {
                    updatedExpirations[cookie.name] = expiresDate
                    didChange = true
                }
            } else if updatedExpirations.removeValue(forKey: cookie.name) != nil {
                didChange = true
            }
        }

        let resolvedUser = typelessUser ?? updatedCookies["DICT_UT"]
        let merged = BageshuoASRParams(
            cookies: updatedCookies,
            cookieExpiresAt: updatedExpirations,
            typelessUser: resolvedUser,
            deviceID: deviceID
        )
        return (merged, didChange)
    }

    var cookieHeader: String {
        cookies.keys.sorted().compactMap { name in
            guard let value = cookies[name] else { return nil }
            return "\(name)=\(value)"
        }.joined(separator: "; ")
    }

    var cookieNamesForLog: String {
        cookies.keys.sorted().joined(separator: ",")
    }

    init(httpCookies: [HTTPCookie], typelessUser: String? = nil, deviceID: String? = nil) {
        var values: [String: String] = [:]
        var expirationDates: [String: Date] = [:]
        for cookie in httpCookies {
            values[cookie.name] = cookie.value
            if let expiresDate = cookie.expiresDate {
                expirationDates[cookie.name] = expiresDate
            }
        }
        cookies = values
        cookieExpiresAt = expirationDates
        self.typelessUser = typelessUser ?? values["DICT_UT"]
        self.deviceID = deviceID
    }

    init(
        cookies: [String: String],
        cookieExpiresAt: [String: Date] = [:],
        typelessUser: String? = nil,
        deviceID: String? = nil
    ) {
        self.cookies = cookies
        self.cookieExpiresAt = cookieExpiresAt
        self.typelessUser = typelessUser ?? cookies["DICT_UT"]
        self.deviceID = deviceID
    }
}

enum BageshuoASRParamsSource: String {
    case installedApp = "installed-app"
    case douvoWebView = "douvo-webview"
}

enum BageshuoInstalledAppCredentialImporter {
    private struct StoreData: Decodable {
        let login: LoginState?
        let deviceId: String?
        let accountSessionToken: String?
    }

    private struct LoginState: Decodable {
        let loggedIn: Bool?
        let account: String?
        let userId: String?
        let pc: String?
        let pci: String?
        let tp: String?
    }

    private static let accountPollURL = URL(string: "https://dict.youdao.com/login/acc/poll")!
    private static let rehydrateTimeout: TimeInterval = 8
    private static let rehydrateSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = rehydrateTimeout
        configuration.timeoutIntervalForResource = rehydrateTimeout
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        return URLSession(configuration: configuration)
    }()

    static var binaryCookiesURL: URL {
        FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HTTPStorages", isDirectory: true)
            .appendingPathComponent("com.bageshuo.binarycookies")
    }

    static var storeURL: URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.bageshuo", isDirectory: true)
            .appendingPathComponent("bageshuo-store.json")
    }

    static func load() -> BageshuoASRParams? {
        guard let data = try? Data(contentsOf: storeURL) else {
            return nil
        }
        let cookieData = try? Data(contentsOf: binaryCookiesURL)
        return params(from: data, cookieData: cookieData)
    }

    static func rehydrate() async -> BageshuoASRParams? {
        guard let data = try? Data(contentsOf: storeURL),
              let store = try? JSONDecoder().decode(StoreData.self, from: data),
              let login = store.login,
              login.loggedIn == true,
              let typelessUser = nonEmpty(login.userId) ?? nonEmpty(login.account),
              let accountSessionToken = nonEmpty(store.accountSessionToken),
              let deviceID = nonEmpty(store.deviceId) else {
            AppLog.info("Bage Shuo session-rehydrate skipped reason=missing-installed-session")
            return nil
        }

        let installedParams: BageshuoASRParams?
        if let cookieData = try? Data(contentsOf: binaryCookiesURL) {
            installedParams = params(from: data, cookieData: cookieData)
        } else {
            installedParams = nil
        }

        return await rehydrate(
            accountSessionToken: accountSessionToken,
            typelessUser: typelessUser,
            deviceID: deviceID,
            existingParams: installedParams
        )
    }

    static func rehydrate(
        accountSessionToken: String,
        typelessUser: String,
        deviceID: String?,
        existingParams: BageshuoASRParams? = nil,
        urlSession: URLSession? = nil
    ) async -> BageshuoASRParams? {
        guard let body = sessionRehydrateForm(accountSessionToken: accountSessionToken) else {
            AppLog.info("Bage Shuo session-rehydrate skipped reason=invalid-form")
            return nil
        }

        var request = URLRequest(url: accountPollURL)
        request.httpMethod = "POST"
        request.timeoutInterval = rehydrateTimeout
        request.httpShouldHandleCookies = false
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(typelessUser, forHTTPHeaderField: "X-Typeless-User")
        request.setValue(DoubaoClient.userAgent, forHTTPHeaderField: "User-Agent")
        if let existingParams, !existingParams.cookies.isEmpty {
            request.setValue(existingParams.cookieHeader, forHTTPHeaderField: "Cookie")
        }
        request.httpBody = body

        let session = urlSession ?? rehydrateSession
        do {
            let (responseData, response) = try await session.data(for: request)
            guard let httpResponse = response as? HTTPURLResponse,
                  (200..<300).contains(httpResponse.statusCode) else {
                let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
                AppLog.info("Bage Shuo session-rehydrate result=rejected httpStatus=\(statusCode)")
                return nil
            }
            guard sessionRehydrateLoginValue(from: responseData) == true else {
                AppLog.info("Bage Shuo session-rehydrate result=rejected login=false")
                return nil
            }

            let responseCookies = cookies(from: httpResponse, url: accountPollURL)
            let refreshedParams: BageshuoASRParams
            if let existingParams, !responseCookies.isEmpty {
                let (merged, _) = existingParams.merging(httpCookies: responseCookies)
                refreshedParams = BageshuoASRParams(
                    cookies: merged.cookies,
                    cookieExpiresAt: merged.cookieExpiresAt,
                    typelessUser: typelessUser,
                    deviceID: deviceID ?? merged.deviceID
                )
            } else {
                refreshedParams = BageshuoASRParams(
                    httpCookies: responseCookies,
                    typelessUser: typelessUser,
                    deviceID: deviceID
                )
            }
            guard refreshedParams.hasRequiredAuthCookies else {
                AppLog.info("Bage Shuo session-rehydrate result=rejected reason=response-cookies-incomplete")
                return nil
            }
            AppLog.info("Bage Shuo session-rehydrate result=complete cookieNames=\(refreshedParams.cookieNamesForLog)")
            return refreshedParams
        } catch is CancellationError {
            return nil
        } catch {
            AppLog.info("Bage Shuo session-rehydrate result=failed")
            return nil
        }
    }

    static func sessionRehydrateForm(accountSessionToken: String) -> Data? {
        var components = URLComponents()
        components.queryItems = [
            URLQueryItem(name: "cf", value: "7"),
            URLQueryItem(name: "DICT-PC", value: accountSessionToken),
            URLQueryItem(name: "um", value: "true"),
            URLQueryItem(name: "product", value: "DICT")
        ]
        return components.percentEncodedQuery?.data(using: .utf8)
    }

    static func sessionRehydrateLoginValue(from data: Data) -> Bool? {
        guard let object = try? JSONSerialization.jsonObject(with: data) else {
            return nil
        }
        guard let dictionary = object as? [String: Any] else {
            return nil
        }
        if let login = dictionary["login"] as? Bool {
            return login
        }
        if let payload = dictionary["data"] as? [String: Any],
           let login = payload["login"] as? Bool {
            return login
        }
        return nil
    }

    static func cookies(from response: HTTPURLResponse, url: URL) -> [HTTPCookie] {
        var result: [HTTPCookie] = []
        for (headerName, headerValue) in response.allHeaderFields {
            guard String(describing: headerName).caseInsensitiveCompare("Set-Cookie") == .orderedSame else {
                continue
            }
            let values: [String]
            if let value = headerValue as? String {
                values = [value]
            } else if let value = headerValue as? [String] {
                values = value
            } else if let value = headerValue as? [Any] {
                values = value.compactMap { $0 as? String }
            } else {
                values = []
            }
            for value in values {
                result.append(contentsOf: HTTPCookie.cookies(
                    withResponseHeaderFields: ["Set-Cookie": value],
                    for: url
                ))
            }
        }
        return result
    }

    static func params(from data: Data, cookieData: Data? = nil) -> BageshuoASRParams? {
        guard let store = try? JSONDecoder().decode(StoreData.self, from: data),
              let login = store.login,
              login.loggedIn == true,
              let typelessUser = nonEmpty(login.userId) ?? nonEmpty(login.account) else {
            return nil
        }

        // The original client obtains its Cookie header from the account
        // WebView. The persisted login JSON only contains a reduced set of
        // account fields, so prefer the native HTTP cookie store when it is
        // available and use those fields only as a last-resort reconstruction.
        let deviceID = nonEmpty(store.deviceId)

        if let cookieData,
           let cookieRecords = BageshuoBinaryCookies.records(from: cookieData),
           !cookieRecords.isEmpty {
            var cookieValues: [String: String] = [:]
            var expirations: [String: Date] = [:]
            for record in cookieRecords {
                cookieValues[record.name] = record.value
                if let expiresAt = record.expiresAt {
                    expirations[record.name] = expiresAt
                } else {
                    expirations.removeValue(forKey: record.name)
                }
            }
            let params = BageshuoASRParams(
                cookies: cookieValues,
                cookieExpiresAt: expirations,
                typelessUser: typelessUser,
                deviceID: deviceID
            )
            if params.hasRequiredAuthCookies {
                return params
            }
        }

        guard let pc = nonEmpty(login.pc),
              let pci = nonEmpty(login.pci),
              let tp = nonEmpty(login.tp) else {
            return nil
        }

        // Legacy installed-client fields are not the names used by the
        // WebView Cookie header. Keep this reconstruction only for machines
        // where the native cookie file is not available.
        let params = BageshuoASRParams(cookies: [
            "DICT-PC": pci,
            "cf7": pc,
            "umurscookie": tp
        ], typelessUser: typelessUser, deviceID: deviceID)
        return params.hasRequiredAuthCookies ? params : nil
    }

    static func cookieRecords(from data: Data) -> [BageshuoCookieRecord]? {
        BageshuoBinaryCookies.records(from: data)
    }

    private static func nonEmpty(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return value
    }
}

struct BageshuoCookieRecord: Equatable, Sendable {
    let domain: String
    let name: String
    let path: String
    let value: String
    let expiresAt: Date?
}

private enum BageshuoBinaryCookies {
    private static let magic = Data([0x63, 0x6f, 0x6f, 0x6b])
    private static let pageMagic = Data([0x00, 0x00, 0x01, 0x00])
    private static let cookieHeaderSize = 56

    static func records(from data: Data) -> [BageshuoCookieRecord]? {
        guard data.count >= 12, data.prefix(4) == magic,
              let pageCount = uint32BE(data, at: 4),
              pageCount > 0, pageCount <= 128 else {
            return nil
        }

        let pageCountInt = Int(pageCount)
        let pageSizesEnd = 8 + pageCountInt * 4
        guard pageSizesEnd <= data.count else { return nil }

        var pageSizes: [Int] = []
        for index in 0..<pageCountInt {
            guard let pageSize = uint32BE(data, at: 8 + index * 4),
                  pageSize > 0,
                  pageSize <= UInt32(data.count - pageSizesEnd) else {
                return nil
            }
            pageSizes.append(Int(pageSize))
        }

        var pageOffset = pageSizesEnd
        var parsedRecords: [BageshuoCookieRecord] = []
        for pageSize in pageSizes {
            guard pageOffset <= data.count - pageSize else { return nil }
            let page = data.subdata(in: pageOffset..<(pageOffset + pageSize))
            guard let pageRecords = records(in: page) else { return nil }
            parsedRecords.append(contentsOf: pageRecords)
            pageOffset += pageSize
        }
        return parsedRecords
    }

    private static func records(in page: Data) -> [BageshuoCookieRecord]? {
        guard page.count >= 8, page.prefix(4) == pageMagic,
              let cookieCount = uint32LE(page, at: 4),
              cookieCount <= 10_000 else {
            return nil
        }

        let count = Int(cookieCount)
        let offsetsEnd = 8 + count * 4
        guard offsetsEnd <= page.count else { return nil }

        var records: [BageshuoCookieRecord] = []
        for index in 0..<count {
            guard let offset = uint32LE(page, at: 8 + index * 4),
                  offset <= UInt32(page.count),
                  let record = record(in: page, at: Int(offset)) else {
                return nil
            }
            records.append(record)
        }
        return records
    }

    private static func record(in page: Data, at offset: Int) -> BageshuoCookieRecord? {
        guard offset <= page.count - cookieHeaderSize,
              let size = uint32LE(page, at: offset),
              size >= UInt32(cookieHeaderSize),
              size <= UInt32(page.count - offset) else {
            return nil
        }

        let recordEnd = offset + Int(size)
        guard let urlOffset = uint32LE(page, at: offset + 16),
              let nameOffset = uint32LE(page, at: offset + 20),
              let pathOffset = uint32LE(page, at: offset + 24),
              let valueOffset = uint32LE(page, at: offset + 28),
              let expires = doubleLE(page, at: offset + 40),
              let domain = string(in: page, offset: offset + Int(urlOffset), end: recordEnd),
              let name = string(in: page, offset: offset + Int(nameOffset), end: recordEnd),
              let path = string(in: page, offset: offset + Int(pathOffset), end: recordEnd),
              let value = string(in: page, offset: offset + Int(valueOffset), end: recordEnd) else {
            return nil
        }

        let expiresAt = expires > 0 ? Date(timeIntervalSinceReferenceDate: expires) : nil
        return BageshuoCookieRecord(
            domain: domain,
            name: name,
            path: path,
            value: value,
            expiresAt: expiresAt
        )
    }

    private static func string(in data: Data, offset: Int, end: Int) -> String? {
        guard offset >= 0, offset < end, end <= data.count else { return nil }
        let bytes = data[offset..<end]
        guard let terminator = bytes.firstIndex(of: 0) else { return nil }
        return String(data: bytes[..<terminator], encoding: .utf8)
    }

    private static func uint32BE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= data.count - 4 else { return nil }
        return data[offset..<(offset + 4)].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    }

    private static func uint32LE(_ data: Data, at offset: Int) -> UInt32? {
        guard offset >= 0, offset <= data.count - 4 else { return nil }
        return data[offset..<(offset + 4)].enumerated().reduce(UInt32(0)) {
            $0 | (UInt32($1.element) << UInt32($1.offset * 8))
        }
    }

    private static func doubleLE(_ data: Data, at offset: Int) -> Double? {
        guard let bits = uint64LE(data, at: offset) else { return nil }
        return Double(bitPattern: bits)
    }

    private static func uint64LE(_ data: Data, at offset: Int) -> UInt64? {
        guard offset >= 0, offset <= data.count - 8 else { return nil }
        return data[offset..<(offset + 8)].enumerated().reduce(UInt64(0)) {
            $0 | (UInt64($1.element) << UInt64($1.offset * 8))
        }
    }
}

struct FileContentStamp: Equatable, Sendable {
    let exists: Bool
    let modificationDate: Date?
    let fileSize: UInt64?

    static func forURL(_ url: URL) -> FileContentStamp {
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return FileContentStamp(exists: false, modificationDate: nil, fileSize: nil)
        }
        let mtime = attributes[.modificationDate] as? Date
        let size = (attributes[.size] as? NSNumber)?.uint64Value
        return FileContentStamp(exists: true, modificationDate: mtime, fileSize: size)
    }
}

final class BageshuoParamsMemoryCache: @unchecked Sendable {
    struct Key: Equatable {
        let storedFileStamp: FileContentStamp
        let installedStoreStamp: FileContentStamp
        let binaryCookiesStamp: FileContentStamp
        let credentialSourceRawValue: String?
        let completedInitialImport: Bool
    }

    private let lock = NSLock()
    private var cachedKey: Key?
    private var cachedParams: BageshuoASRParams?
    private var hasCachedValue = false

    func load(
        key: Key,
        now: Date = Date(),
        loader: () -> BageshuoASRParams?
    ) -> BageshuoASRParams? {
        lock.lock()
        if hasCachedValue, cachedKey == key {
            if let params = cachedParams {
                if params.hasRequiredAuthCookies(at: now) {
                    lock.unlock()
                    return params
                }
            } else {
                lock.unlock()
                return nil
            }
        }
        lock.unlock()

        let loaded = loader()

        lock.lock()
        cachedKey = key
        cachedParams = loaded
        hasCachedValue = true
        lock.unlock()
        return loaded
    }

    func invalidate() {
        lock.lock()
        cachedKey = nil
        cachedParams = nil
        hasCachedValue = false
        lock.unlock()
    }
}

enum BageshuoASRParamsStore {
    private static let installedAppImportCompleteKey = "bageshuoInstalledAppImportComplete"
    private static let installedAppImportedFingerprintKey = "bageshuoInstalledAppImportedFingerprint"
    private static let credentialSourceKey = "bageshuoCredentialSource"
    private static let memoryCache = BageshuoParamsMemoryCache()

    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("Douvo", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("bageshuo_asr_params.json")
    }

    static func invalidateCache() {
        memoryCache.invalidate()
    }

    static func load() -> BageshuoASRParams? {
        let key = BageshuoParamsMemoryCache.Key(
            storedFileStamp: FileContentStamp.forURL(fileURL),
            installedStoreStamp: FileContentStamp.forURL(BageshuoInstalledAppCredentialImporter.storeURL),
            binaryCookiesStamp: FileContentStamp.forURL(BageshuoInstalledAppCredentialImporter.binaryCookiesURL),
            credentialSourceRawValue: UserDefaults.standard.string(forKey: credentialSourceKey),
            completedInitialImport: UserDefaults.standard.bool(forKey: installedAppImportCompleteKey)
        )
        return memoryCache.load(key: key) {
            loadUncached()
        }
    }

    private static func loadUncached() -> BageshuoASRParams? {
        let storedParams = loadStoredParams()
        guard let installedParams = BageshuoInstalledAppCredentialImporter.load() else {
            if let storedParams { return storedParams }
            AppLog.info("Bage Shuo params load miss ownPath=\(fileURL.path) installedPath=\(BageshuoInstalledAppCredentialImporter.storeURL.path)")
            return nil
        }

        var credentialSource = UserDefaults.standard.string(forKey: credentialSourceKey)
            .flatMap(BageshuoASRParamsSource.init(rawValue:))
        let installedFingerprint = installedCredentialFingerprint(installedParams)

        // Migrate state written by the first cookie importer. If the saved
        // credentials equal the installed-app credentials, they came from that
        // importer; otherwise they were obtained through Douvo's login window.
        if credentialSource == nil, let storedParams {
            credentialSource = storedParams.cookies == installedParams.cookies
                && storedParams.typelessUser == installedParams.typelessUser
                ? .installedApp
                : .douvoWebView
            UserDefaults.standard.set(credentialSource?.rawValue, forKey: credentialSourceKey)
            if credentialSource == .installedApp {
                UserDefaults.standard.set(installedFingerprint, forKey: installedAppImportedFingerprintKey)
            }
        }

        if shouldImportInstalledParams(
            completedInitialImport: UserDefaults.standard.bool(forKey: installedAppImportCompleteKey),
            storedParams: storedParams,
            installedParams: installedParams,
            credentialSource: credentialSource,
            lastImportedFingerprint: UserDefaults.standard.string(forKey: installedAppImportedFingerprintKey),
            installedFingerprint: installedFingerprint
        ) {
            saveImported(installedParams, fingerprint: installedFingerprint)
            AppLog.info("Bage Shuo params imported from installed app cookieNames=\(installedParams.cookieNamesForLog)")
            return installedParams
        }

        if let storedParams {
            return storedParams
        }

        AppLog.info("Bage Shuo params load miss ownPath=\(fileURL.path) installedPath=\(BageshuoInstalledAppCredentialImporter.storeURL.path)")
        return nil
    }

    static func shouldImportInstalledParams(
        completedInitialImport: Bool,
        storedParams: BageshuoASRParams?,
        installedParams: BageshuoASRParams,
        credentialSource: BageshuoASRParamsSource? = nil,
        lastImportedFingerprint: String? = nil,
        installedFingerprint: String? = nil
    ) -> Bool {
        guard completedInitialImport else { return true }
        guard storedParams != nil else { return false }

        // Credentials captured through Douvo's official login window must not
        // be replaced by a later change in the installed app's cookie store.
        guard credentialSource != .douvoWebView else { return false }

        // A missing fingerprint is a legacy state. It is handled by the
        // migration in load(), which first identifies the source from the
        // currently stored credentials.
        guard let lastImportedFingerprint,
              let installedFingerprint else { return false }
        return lastImportedFingerprint != installedFingerprint
    }

    static func rehydrateInstalledApp() async -> BageshuoASRParams? {
        await BageshuoInstalledAppCredentialImporter.rehydrate()
    }

    static func rehydrateStoredSession(urlSession: URLSession? = nil) async -> BageshuoASRParams? {
        if credentialSource == .installedApp {
            if let refreshed = await rehydrateInstalledApp() {
                updateRehydratedInstalledParams(refreshed)
                return refreshed
            }
            return nil
        }

        guard let stored = loadStoredSnapshot(allowExpired: true),
              let token = stored.rehydrationToken,
              let typelessUser = stored.typelessUser else {
            return nil
        }
        guard let refreshed = await BageshuoInstalledAppCredentialImporter.rehydrate(
            accountSessionToken: token,
            typelessUser: typelessUser,
            deviceID: stored.deviceID,
            existingParams: stored,
            urlSession: urlSession
        ) else {
            return nil
        }
        updateRehydratedWebViewParams(refreshed)
        return refreshed
    }

    static var credentialSource: BageshuoASRParamsSource? {
        UserDefaults.standard.string(forKey: credentialSourceKey)
            .flatMap(BageshuoASRParamsSource.init(rawValue:))
    }

    static func loadStoredSnapshot(allowExpired: Bool = false) -> BageshuoASRParams? {
        guard let data = try? Data(contentsOf: fileURL),
              let params = try? JSONDecoder().decode(BageshuoASRParams.self, from: data) else {
            return nil
        }
        if allowExpired || params.hasRequiredAuthCookies {
            return params
        }
        return nil
    }

    private static func loadStoredParams() -> BageshuoASRParams? {
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        guard let params = try? JSONDecoder().decode(BageshuoASRParams.self, from: data),
              params.hasRequiredAuthCookies else {
            AppLog.error("Bage Shuo params expired or invalid path=\(fileURL.path)")
            return nil
        }
        AppLog.info("Bage Shuo params loaded cookieCount=\(params.cookies.count) cookieNames=\(params.cookieNamesForLog)")
        return params
    }

    static func save(_ params: BageshuoASRParams) {
        persist(params)
        UserDefaults.standard.set(BageshuoASRParamsSource.douvoWebView.rawValue, forKey: credentialSourceKey)
        UserDefaults.standard.set(true, forKey: installedAppImportCompleteKey)
        memoryCache.invalidate()
        AppLog.info("Bage Shuo params saved cookieCount=\(params.cookies.count) cookieNames=\(params.cookieNamesForLog)")
    }

    static func updateRehydratedInstalledParams(_ params: BageshuoASRParams) {
        guard credentialSource == .installedApp else { return }
        persist(params)
        memoryCache.invalidate()
    }

    static func updateRehydratedWebViewParams(_ params: BageshuoASRParams) {
        guard credentialSource != .installedApp else { return }
        persist(params)
        UserDefaults.standard.set(BageshuoASRParamsSource.douvoWebView.rawValue, forKey: credentialSourceKey)
        UserDefaults.standard.set(true, forKey: installedAppImportCompleteKey)
        memoryCache.invalidate()
    }

    @discardableResult
    static func mergeCookies(
        _ httpCookies: [HTTPCookie],
        at date: Date = Date()
    ) -> BageshuoASRParams? {
        guard !httpCookies.isEmpty,
              let existing = loadStoredSnapshot(allowExpired: true) else {
            return nil
        }
        let (merged, didChange) = existing.merging(httpCookies: httpCookies, at: date)
        guard merged.hasRequiredAuthCookies(at: date) else {
            return nil
        }
        if didChange {
            persist(merged)
            memoryCache.invalidate()
            AppLog.info("Bage Shuo params updated from Set-Cookie cookieCount=\(merged.cookies.count)")
        }
        return merged
    }

    private static func saveImported(_ params: BageshuoASRParams, fingerprint: String) {
        persist(params)
        UserDefaults.standard.set(BageshuoASRParamsSource.installedApp.rawValue, forKey: credentialSourceKey)
        UserDefaults.standard.set(fingerprint, forKey: installedAppImportedFingerprintKey)
        UserDefaults.standard.set(true, forKey: installedAppImportCompleteKey)
        memoryCache.invalidate()
    }

    private static func persist(_ params: BageshuoASRParams) {
        guard let data = try? JSONEncoder().encode(params) else { return }
        try? data.write(to: fileURL, options: [.atomic])
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        UserDefaults.standard.set(true, forKey: installedAppImportCompleteKey)
        UserDefaults.standard.removeObject(forKey: credentialSourceKey)
        UserDefaults.standard.removeObject(forKey: installedAppImportedFingerprintKey)
        memoryCache.invalidate()
        AppLog.info("Bage Shuo params cleared path=\(fileURL.path)")
    }

    private static func installedCredentialFingerprint(_ params: BageshuoASRParams) -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let data = try? encoder.encode(params) else { return "" }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    static func loginDebugInfo() -> String? {
        guard let params = load() else { return nil }
        return """
        Douvo Bage Shuo Login Debug Info
        hasRequiredAuthCookies: \(params.hasRequiredAuthCookies)
        cookieCount: \(params.cookies.count)
        cookieNames: \(params.cookieNamesForLog)
        paramsPath: \(fileURL.path)
        logPath: \(AppLog.fileURL.path)
        """
    }
}
