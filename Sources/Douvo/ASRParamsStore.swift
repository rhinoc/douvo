import CryptoKit
import Foundation

struct DoubaoASRParams: Codable, Sendable {
    let cookies: [String: String]
    let cookieExpiresAt: [String: Date]
    let deviceId: String
    let webId: String

    var hasRequiredAuthCookies: Bool {
        hasRequiredAuthCookies(at: Date())
    }

    func hasRequiredAuthCookies(at date: Date) -> Bool {
        Self.authCookieNames.contains { name in
            guard let value = cookies[name] else { return false }
            guard !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            guard let expiresAt = cookieExpiresAt[name] else { return true }
            return expiresAt > date
        }
    }

    func earliestAuthCookieExpiration(at date: Date = Date()) -> Date? {
        let expirations = Self.authCookieNames.compactMap { name -> Date? in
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
        leadTime: TimeInterval = 48 * 3600
    ) -> Bool {
        guard hasRequiredAuthCookies(at: date) else { return true }
        guard let earliest = earliestAuthCookieExpiration(at: date) else { return false }
        return earliest <= date.addingTimeInterval(leadTime)
    }

    func authCookieSignature() -> String {
        let canonical = Self.authCookieNames.sorted().compactMap { name -> String? in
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
    ) -> (params: DoubaoASRParams, didChange: Bool) {
        var updatedCookies = cookies
        var updatedExpirations = cookieExpiresAt
        var didChange = false

        for cookie in httpCookies {
            let domain = cookie.domain.lowercased()
            if !domain.isEmpty && !domain.contains("doubao.com") {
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

        let merged = DoubaoASRParams(
            cookies: updatedCookies,
            cookieExpiresAt: updatedExpirations,
            deviceId: deviceId,
            webId: webId
        )
        return (merged, didChange)
    }

    var cookieNamesForLog: String {
        cookies.keys.sorted().joined(separator: ",")
    }

    var cookieHeader: String {
        cookies.keys.sorted().compactMap { name in
            guard let value = cookies[name] else { return nil }
            return "\(name)=\(value)"
        }.joined(separator: "; ")
    }

    static let authCookieNames: Set<String> = [
        "sessionid",
        "sessionid_ss",
        "sid_tt",
        "session_tlb_tag"
    ]

    init(
        cookies: [String: String],
        cookieExpiresAt: [String: Date] = [:],
        deviceId: String,
        webId: String
    ) {
        self.cookies = cookies
        self.cookieExpiresAt = cookieExpiresAt
        self.deviceId = deviceId
        self.webId = webId
    }

    init(httpCookies: [HTTPCookie], deviceId: String, webId: String) {
        var values: [String: String] = [:]
        var expirationDates: [String: Date] = [:]
        for cookie in httpCookies {
            values[cookie.name] = cookie.value
            if let expiresDate = cookie.expiresDate {
                expirationDates[cookie.name] = expiresDate
            } else {
                expirationDates.removeValue(forKey: cookie.name)
            }
        }
        self.cookies = values
        self.cookieExpiresAt = expirationDates
        self.deviceId = deviceId
        self.webId = webId
    }

    private enum CodingKeys: String, CodingKey {
        case cookies
        case cookieExpiresAt
        case deviceId
        case webId
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        cookies = try container.decode([String: String].self, forKey: .cookies)
        // Older files only stored cookie values. Missing expiry metadata means
        // the server must still be allowed to make the final auth decision.
        cookieExpiresAt = try container.decodeIfPresent([String: Date].self, forKey: .cookieExpiresAt) ?? [:]
        deviceId = try container.decode(String.self, forKey: .deviceId)
        webId = try container.decode(String.self, forKey: .webId)
    }
}

enum ASRParamsStore {
    private static var fileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("Douvo", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory.appendingPathComponent("asr_params.json")
    }

    static func loadSnapshot(allowExpired: Bool = false) -> DoubaoASRParams? {
        guard let data = try? Data(contentsOf: fileURL) else {
            return nil
        }
        guard let params = try? JSONDecoder().decode(DoubaoASRParams.self, from: data) else {
            return nil
        }
        if allowExpired || params.hasRequiredAuthCookies {
            return params
        }
        return nil
    }

    static func load() -> DoubaoASRParams? {
        guard let data = try? Data(contentsOf: fileURL) else {
            AppLog.info("ASR params load miss path=\(fileURL.path)")
            return nil
        }
        let params = try? JSONDecoder().decode(DoubaoASRParams.self, from: data)
        AppLog.info("ASR params load result=\(params != nil) hasAuthCookies=\(params?.hasRequiredAuthCookies ?? false) path=\(fileURL.path)")
        if let params, !params.hasRequiredAuthCookies {
            AppLog.error("ASR params expired or missing auth cookies cookieNames=\(params.cookieNamesForLog)")
            return nil
        }
        return params
    }

    @discardableResult
    static func mergeCookies(
        _ httpCookies: [HTTPCookie],
        at date: Date = Date()
    ) -> DoubaoASRParams? {
        guard !httpCookies.isEmpty,
              let existing = loadSnapshot(allowExpired: true) else {
            return nil
        }
        let (merged, didChange) = existing.merging(httpCookies: httpCookies, at: date)
        guard merged.hasRequiredAuthCookies(at: date) else {
            return nil
        }
        if didChange {
            save(merged)
            AppLog.info("ASR params updated from Set-Cookie cookieCount=\(merged.cookies.count)")
        }
        return merged
    }

    static func save(_ params: DoubaoASRParams) {
        guard let data = try? JSONEncoder().encode(params) else { return }
        try? data.write(to: fileURL, options: [.atomic])
        AppLog.info("ASR params saved path=\(fileURL.path) cookieCount=\(params.cookies.count) hasAuthCookies=\(params.hasRequiredAuthCookies) cookieNames=\(params.cookieNamesForLog)")
    }

    static func clear() {
        try? FileManager.default.removeItem(at: fileURL)
        AppLog.info("ASR params cleared path=\(fileURL.path)")
    }

    static func loginDebugInfo() -> String? {
        guard let params = load() else { return nil }
        return """
        Douvo Login Debug Info
        hasRequiredAuthCookies: \(params.hasRequiredAuthCookies)
        cookieCount: \(params.cookies.count)
        cookieNames: \(params.cookieNamesForLog)
        deviceIdSet: \(!params.deviceId.isEmpty)
        webIdSet: \(!params.webId.isEmpty)
        paramsPath: \(fileURL.path)
        logPath: \(AppLog.fileURL.path)
        """
    }
}
