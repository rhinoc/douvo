import Foundation
import Security

enum CorrectionBackend: String, CaseIterable, Identifiable, Sendable {
    case local
    case remote

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .local:
            L10n.text(en: "Local", zh: "本地")
        case .remote:
            L10n.text(en: "Remote", zh: "远端")
        }
    }
}

enum RemoteLLMProvider: String, CaseIterable, Codable, Identifiable, Sendable {
    case ark
    case deepseek
    case siliconflow
    case openai
    case mimo
    case cometapi
    case openrouterFree
    case alibabaCoding
    case codingPlanX
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .ark:
            "Ark"
        case .deepseek:
            "DeepSeek"
        case .openai:
            "OpenAI"
        case .siliconflow:
            "SiliconFlow"
        case .mimo:
            "Mimo"
        case .cometapi:
            "CometAPI"
        case .openrouterFree:
            "OpenRouter Free"
        case .alibabaCoding:
            "Alibaba Coding"
        case .codingPlanX:
            "CodingPlanX"
        case .custom:
            L10n.text(en: "Custom", zh: "自定义")
        }
    }

    var defaultBaseURL: String {
        switch self {
        case .ark:
            "https://ark.cn-beijing.volces.com/api/v3"
        case .deepseek:
            "https://api.deepseek.com/v1"
        case .openai:
            "https://api.openai.com/v1"
        case .siliconflow:
            "https://api.siliconflow.cn/v1"
        case .mimo:
            "https://api.xiaomimimo.com/v1"
        case .cometapi:
            "https://api.cometapi.com/v1"
        case .openrouterFree:
            "https://openrouter.ai/api/v1"
        case .alibabaCoding:
            "https://coding-intl.dashscope.aliyuncs.com/v1"
        case .codingPlanX:
            "https://api.codingplanx.ai/v1"
        case .custom:
            ""
        }
    }

    var defaultModel: String {
        switch self {
        case .ark:
            "deepseek-v3-2"
        case .deepseek:
            "deepseek-v4-flash"
        case .openai:
            "gpt-4o"
        case .siliconflow:
            "Qwen/Qwen2.5-7B-Instruct"
        case .mimo:
            "xiaomi/mimo-v2-flash"
        case .cometapi:
            "gpt-4o"
        case .openrouterFree:
            "qwen/qwen3-coder:free"
        case .alibabaCoding:
            "qwen3-coder-plus"
        case .codingPlanX:
            "gpt-5-mini"
        case .custom:
            ""
        }
    }
}

struct RemoteLLMConfiguration: Sendable {
    let provider: RemoteLLMProvider
    let baseURL: String
    let apiKey: String
    let model: String
    let timeoutSeconds: TimeInterval
    let temperature: Double
    let reasoningMode: LocalLLMReasoningMode

    var isConfigured: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

struct RemoteLLMModelProfile: Codable, Hashable, Identifiable, Sendable {
    let id: String
    var provider: RemoteLLMProvider
    var displayName: String
    var baseURL: String
    var model: String

    var detailText: String {
        provider.displayName
    }

    var hasModelConfiguration: Bool {
        !baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    static func custom(provider: RemoteLLMProvider = .custom) -> RemoteLLMModelProfile {
        RemoteLLMModelProfile(
            id: "custom:\(UUID().uuidString)",
            provider: provider,
            displayName: provider == .custom ? L10n.text(en: "Custom Remote Model", zh: "自定义远端模型") : provider.displayName,
            baseURL: provider.defaultBaseURL,
            model: provider.defaultModel
        )
    }
}

enum CorrectionSettingsStore {
    private enum Key {
        static let backend = "correction.backend"
    }

    private static var defaults: UserDefaults {
        UserDefaults.standard
    }

    static var backend: CorrectionBackend {
        get {
            let envValue = ProcessInfo.processInfo.environment["DOUVO_CORRECTION_BACKEND"]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .lowercased()
            if let envValue, let backend = CorrectionBackend(rawValue: envValue) {
                return backend
            }
            let value = defaults.string(forKey: Key.backend)
            return CorrectionBackend(rawValue: value ?? "") ?? .local
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.backend)
        }
    }

    static var postProcessingEnabled: Bool {
        get { LocalLLMSettingsStore.postProcessingEnabled }
        set { LocalLLMSettingsStore.postProcessingEnabled = newValue }
    }

    static var canEnablePostProcessing: Bool {
        switch backend {
        case .local:
            LocalLLMSettingsStore.canEnablePostProcessing
        case .remote:
            RemoteLLMSettingsStore.selectedProfile?.hasModelConfiguration == true
        }
    }
}

enum RemoteLLMSettingsStore {
    private enum Key {
        static let profiles = "remoteLLM.profiles.v3"
        static let selectedProfileID = "remoteLLM.selectedProfileID.v3"
        static let timeoutSeconds = "remoteLLM.timeoutSeconds"
        static let temperature = "remoteLLM.temperature"
    }

    private static var defaults: UserDefaults {
        UserDefaults.standard
    }

    private final class ProfilesCache: @unchecked Sendable {
        private let lock = NSLock()
        private var hasCachedValue = false
        private var cachedData: Data?
        private var cachedProfiles: [RemoteLLMModelProfile] = []
        private var decodeCount = 0

        func profiles(from data: Data?) -> [RemoteLLMModelProfile] {
            lock.lock()
            if hasCachedValue, cachedData == data {
                let result = cachedProfiles
                lock.unlock()
                return result
            }
            lock.unlock()

            let decoded: [RemoteLLMModelProfile]
            if let data,
               let parsed = try? JSONDecoder().decode([RemoteLLMModelProfile].self, from: data),
               !parsed.isEmpty {
                decoded = parsed
            } else {
                decoded = []
            }

            lock.lock()
            hasCachedValue = true
            cachedData = data
            cachedProfiles = decoded
            decodeCount += 1
            lock.unlock()
            return decoded
        }

        func update(profiles: [RemoteLLMModelProfile], data: Data?) {
            lock.lock()
            hasCachedValue = true
            cachedData = data
            cachedProfiles = profiles
            lock.unlock()
        }

        var debugDecodeCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return decodeCount
        }
    }

    private static let profilesCache = ProfilesCache()

    static var debugProfilesDecodeCount: Int {
        profilesCache.debugDecodeCount
    }

    static var profiles: [RemoteLLMModelProfile] {
        get {
            profilesCache.profiles(from: defaults.data(forKey: Key.profiles))
        }
        set {
            guard let data = try? JSONEncoder().encode(newValue) else { return }
            defaults.set(data, forKey: Key.profiles)
            profilesCache.update(profiles: newValue, data: data)
            guard !newValue.isEmpty else {
                defaults.removeObject(forKey: Key.selectedProfileID)
                return
            }
            let selectedID = defaults.string(forKey: Key.selectedProfileID)
            if selectedID == nil || !newValue.contains(where: { $0.id == selectedID }) {
                defaults.set(newValue[0].id, forKey: Key.selectedProfileID)
            }
        }
    }

    static var selectedProfileID: String? {
        get {
            let currentProfiles = profiles
            if let value = defaults.string(forKey: Key.selectedProfileID),
               currentProfiles.contains(where: { $0.id == value }) {
                return value
            }
            return currentProfiles.first?.id
        }
        set {
            if let newValue {
                defaults.set(newValue, forKey: Key.selectedProfileID)
            } else {
                defaults.removeObject(forKey: Key.selectedProfileID)
            }
        }
    }

    static var selectedProfile: RemoteLLMModelProfile? {
        get {
            let currentProfiles = profiles
            guard !currentProfiles.isEmpty else { return nil }
            if let storedID = defaults.string(forKey: Key.selectedProfileID),
               let matched = currentProfiles.first(where: { $0.id == storedID }) {
                return matched
            }
            return currentProfiles.first
        }
        set {
            guard let newValue else {
                selectedProfileID = nil
                return
            }
            upsertProfile(newValue)
            selectedProfileID = newValue.id
        }
    }

    static func upsertProfile(_ profile: RemoteLLMModelProfile) {
        var nextProfiles = profiles
        if let index = nextProfiles.firstIndex(where: { $0.id == profile.id }) {
            nextProfiles[index] = profile
        } else {
            nextProfiles.append(profile)
        }
        profiles = nextProfiles
    }

    static func removeProfile(_ profile: RemoteLLMModelProfile) {
        let remaining = profiles.filter { $0.id != profile.id }
        profiles = remaining
    }

    static var timeoutSeconds: TimeInterval {
        get {
            let value = defaults.double(forKey: Key.timeoutSeconds)
            return value > 0 ? value : 30
        }
        set {
            defaults.set(max(1, newValue), forKey: Key.timeoutSeconds)
        }
    }

    static var temperature: Double {
        get {
            if defaults.object(forKey: Key.temperature) == nil {
                return 0
            }
            return defaults.double(forKey: Key.temperature)
        }
        set {
            defaults.set(max(0, min(newValue, 2)), forKey: Key.temperature)
        }
    }

    static var currentConfiguration: RemoteLLMConfiguration {
        guard let profile = selectedProfile else {
            return RemoteLLMConfiguration(
                provider: .custom,
                baseURL: "",
                apiKey: "",
                model: "",
                timeoutSeconds: timeoutSeconds,
                temperature: temperature,
                reasoningMode: .disabled
            )
        }
        return RemoteLLMConfiguration(
            provider: profile.provider,
            baseURL: profile.baseURL,
            apiKey: RemoteLLMCredentialStore.shared.apiKey(profile: profile) ?? "",
            model: profile.model,
            timeoutSeconds: timeoutSeconds,
            temperature: temperature,
            reasoningMode: .disabled
        )
    }
}

final class RemoteLLMCredentialStore: @unchecked Sendable {
    static let shared = RemoteLLMCredentialStore()

    typealias KeychainReadHandler = @Sendable (RemoteLLMModelProfile) -> String?
    typealias KeychainWriteHandler = @Sendable (String, RemoteLLMModelProfile) throws -> Void

    private let service = "top.douvo.remote-llm"
    private let lock = NSLock()
    private var cache: [String: String?] = [:]
    private let readFromKeychain: KeychainReadHandler
    private let writeToKeychain: KeychainWriteHandler

    init(
        readFromKeychain: KeychainReadHandler? = nil,
        writeToKeychain: KeychainWriteHandler? = nil
    ) {
        let service = self.service
        self.readFromKeychain = readFromKeychain ?? { profile in
            var query = Self.baseQuery(service: service, profile: profile)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var output: AnyObject?
            let status = SecItemCopyMatching(query as CFDictionary, &output)
            guard status == errSecSuccess,
                  let data = output as? Data,
                  let value = String(data: data, encoding: .utf8)
            else {
                return nil
            }
            return value
        }
        self.writeToKeychain = writeToKeychain ?? { trimmed, profile in
            let query = Self.baseQuery(service: service, profile: profile)
            if trimmed.isEmpty {
                SecItemDelete(query as CFDictionary)
                return
            }

            let data = Data(trimmed.utf8)
            let update: [String: Any] = [kSecValueData as String: data]
            let status = SecItemUpdate(query as CFDictionary, update as CFDictionary)
            if status == errSecItemNotFound {
                var add = query
                add[kSecValueData as String] = data
                add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
                let addStatus = SecItemAdd(add as CFDictionary, nil)
                guard addStatus == errSecSuccess else {
                    throw KeychainCredentialError.status(addStatus)
                }
            } else if status != errSecSuccess {
                throw KeychainCredentialError.status(status)
            }
        }
    }

    func apiKey(profile: RemoteLLMModelProfile) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[profile.id] {
            return cached
        }
        let value = readFromKeychain(profile)
        cache[profile.id] = value
        return value
    }

    func setAPIKey(_ value: String, profile: RemoteLLMModelProfile) throws {
        lock.lock()
        defer { lock.unlock() }

        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        try writeToKeychain(trimmed, profile)
        cache[profile.id] = trimmed.isEmpty ? nil : trimmed
    }

    func clearCache(profileID: String? = nil) {
        lock.lock()
        defer { lock.unlock() }
        if let profileID {
            cache.removeValue(forKey: profileID)
        } else {
            cache.removeAll()
        }
    }

    private static func baseQuery(service: String, profile: RemoteLLMModelProfile) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "api-key.\(profile.id).v1"
        ]
    }
}

enum KeychainCredentialError: LocalizedError {
    case status(OSStatus)

    var errorDescription: String? {
        switch self {
        case .status(let status):
            "Keychain error \(status)"
        }
    }
}

actor CorrectionPostProcessor {
    static let shared = CorrectionPostProcessor()

    private static let fastPathMaxChars = 6
    private static let fastPathTrailingPunctuation = Set<Character>("。！？.!?")
    private static let fastPathCleanUtterances: Set<String> = [
        // Chinese short acknowledgments & greetings
        "好的", "好", "行", "可以", "收到", "明白", "知道了", "没问题",
        "谢谢", "谢谢你", "感谢", "不客气", "没关系", "你好", "您好",
        "再见", "拜拜", "晚安", "早安", "对", "对的", "是的", "没错",
        "太好了", "辛苦了", "麻烦了", "好的谢谢", "明白谢谢", "收到谢谢",
        // English short acknowledgments & greetings (lowercased)
        "ok", "okay", "yes", "no", "sure", "done", "thanks", "hi", "hello", "bye", "great", "got it"
    ]

    func prewarmForRecording(
        promptConfiguration: LocalLLMPromptConfiguration? = nil
    ) async {
        guard LocalLLMPostProcessor.isCorrectionEnabled else { return }
        switch CorrectionSettingsStore.backend {
        case .local:
            await LocalLLMPostProcessor.shared.prewarmSystemPrefixIfLoaded(
                promptConfiguration: promptConfiguration
            )
        case .remote:
            await RemoteLLMPostProcessor.shared.prewarmConnection(
                configuration: RemoteLLMSettingsStore.currentConfiguration
            )
        }
    }

    func prewarmForRecording(
        isMultiRoute: Bool,
        selectionEditTarget: String? = nil,
        translationLanguage: String = "",
        contextSnapshot: DictationContextSnapshot = .empty
    ) async {
        let promptConfiguration = LocalLLMPromptConfiguration.fromSettings(
            contextSnapshot: contextSnapshot,
            selectedText: selectionEditTarget ?? "",
            translationLanguage: translationLanguage,
            isMultiRoute: isMultiRoute
        )
        await prewarmForRecording(promptConfiguration: promptConfiguration)
    }

    nonisolated func makeIncrementalTurnClient() -> (any IncrementalRevisionTurnClient)? {
        guard LocalLLMPostProcessor.isCorrectionEnabled else { return nil }
        switch CorrectionSettingsStore.backend {
        case .local:
            let model = LocalLLMPostProcessor.configuredModel
            guard !model.isS1Mini, model.isDownloaded else { return nil }
            return LocalMLXIncrementalTurnClient(model: model)
        case .remote:
            let configuration = RemoteLLMSettingsStore.currentConfiguration
            guard configuration.isConfigured else { return nil }
            return RemoteLLMIncrementalTurnClient(configuration: configuration)
        }
    }

    /// Conservative deterministic fast-path for trivial, unambiguous short utterances
    /// (e.g. "好的", "OK", "谢谢") when no style rewrite, translation, selection edit,
    /// multi-route merge, custom system prompt, or vocabulary match applies.
    static func deterministicFastPathText(
        for rawText: String,
        promptConfiguration: LocalLLMPromptConfiguration,
        fallbackText: String? = nil
    ) -> String? {
        guard promptConfiguration.outputStyle == .original else { return nil }
        guard promptConfiguration.translationLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        guard promptConfiguration.selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        guard promptConfiguration.systemPromptTemplate == LocalLLMSettingsStore.defaultSystemPrompt else {
            return nil
        }
        if let fallbackText, fallbackText != rawText {
            return nil
        }

        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.count <= fastPathMaxChars,
              !trimmed.contains("\n"),
              !trimmed.contains("\r")
        else {
            return nil
        }

        var core = trimmed
        var trailingPunctuationCount = 0
        while let last = core.last, fastPathTrailingPunctuation.contains(last) {
            core.removeLast()
            trailingPunctuationCount += 1
        }
        guard trailingPunctuationCount <= 1, !core.isEmpty else {
            return nil
        }

        let normalizedCore = core.lowercased()
        guard fastPathCleanUtterances.contains(normalizedCore) else {
            return nil
        }

        if !promptConfiguration.vocabulary.isEmpty {
            let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
                for: trimmed,
                vocabulary: promptConfiguration.vocabulary
            )
            guard candidates.isEmpty else { return nil }
        }

        return LocalLLMPostProcessor.applyCorrectionPunctuationStyle(
            to: trimmed,
            style: promptConfiguration.punctuationStyle
        )
    }

    func correctedTextWithTrace(
        for rawText: String,
        requiresEnabled: Bool,
        backend: CorrectionBackend? = nil,
        localModel: LocalLLMModel? = nil,
        promptConfiguration: LocalLLMPromptConfiguration? = nil,
        generationProfile: LocalLLMGenerationProfile? = nil,
        fallbackText: String? = nil
    ) async throws -> LocalLLMPostprocessResult {
        let selectedBackend = backend ?? CorrectionSettingsStore.backend
        let shouldRun = !requiresEnabled || LocalLLMPostProcessor.isCorrectionEnabled
        if shouldRun {
            let fastPathConfig = promptConfiguration ?? LocalLLMPromptConfiguration.fromSettings(contextSnapshot: .empty)
            if let fastText = Self.deterministicFastPathText(
                for: rawText,
                promptConfiguration: fastPathConfig,
                fallbackText: fallbackText
            ) {
                let input = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                let timings = [
                    TraceTiming(
                        name: "correction.fast_path",
                        milliseconds: 0,
                        metadata: ["reason": "trivial_clean_utterance"]
                    ),
                    TraceTiming(name: "correction.total", milliseconds: 0)
                ]
                let metadata: [String: String] = [
                    "backend": selectedBackend.rawValue,
                    "enabled": String(LocalLLMPostProcessor.isCorrectionEnabled),
                    "requires_enabled": String(requiresEnabled),
                    "fast_path": "true",
                    "reason": "trivial_clean_utterance",
                    "outcome": fastText == input ? "unchanged" : "corrected",
                    "input_chars": String(input.count),
                    "output_chars": String(fastText.count),
                    "punctuation_style": fastPathConfig.punctuationStyle.rawValue
                ]
                let debugInfo = LocalLLMPostprocessDebugInfo(
                    systemPrompt: nil,
                    userPrompt: nil,
                    rawResponse: nil,
                    cleanedResponse: fastText
                )
                return LocalLLMPostprocessResult(
                    text: fastText,
                    timings: timings,
                    metadata: metadata,
                    debugInfo: debugInfo
                )
            }
        }

        switch selectedBackend {
        case .local:
            return try await LocalLLMPostProcessor.shared.correctedTextWithTrace(
                for: rawText,
                model: localModel ?? LocalLLMPostProcessor.configuredModel,
                requiresEnabled: requiresEnabled,
                promptConfiguration: promptConfiguration,
                generationProfile: generationProfile,
                fallbackText: fallbackText
            )
        case .remote:
            return try await RemoteLLMPostProcessor.shared.correctedTextWithTrace(
                for: rawText,
                requiresEnabled: requiresEnabled,
                configuration: RemoteLLMSettingsStore.currentConfiguration,
                promptConfiguration: promptConfiguration,
                generationProfile: generationProfile,
                fallbackText: fallbackText
            )
        }
    }
}

actor RemoteLLMPostProcessor {
    static let shared = RemoteLLMPostProcessor()

    static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    static let defaultTTFTTimeoutSeconds: TimeInterval = 5.0
    static let defaultMaxRetries = 1
    private static let bodyPreviewLimit = 240
    private static let prewarmCooldownSeconds: TimeInterval = 30
    private static let prewarmTimeoutSeconds: TimeInterval = 3

    private var lastPrewarmByHost: [String: TimeInterval] = [:]

    func prewarmConnection(
        configuration: RemoteLLMConfiguration,
        session: URLSession = RemoteLLMPostProcessor.sharedSession,
        now: TimeInterval = ProcessInfo.processInfo.systemUptime
    ) async {
        guard configuration.isConfigured,
              let url = Self.prewarmURL(from: configuration.baseURL),
              let host = url.host?.lowercased(),
              !host.isEmpty
        else {
            return
        }

        if let lastTime = lastPrewarmByHost[host],
           now - lastTime < Self.prewarmCooldownSeconds {
            return
        }
        lastPrewarmByHost[host] = now

        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = Self.prewarmTimeoutSeconds
        request.cachePolicy = .reloadIgnoringLocalCacheData

        let started = Self.now()
        do {
            _ = try await session.data(for: request)
            AppLog.info("Remote LLM connection prewarmed host=\(host) ms=\(Self.milliseconds(since: started))")
        } catch {
            // Best-effort TCP/TLS warmup; failures are non-fatal.
            AppLog.info("Remote LLM connection prewarm finished host=\(host) ms=\(Self.milliseconds(since: started))")
        }
    }

    static func prewarmURL(from baseURL: String) -> URL? {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = url.host,
              !host.isEmpty
        else {
            return nil
        }
        return url
    }

    func validate(configuration: RemoteLLMConfiguration) async throws -> String {
        guard configuration.isConfigured else {
            throw RemoteLLMError.invalidConfiguration("Base URL, Model, and API Key are required.")
        }

        return try await sendChatCompletion(
            instructions: "You validate a text correction model connection. Reply with only OK.",
            userPrompt: "OK",
            configuration: configuration,
            generationProfile: LocalLLMGenerationProfile(
                reasoningMode: configuration.reasoningMode,
                maxTokens: 8
            )
        )
    }

    func completeRaw(
        instructions: String,
        userPrompt: String,
        configuration: RemoteLLMConfiguration? = nil,
        maxTokens: Int = 1024
    ) async throws -> String {
        let resolved = configuration ?? RemoteLLMSettingsStore.currentConfiguration
        guard resolved.isConfigured else {
            throw RemoteLLMError.notConfigured
        }

        return try await sendMultiTurnChatCompletion(
            messages: [
                ["role": "system", "content": instructions],
                ["role": "user", "content": userPrompt]
            ],
            configuration: resolved,
            generationProfile: LocalLLMGenerationProfile(
                reasoningMode: .disabled,
                maxTokens: maxTokens
            ),
            ttftTimeoutSeconds: min(resolved.timeoutSeconds, 15.0)
        )
    }

    func prewarmForRecording(
        promptConfiguration: LocalLLMPromptConfiguration? = nil
    ) async {
        await CorrectionPostProcessor.shared.prewarmForRecording(
            promptConfiguration: promptConfiguration
        )
    }

    nonisolated func makeIncrementalTurnClient() -> (any IncrementalRevisionTurnClient)? {
        CorrectionPostProcessor.shared.makeIncrementalTurnClient()
    }

    func correctedTextWithTrace(
        for rawText: String,
        requiresEnabled: Bool,
        configuration: RemoteLLMConfiguration,
        promptConfiguration: LocalLLMPromptConfiguration? = nil,
        generationProfile: LocalLLMGenerationProfile? = nil,
        savePromptSnapshot: Bool = true,
        fallbackText: String? = nil
    ) async throws -> LocalLLMPostprocessResult {
        let totalStart = Self.now()
        let prepareStart = Self.now()
        var timings: [TraceTiming] = []
        var metadata: [String: String] = [:]
        var debugInfo = LocalLLMPostprocessDebugInfo(
            systemPrompt: nil,
            userPrompt: nil,
            rawResponse: nil,
            cleanedResponse: nil
        )

        let input = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackRawText = fallbackText ?? rawText
        let promptConfiguration = promptConfiguration ?? .current
        let generationProfile = generationProfile ?? .currentCorrection(for: input)
        let settingsEnabled = LocalLLMPostProcessor.isCorrectionEnabled
        let shouldRun = !requiresEnabled || settingsEnabled
        let punctuationStyle = promptConfiguration.punctuationStyle

        metadata["backend"] = "remote"
        metadata["enabled"] = String(settingsEnabled)
        metadata["requires_enabled"] = String(requiresEnabled)
        metadata["input_chars"] = String(input.count)
        metadata["provider"] = configuration.provider.rawValue
        metadata["provider_display_name"] = configuration.provider.displayName
        metadata["model"] = configuration.model
        metadata["base_url_host"] = Self.hostDescription(configuration.baseURL)
        metadata["punctuation_style"] = punctuationStyle.rawValue
        metadata["remove_filler_words"] = String(promptConfiguration.removeFillerWords)
        metadata["soften_emotional_language"] = String(promptConfiguration.softenEmotionalLanguage)
        metadata["output_style"] = promptConfiguration.outputStyle.rawValue
        metadata["output_style_strength"] = promptConfiguration.outputStyleStrength.rawValue
        metadata["translation_language"] = promptConfiguration.translationLanguage
        metadata["reasoning_mode"] = generationProfile.reasoningMode.rawValue
        metadata["model_enable_thinking"] = String(generationProfile.reasoningMode.modelEnableThinking)

        guard !input.isEmpty else {
            timings.append(TraceTiming(
                name: "correction.prepare",
                milliseconds: Self.milliseconds(since: prepareStart),
                metadata: ["reason": "empty_input"]
            ))
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            metadata["outcome"] = "skipped"
            metadata["reason"] = "empty_input"
            return LocalLLMPostprocessResult(text: fallbackRawText, timings: timings, metadata: metadata, debugInfo: debugInfo)
        }

        guard shouldRun else {
            let normalized = LocalLLMPostProcessor.applyExplicitAliasNormalizations(
                to: fallbackRawText,
                vocabulary: promptConfiguration.vocabulary
            )
            let finalText = LocalLLMPostProcessor.applyCorrectionPunctuationStyle(
                to: normalized,
                style: punctuationStyle
            )
            timings.append(TraceTiming(
                name: "correction.prepare",
                milliseconds: Self.milliseconds(since: prepareStart),
                metadata: ["reason": "disabled"]
            ))
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            metadata["outcome"] = "skipped"
            metadata["reason"] = "disabled"
            metadata["output_chars"] = String(finalText.count)
            return LocalLLMPostprocessResult(text: finalText, timings: timings, metadata: metadata, debugInfo: debugInfo)
        }

        guard configuration.isConfigured else {
            let finalText = LocalLLMPostProcessor.fallbackCorrectionText(
                for: fallbackRawText,
                vocabulary: promptConfiguration.vocabulary,
                punctuationStyle: punctuationStyle
            )
            timings.append(TraceTiming(
                name: "correction.prepare",
                milliseconds: Self.milliseconds(since: prepareStart),
                metadata: ["reason": "missing_credentials"]
            ))
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            metadata["outcome"] = "skipped"
            metadata["reason"] = "missing_credentials"
            metadata["output_chars"] = String(finalText.count)
            return LocalLLMPostprocessResult(text: finalText, timings: timings, metadata: metadata, debugInfo: debugInfo)
        }

        timings.append(TraceTiming(name: "correction.prepare", milliseconds: Self.milliseconds(since: prepareStart)))

        var precomputedSafeCandidates: [LocalLLMPostProcessor.VocabularyCandidate]?
        do {
            let promptStart = Self.now()
            let promptBundle = LocalLLMPostProcessor.buildCorrectionPrompts(
                for: input,
                configuration: promptConfiguration
            )
            let instructions = promptBundle.instructions
            let userPrompt = promptBundle.userPrompt
            precomputedSafeCandidates = promptBundle.safeCandidates
            debugInfo = LocalLLMPostprocessDebugInfo(
                systemPrompt: instructions,
                userPrompt: userPrompt,
                rawResponse: nil,
                cleanedResponse: nil
            )
            if savePromptSnapshot {
                if let snapshotURL = await PromptSnapshotStore.shared.saveIfChanged(
                    systemPrompt: instructions,
                    userPrompt: userPrompt
                ) {
                    metadata["prompt_snapshot_path"] = snapshotURL.path
                }
            }
            timings.append(TraceTiming(
                name: "correction.build_prompt",
                milliseconds: Self.milliseconds(since: promptStart),
                metadata: [
                    "instructions_chars": String(instructions.count),
                    "prompt_chars": String(userPrompt.count),
                    "vocabulary_chars": String(promptConfiguration.vocabulary.count),
                    "max_tokens": generationProfile.maxTokens.map(String.init) ?? "unlimited"
                ]
            ))

            AppLog.info("Remote LLM postprocess start provider=\(configuration.provider.rawValue) model=\(configuration.model) inputChars=\(input.count)")
            let generateStart = Self.now()
            let validationOriginal = fallbackRawText.count > input.count ? fallbackRawText : input
            let response = try await sendChatCompletion(
                instructions: instructions,
                userPrompt: userPrompt,
                configuration: configuration,
                generationProfile: generationProfile,
                expectedOriginalLength: validationOriginal.count
            )
            debugInfo = LocalLLMPostprocessDebugInfo(
                systemPrompt: instructions,
                userPrompt: userPrompt,
                rawResponse: response,
                cleanedResponse: nil
            )
            timings.append(TraceTiming(
                name: "correction.generate",
                milliseconds: Self.milliseconds(since: generateStart),
                metadata: ["response_chars": String(response.count)]
            ))

            let cleanStart = Self.now()
            let cleaned = LocalLLMPostProcessor.cleanCorrectionResponse(response)
            debugInfo = LocalLLMPostprocessDebugInfo(
                systemPrompt: instructions,
                userPrompt: userPrompt,
                rawResponse: response,
                cleanedResponse: cleaned
            )
            guard LocalLLMPostProcessor.isUsableCorrection(
                cleaned,
                original: validationOriginal,
                recentDictationContext: promptConfiguration.recentDictationContext,
                environmentContext: promptConfiguration.environmentContext,
                selectedText: promptConfiguration.selectedText,
                translationLanguage: promptConfiguration.translationLanguage
            ) else {
                let finalText: String
                if fallbackRawText == input, let cachedSafe = precomputedSafeCandidates {
                    let normalized = LocalLLMPostProcessor.applyVocabularyCandidates(cachedSafe, to: fallbackRawText)
                    finalText = LocalLLMPostProcessor.applyCorrectionPunctuationStyle(
                        to: normalized,
                        style: punctuationStyle
                    )
                } else {
                    finalText = LocalLLMPostProcessor.fallbackCorrectionText(
                        for: fallbackRawText,
                        vocabulary: promptConfiguration.vocabulary,
                        punctuationStyle: punctuationStyle
                    )
                }
                timings.append(TraceTiming(
                    name: "correction.clean_validate",
                    milliseconds: Self.milliseconds(since: cleanStart),
                    metadata: ["output_chars": String(cleaned.count), "accepted": "false"]
                ))
                timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
                metadata["outcome"] = "rejected"
                metadata["output_chars"] = String(finalText.count)
                AppLog.error("Remote LLM postprocess rejected outputChars=\(cleaned.count)")
                return LocalLLMPostprocessResult(text: finalText, timings: timings, metadata: metadata, debugInfo: debugInfo)
            }

            let vocabularyNormalized: String
            if cleaned == input, let cachedSafe = precomputedSafeCandidates {
                vocabularyNormalized = LocalLLMPostProcessor.applyVocabularyCandidates(cachedSafe, to: cleaned)
            } else {
                vocabularyNormalized = LocalLLMPostProcessor.applyCorrectionVocabularyNormalizations(
                    to: cleaned,
                    vocabulary: promptConfiguration.vocabulary
                )
            }
            let finalText = LocalLLMPostProcessor.applyCorrectionPunctuationStyle(
                to: vocabularyNormalized,
                style: punctuationStyle
            )
            timings.append(TraceTiming(
                name: "correction.clean_validate",
                milliseconds: Self.milliseconds(since: cleanStart),
                metadata: ["output_chars": String(finalText.count), "accepted": "true"]
            ))
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            metadata["outcome"] = finalText == input ? "unchanged" : "corrected"
            metadata["output_chars"] = String(finalText.count)
            AppLog.info("Remote LLM postprocess done outputChars=\(finalText.count)")
            return LocalLLMPostprocessResult(text: finalText, timings: timings, metadata: metadata, debugInfo: debugInfo)
        } catch {
            let finalText: String
            if fallbackRawText == input, let cachedSafe = precomputedSafeCandidates {
                let normalized = LocalLLMPostProcessor.applyVocabularyCandidates(cachedSafe, to: fallbackRawText)
                finalText = LocalLLMPostProcessor.applyCorrectionPunctuationStyle(
                    to: normalized,
                    style: punctuationStyle
                )
            } else {
                finalText = LocalLLMPostProcessor.fallbackCorrectionText(
                    for: fallbackRawText,
                    vocabulary: promptConfiguration.vocabulary,
                    punctuationStyle: punctuationStyle
                )
            }
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            metadata["outcome"] = "failed"
            metadata["error"] = error.localizedDescription
            metadata["output_chars"] = String(finalText.count)
            metadata["deterministic_punctuation_applied"] = String(finalText != fallbackRawText)
            AppLog.error("Remote LLM postprocess failed; using deterministic fallback error=\(error.localizedDescription)")
            return LocalLLMPostprocessResult(text: finalText, timings: timings, metadata: metadata, debugInfo: debugInfo)
        }
    }

    private func sendChatCompletion(
        instructions: String,
        userPrompt: String,
        configuration: RemoteLLMConfiguration,
        generationProfile: LocalLLMGenerationProfile,
        expectedOriginalLength: Int? = nil
    ) async throws -> String {
        try await sendMultiTurnChatCompletion(
            messages: [
                ["role": "system", "content": instructions],
                ["role": "user", "content": userPrompt]
            ],
            configuration: configuration,
            generationProfile: generationProfile,
            expectedOriginalLength: expectedOriginalLength
        )
    }

    private final class StreamTimeoutGuard: @unchecked Sendable {
        private let lock = NSLock()
        private var didReceiveFirstToken = false
        private var didTimeout = false
        private var requestTask: Task<String, Error>?

        func bind(_ task: Task<String, Error>) {
            lock.lock()
            requestTask = task
            let alreadyTimedOut = didTimeout
            lock.unlock()
            if alreadyTimedOut {
                task.cancel()
            }
        }

        func markFirstToken() {
            lock.lock()
            didReceiveFirstToken = true
            lock.unlock()
        }

        func triggerTimeoutIfNeeded() {
            lock.lock()
            guard !didReceiveFirstToken else {
                lock.unlock()
                return
            }
            didTimeout = true
            let task = requestTask
            lock.unlock()
            task?.cancel()
        }

        var timedOut: Bool {
            lock.lock()
            defer { lock.unlock() }
            return didTimeout
        }
    }

    func sendMultiTurnChatCompletion(
        messages: [[String: String]],
        configuration: RemoteLLMConfiguration,
        generationProfile: LocalLLMGenerationProfile,
        session: URLSession = RemoteLLMPostProcessor.sharedSession,
        ttftTimeoutSeconds: TimeInterval = RemoteLLMPostProcessor.defaultTTFTTimeoutSeconds,
        expectedOriginalLength: Int? = nil,
        maxRetries: Int = RemoteLLMPostProcessor.defaultMaxRetries
    ) async throws -> String {
        let url = try Self.chatCompletionsURL(from: configuration.baseURL)
        let body = Self.chatBody(
            messages: messages,
            configuration: configuration,
            generationProfile: generationProfile,
            stream: true
        )
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = configuration.timeoutSeconds
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(configuration.apiKey)", forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])

        let effectiveTTFT = max(0.05, min(ttftTimeoutSeconds, configuration.timeoutSeconds))
        let reasoningEnabled = configuration.reasoningMode.modelEnableThinking
        let totalAttempts = max(1, 1 + maxRetries)
        var lastError: Error?

        for attempt in 0..<totalAttempts {
            try Task.checkCancellation()
            do {
                return try await Self.executeStreamingAttempt(
                    request: request,
                    session: session,
                    ttftTimeoutSeconds: effectiveTTFT,
                    reasoningEnabled: reasoningEnabled,
                    expectedOriginalLength: expectedOriginalLength
                )
            } catch {
                lastError = error
                let isLastAttempt = attempt + 1 >= totalAttempts
                if isLastAttempt || !Self.shouldRetryError(error) || Task.isCancelled {
                    throw error
                }
                AppLog.info("Remote LLM retrying after transient error attempt=\(attempt + 1) error=\(error.localizedDescription)")
            }
        }

        throw lastError ?? RemoteLLMError.invalidResponse("unknown failure")
    }

    private static func executeStreamingAttempt(
        request: URLRequest,
        session: URLSession,
        ttftTimeoutSeconds: TimeInterval,
        reasoningEnabled: Bool,
        expectedOriginalLength: Int?
    ) async throws -> String {
        let timeoutGuard = StreamTimeoutGuard()
        let requestTask = Task<String, Error> {
            try await performStreamingRequest(
                request: request,
                session: session,
                timeoutGuard: timeoutGuard,
                reasoningEnabled: reasoningEnabled,
                expectedOriginalLength: expectedOriginalLength
            )
        }
        timeoutGuard.bind(requestTask)

        let timeoutNanoseconds = UInt64((ttftTimeoutSeconds * 1_000_000_000).rounded())
        let watchdog = Task<Void, Never> {
            do {
                try await Task.sleep(nanoseconds: timeoutNanoseconds)
            } catch {
                return
            }
            timeoutGuard.triggerTimeoutIfNeeded()
        }
        defer {
            watchdog.cancel()
        }

        return try await withTaskCancellationHandler {
            do {
                return try await requestTask.value
            } catch {
                if timeoutGuard.timedOut && !Task.isCancelled {
                    throw RemoteLLMError.ttftTimeout(ttftTimeoutSeconds)
                }
                throw error
            }
        } onCancel: {
            watchdog.cancel()
            requestTask.cancel()
        }
    }

    private static func performStreamingRequest(
        request: URLRequest,
        session: URLSession,
        timeoutGuard: StreamTimeoutGuard,
        reasoningEnabled: Bool,
        expectedOriginalLength: Int?
    ) async throws -> String {
        let (bytes, response) = try await session.bytes(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw RemoteLLMError.invalidResponse("missing HTTP response")
        }

        guard (200..<300).contains(httpResponse.statusCode) else {
            timeoutGuard.markFirstToken()
            var errorData = Data()
            let maxErrorBytes = 4_096
            for try await byte in bytes {
                if errorData.count < maxErrorBytes {
                    errorData.append(byte)
                } else {
                    break
                }
            }
            let bodyText = String(data: errorData, encoding: .utf8) ?? ""
            throw RemoteLLMError.httpStatus(
                httpResponse.statusCode,
                Self.preview(bodyText, limit: Self.bodyPreviewLimit)
            )
        }

        let contentType = httpResponse.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
        if contentType.contains("text/event-stream") {
            return try await consumeSSEStream(
                bytes: bytes,
                timeoutGuard: timeoutGuard,
                reasoningEnabled: reasoningEnabled,
                expectedOriginalLength: expectedOriginalLength
            )
        }

        var data = Data()
        for try await byte in bytes {
            if data.isEmpty {
                timeoutGuard.markFirstToken()
            }
            data.append(byte)
        }
        timeoutGuard.markFirstToken()

        if let content = try? Self.extractAssistantContent(from: data) {
            return content
        }
        if let rawText = String(data: data, encoding: .utf8),
           let sseContent = try parseSSEFallbackText(
               rawText,
               reasoningEnabled: reasoningEnabled,
               expectedOriginalLength: expectedOriginalLength
           ) {
            return sseContent
        }
        return try Self.extractAssistantContent(from: data)
    }

    private static func consumeSSEStream(
        bytes: URLSession.AsyncBytes,
        timeoutGuard: StreamTimeoutGuard,
        reasoningEnabled: Bool,
        expectedOriginalLength: Int?
    ) async throws -> String {
        var accumulated = ""
        var rawFallbackLines: [String] = []
        var sawSSEEvent = false

        for try await rawLine in bytes.lines {
            try Task.checkCancellation()
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if !sawSSEEvent {
                rawFallbackLines.append(line)
            }
            guard line.hasPrefix("data:") else { continue }
            sawSSEEvent = true

            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" {
                timeoutGuard.markFirstToken()
                break
            }
            guard !payload.isEmpty,
                  let payloadData = payload.data(using: .utf8),
                  let delta = extractSSEDelta(from: payloadData)
            else {
                continue
            }

            if delta.hasFinishReason {
                timeoutGuard.markFirstToken()
            }
            if let chunk = delta.content, !chunk.isEmpty {
                timeoutGuard.markFirstToken()
                accumulated += chunk
                if let abortReason = earlyAbortReason(
                    for: accumulated,
                    reasoningEnabled: reasoningEnabled,
                    expectedOriginalLength: expectedOriginalLength
                ) {
                    AppLog.info("Remote LLM stream early abort reason=\(abortReason) chars=\(accumulated.count)")
                    throw RemoteLLMError.earlyAborted(abortReason)
                }
            }
        }

        if sawSSEEvent {
            timeoutGuard.markFirstToken()
            return accumulated
        }

        // Graceful fallback if a server sent text/event-stream header with plain JSON body.
        let combined = rawFallbackLines.joined(separator: "\n")
        if let data = combined.data(using: .utf8) {
            timeoutGuard.markFirstToken()
            return try Self.extractAssistantContent(from: data)
        }
        throw RemoteLLMError.invalidResponse("empty SSE stream")
    }

    private static func parseSSEFallbackText(
        _ text: String,
        reasoningEnabled: Bool,
        expectedOriginalLength: Int?
    ) throws -> String? {
        var accumulated = ""
        var sawSSEEvent = false
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard line.hasPrefix("data:") else { continue }
            sawSSEEvent = true
            let payload = String(line.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            if payload == "[DONE]" { break }
            guard let payloadData = payload.data(using: .utf8),
                  let delta = extractSSEDelta(from: payloadData),
                  let chunk = delta.content,
                  !chunk.isEmpty
            else {
                continue
            }
            accumulated += chunk
            if let abortReason = earlyAbortReason(
                for: accumulated,
                reasoningEnabled: reasoningEnabled,
                expectedOriginalLength: expectedOriginalLength
            ) {
                throw RemoteLLMError.earlyAborted(abortReason)
            }
        }
        return sawSSEEvent ? accumulated : nil
    }

    private struct SSEDelta {
        let content: String?
        let hasFinishReason: Bool
    }

    private static func extractSSEDelta(from data: Data) -> SSEDelta? {
        guard let object = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let first = choices.first
        else {
            return nil
        }

        let finishReason = first["finish_reason"] as? String
        let hasFinishReason = finishReason != nil && !(finishReason?.isEmpty ?? true)
        if let delta = first["delta"] as? [String: Any] {
            return SSEDelta(content: delta["content"] as? String, hasFinishReason: hasFinishReason)
        }
        if let message = first["message"] as? [String: Any] {
            return SSEDelta(content: message["content"] as? String, hasFinishReason: hasFinishReason)
        }
        return SSEDelta(content: nil, hasFinishReason: hasFinishReason)
    }

    static func earlyAbortReason(
        for accumulated: String,
        reasoningEnabled: Bool,
        expectedOriginalLength: Int?
    ) -> String? {
        let maxAllowedLength = expectedOriginalLength.map { max($0 * 3, $0 + 120) + 32 } ?? 16_384
        if accumulated.count > maxAllowedLength {
            return "runaway_length"
        }

        if LocalLLMPostProcessor.hasBlockedStreamPrefix(accumulated) {
            return "blocked_prefix"
        }

        if !reasoningEnabled {
            let lowercased = accumulated.lowercased()
            if let thinkStart = lowercased.range(of: "<think>") {
                let afterThink = lowercased[thinkStart.upperBound...]
                if !afterThink.contains("</think>") {
                    let trimmedAfter = afterThink.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmedAfter.isEmpty && !"</think>".hasPrefix(trimmedAfter) {
                        return "unexpected_think_block"
                    }
                }
            }
        }

        return nil
    }

    private static func shouldRetryError(_ error: Error) -> Bool {
        if case RemoteLLMError.ttftTimeout = error {
            return true
        }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .timedOut,
                 .networkConnectionLost,
                 .cannotConnectToHost,
                 .cannotFindHost,
                 .dnsLookupFailed,
                 .notConnectedToInternet,
                 .secureConnectionFailed,
                 .cannotLoadFromNetwork:
                return true
            default:
                return false
            }
        }
        return false
    }

    static func chatBody(
        messages: [[String: String]],
        configuration: RemoteLLMConfiguration,
        generationProfile: LocalLLMGenerationProfile,
        stream: Bool = true
    ) -> [String: Any] {
        var body: [String: Any] = [
            "model": configuration.model,
            "stream": stream,
            "temperature": configuration.temperature,
            "messages": messages
        ]
        if let maxTokens = generationProfile.maxTokens {
            body["max_tokens"] = maxTokens
        }
        applyThinkingControl(to: &body, configuration: configuration)
        return body
    }

    private static func applyThinkingControl(
        to body: inout [String: Any],
        configuration: RemoteLLMConfiguration
    ) {
        let enabled = configuration.reasoningMode.modelEnableThinking
        switch configuration.provider {
        case .openai:
            if let effort = openAIReasoningEffort(model: configuration.model, enabled: enabled) {
                body["reasoning_effort"] = effort
            }
        case .deepseek, .ark:
            body["thinking"] = ["type": enabled ? "enabled" : "disabled"]
        case .siliconflow, .mimo, .cometapi, .alibabaCoding, .codingPlanX, .custom:
            body["enable_thinking"] = enabled
        case .openrouterFree:
            body["reasoning"] = [
                "effort": enabled ? "medium" : "none",
                "exclude": true
            ]
        }
    }

    private static func openAIReasoningEffort(model: String, enabled: Bool) -> String? {
        let normalized = model
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "openai/", with: "")
            .lowercased()
        if normalized.hasPrefix("gpt-5-pro") {
            return "high"
        }
        if normalized.hasPrefix("gpt-5") {
            return enabled ? "medium" : "minimal"
        }
        if normalized.hasPrefix("o1")
            || normalized.hasPrefix("o3")
            || normalized.hasPrefix("o4") {
            return enabled ? "medium" : "low"
        }
        return nil
    }

    private static func chatCompletionsURL(from baseURL: String) throws -> URL {
        let trimmed = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let value: String
        if trimmed.hasSuffix("/chat/completions") {
            value = trimmed
        } else {
            value = "\(trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/")))/chat/completions"
        }
        guard let url = URL(string: value) else {
            throw RemoteLLMError.invalidConfiguration("Invalid base URL")
        }
        return url
    }

    private static func extractAssistantContent(from data: Data) throws -> String {
        let value = try JSONSerialization.jsonObject(with: data, options: [])
        guard let object = value as? [String: Any],
              let choices = object["choices"] as? [[String: Any]],
              let first = choices.first,
              let message = first["message"] as? [String: Any],
              let content = message["content"] as? String
        else {
            throw RemoteLLMError.invalidResponse("missing choices[0].message.content")
        }
        return content
    }

    private static func hostDescription(_ baseURL: String) -> String {
        URL(string: baseURL.trimmingCharacters(in: .whitespacesAndNewlines))?.host ?? "unknown"
    }

    private static func preview(_ value: String, limit: Int) -> String {
        if value.count <= limit {
            return value
        }
        return String(value.prefix(limit))
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private static func milliseconds(since start: TimeInterval) -> Int {
        Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
    }
}

enum RemoteLLMError: LocalizedError {
    case notConfigured
    case invalidConfiguration(String)
    case invalidResponse(String)
    case httpStatus(Int, String)
    case ttftTimeout(TimeInterval)
    case earlyAborted(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured:
            L10n.text(
                en: "Remote LLM is not configured. Base URL, Model, and API Key are required.",
                zh: "尚未配置远端模型，请先填写 Base URL、模型名称与 API Key。"
            )
        case .invalidConfiguration(let message):
            message
        case .invalidResponse(let message):
            "Invalid response: \(message)"
        case .httpStatus(let status, let body):
            "Provider returned HTTP \(status): \(body)"
        case .ttftTimeout(let seconds):
            "Timed out waiting for first token after \(String(format: "%.1f", seconds))s"
        case .earlyAborted(let reason):
            "Stream aborted early: \(reason)"
        }
    }
}

actor RemoteLLMIncrementalTurnClient: IncrementalRevisionTurnClient {
    nonisolated let backendName: String
    nonisolated let modelName: String

    private let configuration: RemoteLLMConfiguration
    private let session: URLSession
    private var messages: [[String: String]] = []

    init(
        configuration: RemoteLLMConfiguration,
        session: URLSession = RemoteLLMPostProcessor.sharedSession
    ) {
        self.configuration = configuration
        self.session = session
        self.backendName = "remote:\(configuration.provider.rawValue)"
        self.modelName = configuration.model
    }

    func reviseTurn(
        chunk: String,
        isFirstTurn: Bool,
        instructions: String,
        userPrompt: String,
        generationProfile: LocalLLMGenerationProfile
    ) async throws -> String {
        var requestMessages = messages
        if requestMessages.isEmpty {
            requestMessages.append(["role": "system", "content": instructions])
        }
        requestMessages.append(["role": "user", "content": userPrompt])

        let rawResponse = try await RemoteLLMPostProcessor.shared.sendMultiTurnChatCompletion(
            messages: requestMessages,
            configuration: configuration,
            generationProfile: generationProfile,
            session: session,
            expectedOriginalLength: chunk.count
        )
        let cleaned = LocalLLMPostProcessor.cleanCorrectionResponse(rawResponse)
        guard LocalLLMPostProcessor.isUsableCorrection(cleaned, original: chunk) else {
            throw IncrementalRevisionError.turnValidationRejected
        }

        // Only append completed turns to conversation history so failed/rejected requests
        // never pollute subsequent turns.
        if messages.isEmpty {
            messages.append(["role": "system", "content": instructions])
        }
        messages.append(["role": "user", "content": userPrompt])
        messages.append(["role": "assistant", "content": cleaned])
        return cleaned
    }

    func release() async {
        messages.removeAll()
    }
}
