import Foundation
import HuggingFace
import MLX
import MLXHuggingFace
import MLXLLM
import MLXLMCommon
import Tokenizers

struct LocalLLMModel: Hashable, Identifiable, Sendable {
    enum PromptFormat: Hashable, Sendable {
        case douvo
        case s1Mini
        case spark2_5
    }

    enum Source: Hashable, Sendable {
        case huggingFace(repositoryID: String)
        case localDirectory(path: String)
    }

    let rawValue: String
    let displayName: String
    let detailText: String
    let downloadSizeText: String
    let source: Source
    let promptFormat: PromptFormat

    var id: String { rawValue }

    var isHuggingFaceModel: Bool {
        if case .huggingFace = source { return true }
        return false
    }

    var isLocalDirectoryModel: Bool {
        if case .localDirectory = source { return true }
        return false
    }

    var isS1Mini: Bool {
        promptFormat == .s1Mini
    }

    var isSpark2_5: Bool {
        promptFormat == .spark2_5
    }

    var repositoryID: String {
        switch source {
        case .huggingFace(let repositoryID):
            repositoryID
        case .localDirectory(let path):
            "local:\(path)"
        }
    }

    var configuration: ModelConfiguration {
        switch source {
        case .huggingFace(let repositoryID):
            ModelConfiguration(id: repositoryID)
        case .localDirectory(let path):
            ModelConfiguration(directory: URL(fileURLWithPath: path))
        }
    }

    var cacheURL: URL? {
        guard case .huggingFace(let repositoryID) = source else {
            return nil
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
            .appendingPathComponent("models--\(repositoryID.replacingOccurrences(of: "/", with: "--"))", isDirectory: true)
    }

    var isDownloaded: Bool {
        switch source {
        case .huggingFace:
            return isHuggingFaceModelDownloaded
        case .localDirectory(let path):
            return Self.isValidLocalModelDirectory(URL(fileURLWithPath: path))
        }
    }

    init?(
        rawValue: String
    ) {
        if let builtIn = Self.builtInCasesByRawValue[rawValue] {
            self = builtIn
            return
        }
        guard let model = LocalLLMSettingsStore.customModels.first(where: { $0.rawValue == rawValue }) else {
            return nil
        }
        self = model
    }

    static let light = builtIn(
        rawValue: "light",
        displayName: "Qwen3.5 0.8B 4bit",
        detailText: "Fastest · smallest",
        downloadSizeText: "622 MB",
        repositoryID: "mlx-community/Qwen3.5-0.8B-MLX-4bit"
    )
    static let qwen35EightBit08B = builtIn(
        rawValue: "qwen35EightBit08B",
        displayName: "Qwen3.5 0.8B 8bit",
        detailText: "Fast · sharper",
        downloadSizeText: "1.0 GB",
        repositoryID: "mlx-community/Qwen3.5-0.8B-8bit"
    )
    static let qwen35EightBit2B = builtIn(
        rawValue: "qwen35EightBit2B",
        displayName: "Qwen3.5 2B 8bit",
        detailText: "Balanced quality",
        downloadSizeText: "2.7 GB",
        repositoryID: "mlx-community/Qwen3.5-2B-8bit"
    )
    static let quality = builtIn(
        rawValue: "quality",
        displayName: "Qwen3.5 4B 4bit",
        detailText: "Best quality",
        downloadSizeText: "3.1 GB",
        repositoryID: "mlx-community/Qwen3.5-4B-MLX-4bit"
    )
    static let s1Mini = builtIn(
        rawValue: "s1Mini",
        displayName: "S1-mini by Superwhisper 4bit",
        detailText: "English · ASR cleanup",
        downloadSizeText: "335 MB",
        repositoryID: "mlx-community/S1-mini-MLX-4bit",
        promptFormat: .s1Mini
    )
    static let sparkX25OneSevenB = builtIn(
        rawValue: "sparkX25OneSevenB",
        displayName: "Spark-X2.5 1.7B",
        detailText: "Chinese · reasoning",
        downloadSizeText: "3.4 GB",
        repositoryID: "XHToken/Spark-X2.5-1.7B",
        promptFormat: .spark2_5
    )
    static let sparkX25FourB = builtIn(
        rawValue: "sparkX25FourB",
        displayName: "Spark-X2.5 4B",
        detailText: "Chinese · quality",
        downloadSizeText: "8.2 GB",
        repositoryID: "XHToken/Spark-X2.5-4B",
        promptFormat: .spark2_5
    )
    static var allCases: [LocalLLMModel] {
        let custom = LocalLLMSettingsStore.customModels
        if custom.isEmpty {
            return builtInCases
        }
        return builtInCases + custom
    }

    static func localDirectory(
        id: String,
        displayName: String,
        path: String
    ) -> LocalLLMModel {
        LocalLLMModel(
            rawValue: id,
            displayName: displayName,
            detailText: "Local MLX model",
            downloadSizeText: "Local Folder",
            source: .localDirectory(path: path),
            promptFormat: .douvo
        )
    }

    static func isValidLocalModelDirectory(_ url: URL) -> Bool {
        hasModelFiles(in: url)
    }

    static func hubRepoID(from repositoryID: String) -> Repo.ID? {
        let components = repositoryID.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        guard components.count == 2,
              !components[0].isEmpty,
              !components[1].isEmpty
        else {
            return nil
        }
        return Repo.ID(namespace: String(components[0]), name: String(components[1]))
    }

    static let downloadSnapshotFilePatterns = [
        "*.safetensors",
        "*.json",
        "*.jinja",
        "*.txt",
        "*.model",
        "tokenizer.model",
        "merges.txt",
        "vocab.txt"
    ]

    private init(
        rawValue: String,
        displayName: String,
        detailText: String,
        downloadSizeText: String,
        source: Source,
        promptFormat: PromptFormat
    ) {
        self.rawValue = rawValue
        self.displayName = displayName
        self.detailText = detailText
        self.downloadSizeText = downloadSizeText
        self.source = source
        self.promptFormat = promptFormat
    }

    private static func builtIn(
        rawValue: String,
        displayName: String,
        detailText: String,
        downloadSizeText: String,
        repositoryID: String,
        promptFormat: PromptFormat = .douvo
    ) -> LocalLLMModel {
        LocalLLMModel(
            rawValue: rawValue,
            displayName: displayName,
            detailText: detailText,
            downloadSizeText: downloadSizeText,
            source: .huggingFace(repositoryID: repositoryID),
            promptFormat: promptFormat
        )
    }

    private static let builtInCases: [LocalLLMModel] = [
        .light,
        .s1Mini,
        .sparkX25OneSevenB,
        .sparkX25FourB,
        .qwen35EightBit08B,
        .qwen35EightBit2B,
        .quality
    ]

    private static let builtInCasesByRawValue: [String: LocalLLMModel] = Dictionary(
        uniqueKeysWithValues: builtInCases.map { ($0.rawValue, $0) }
    )

    private var isHuggingFaceModelDownloaded: Bool {
        guard let cacheURL else { return false }
        let snapshotsURL = cacheURL.appendingPathComponent("snapshots", isDirectory: true)
        guard let snapshotURLs = try? FileManager.default.contentsOfDirectory(
            at: snapshotsURL,
            includingPropertiesForKeys: nil
        ) else {
            return false
        }

        return snapshotURLs.contains { snapshotURL in
            Self.hasModelFiles(in: snapshotURL)
        }
    }

    private static func hasModelFiles(in url: URL) -> Bool {
        let hasConfig = FileManager.default.fileExists(
            atPath: url.appendingPathComponent("config.json").path
        )
        let hasTokenizer = FileManager.default.fileExists(
            atPath: url.appendingPathComponent("tokenizer.json").path
        ) || FileManager.default.fileExists(
            atPath: url.appendingPathComponent("tokenizer_config.json").path
        )

        guard hasConfig, hasTokenizer else {
            return false
        }

        let hasWeights = (try? FileManager.default.contentsOfDirectory(
            at: url,
            includingPropertiesForKeys: nil
        ).contains { url in
            return url.pathExtension == "safetensors"
        }) ?? false

        return hasWeights
    }
}

struct LocalLLMPromptConfiguration: Sendable {
    let systemPromptTemplate: String
    let userPromptTemplate: String
    let vocabulary: String
    let punctuationStyle: PunctuationStyle
    let removeFillerWords: Bool
    let softenEmotionalLanguage: Bool
    let outputStyle: LocalLLMOutputStyle
    let outputStyleStrength: LocalLLMOutputStyleStrength
    let customOutputStyleInstruction: String
    let environmentContext: String
    let activeAppBundleID: String
    let userIdentity: String
    let selectedText: String
    let translationLanguage: String
    let recentDictationContext: String

    var outputStyleInstruction: String {
        outputStyle.instruction(
            strength: outputStyleStrength,
            customInstruction: customOutputStyleInstruction
        )
    }

    init(
        systemPromptTemplate: String,
        userPromptTemplate: String,
        vocabulary: String,
        punctuationStyle: PunctuationStyle,
        removeFillerWords: Bool,
        softenEmotionalLanguage: Bool,
        outputStyle: LocalLLMOutputStyle,
        outputStyleStrength: LocalLLMOutputStyleStrength,
        customOutputStyleInstruction: String,
        environmentContext: String,
        activeAppBundleID: String = "",
        userIdentity: String,
        selectedText: String,
        translationLanguage: String = "",
        recentDictationContext: String = ""
    ) {
        self.systemPromptTemplate = systemPromptTemplate
        self.userPromptTemplate = userPromptTemplate
        self.vocabulary = vocabulary
        self.punctuationStyle = punctuationStyle
        self.removeFillerWords = removeFillerWords
        self.softenEmotionalLanguage = softenEmotionalLanguage
        self.outputStyle = outputStyle
        self.outputStyleStrength = outputStyleStrength
        self.customOutputStyleInstruction = customOutputStyleInstruction
        self.environmentContext = environmentContext
        self.activeAppBundleID = activeAppBundleID
        self.userIdentity = userIdentity
        self.selectedText = selectedText
        self.translationLanguage = translationLanguage
        self.recentDictationContext = recentDictationContext
    }

    func withRecentDictationContext(_ ctx: String) -> LocalLLMPromptConfiguration {
        LocalLLMPromptConfiguration(
            systemPromptTemplate: systemPromptTemplate,
            userPromptTemplate: userPromptTemplate,
            vocabulary: vocabulary,
            punctuationStyle: punctuationStyle,
            removeFillerWords: removeFillerWords,
            softenEmotionalLanguage: softenEmotionalLanguage,
            outputStyle: outputStyle,
            outputStyleStrength: outputStyleStrength,
            customOutputStyleInstruction: customOutputStyleInstruction,
            environmentContext: environmentContext,
            activeAppBundleID: activeAppBundleID,
            userIdentity: userIdentity,
            selectedText: selectedText,
            translationLanguage: translationLanguage,
            recentDictationContext: ctx
        )
    }

    static let multiRouteSystemPromptAddition = """
    # 多路 ASR 合并
    - 本次输入包含多路 ASR 识别结果；请综合所有信号，合并成一个最终文本
    - 各路内容可能有重叠、漏字、错词或标点差异；优先保留共同语义
    - 用其他结果补足明显漏识别或错识别的片段
    - 不要重复输出同一内容
    - 不要输出“识别结果”“Web”“Android”“Bage Shuo”“叭哥说”“Chatterfly”等输入标签
    """

    static func fromSettings(
        contextSnapshot: DictationContextSnapshot,
        selectedText: String = "",
        translationLanguage: String = "",
        isMultiRoute: Bool = false
    ) -> LocalLLMPromptConfiguration {
        let baseSystemPrompt = LocalLLMSettingsStore.systemPrompt
        let systemPromptTemplate = isMultiRoute
            ? "\(baseSystemPrompt)\n\n\(multiRouteSystemPromptAddition)"
            : baseSystemPrompt
        let userPromptTemplate = isMultiRoute
            ? LocalLLMSettingsStore.dynamicContextUserPromptPrefix + """
            多路 ASR 输入：
            <transcript>
            {{original}}
            </transcript>

            只输出合并后的最终正文：
            """
            : LocalLLMSettingsStore.userPromptTemplate
        return LocalLLMPromptConfiguration(
            systemPromptTemplate: systemPromptTemplate,
            userPromptTemplate: userPromptTemplate,
            vocabulary: LocalLLMSettingsStore.effectiveVocabulary,
            punctuationStyle: LocalLLMSettingsStore.punctuationStyle,
            removeFillerWords: LocalLLMSettingsStore.removeFillerWords,
            softenEmotionalLanguage: LocalLLMSettingsStore.softenEmotionalLanguage,
            outputStyle: LocalLLMSettingsStore.outputStyle,
            outputStyleStrength: LocalLLMSettingsStore.outputStyleStrength,
            customOutputStyleInstruction: LocalLLMSettingsStore.customOutputStyleInstruction,
            environmentContext: contextSnapshot.environmentContext,
            activeAppBundleID: contextSnapshot.activeAppBundleID,
            userIdentity: LocalLLMSettingsStore.userIdentity,
            selectedText: selectedText,
            translationLanguage: translationLanguage,
            recentDictationContext: contextSnapshot.recentDictationContext
        )
    }

    static var current: LocalLLMPromptConfiguration {
        let environmentSnapshot = PromptEnvironmentContext.capture()
        return fromSettings(
            contextSnapshot: DictationContextSnapshot(
                environmentContext: environmentSnapshot.text,
                recentDictationContext: "",
                activeAppBundleID: environmentSnapshot.activeAppBundleID
            )
        )
    }
}

enum LocalLLMReasoningMode: String, CaseIterable, Sendable {
    case disabled
    case enabled

    var modelEnableThinking: Bool {
        self == .enabled
    }
}

struct LocalLLMGenerationProfile: Sendable {
    let reasoningMode: LocalLLMReasoningMode
    let maxTokens: Int?

    static var currentCorrection: LocalLLMGenerationProfile {
        currentCorrection(for: "")
    }

    static func currentCorrection(for text: String) -> LocalLLMGenerationProfile {
        asrCorrection(reasoningMode: .disabled, estimatedInputCharacters: text.count)
    }

    static func asrCorrection(reasoningMode: LocalLLMReasoningMode) -> LocalLLMGenerationProfile {
        asrCorrection(reasoningMode: reasoningMode, estimatedInputCharacters: 0)
    }

    static func asrCorrection(
        reasoningMode: LocalLLMReasoningMode,
        estimatedInputCharacters: Int
    ) -> LocalLLMGenerationProfile {
        LocalLLMGenerationProfile(
            reasoningMode: reasoningMode,
            maxTokens: correctionMaxTokens(
                estimatedInputCharacters: estimatedInputCharacters,
                minimum: reasoningMode == .enabled ? 1536 : 256
            )
        )
    }

    static func promptLab(reasoningMode: LocalLLMReasoningMode) -> LocalLLMGenerationProfile {
        asrCorrection(reasoningMode: reasoningMode)
    }

    static func promptLab(
        reasoningMode: LocalLLMReasoningMode,
        maxTokens: Int?
    ) -> LocalLLMGenerationProfile {
        guard let maxTokens else {
            return promptLab(reasoningMode: reasoningMode)
        }
        return LocalLLMGenerationProfile(
            reasoningMode: reasoningMode,
            maxTokens: maxTokens > 0 ? maxTokens : nil
        )
    }

    var additionalContext: [String: any Sendable] {
        ["enable_thinking": reasoningMode.modelEnableThinking]
    }

    private static func correctionMaxTokens(
        estimatedInputCharacters: Int,
        minimum: Int
    ) -> Int {
        let scaledTokens = max(minimum, Int((Double(estimatedInputCharacters) * 1.5).rounded()))
        return min(scaledTokens, 4096)
    }
}

struct LocalLLMPrefixCacheKey: Hashable, Sendable {
    let model: LocalLLMModel
    let instructions: String
    let enableThinking: Bool
}

enum LocalLLMPrefixCacheStatus: String, Sendable {
    case hit
    case miss
    case fallback
}

struct LocalLLMPrefixLRUCache<Key: Hashable, Value> {
    private var entries: [(key: Key, value: Value)] = []
    let capacity: Int

    init(capacity: Int = 4) {
        self.capacity = max(1, capacity)
    }

    var count: Int { entries.count }

    var keys: [Key] { entries.map(\.key) }

    mutating func get(_ key: Key) -> Value? {
        guard let index = entries.firstIndex(where: { $0.key == key }) else {
            return nil
        }
        let entry = entries.remove(at: index)
        entries.append(entry)
        return entry.value
    }

    func contains(_ key: Key) -> Bool {
        entries.contains(where: { $0.key == key })
    }

    mutating func insert(_ value: Value, forKey key: Key) {
        if let index = entries.firstIndex(where: { $0.key == key }) {
            entries.remove(at: index)
        } else if entries.count >= capacity {
            entries.removeFirst(entries.count - capacity + 1)
        }
        entries.append((key: key, value: value))
    }

    @discardableResult
    mutating func removeAll(where shouldRemove: (Key) -> Bool) -> Int {
        let before = entries.count
        entries.removeAll(where: { shouldRemove($0.key) })
        return before - entries.count
    }

    mutating func removeAll() {
        entries.removeAll()
    }
}

enum LocalLLMCompletionError: LocalizedError, Sendable {
    case runtimeUnavailable(String)
    case modelNotDownloaded(String)

    var errorDescription: String? {
        switch self {
        case .runtimeUnavailable(let reason):
            L10n.text(en: "Local MLX runtime is unavailable: \(reason)", zh: "本地 MLX 运行时不可用：\(reason)")
        case .modelNotDownloaded(let name):
            L10n.text(en: "Local model is not downloaded: \(name)", zh: "本地模型尚未下载：\(name)")
        }
    }
}

actor LocalLLMPostProcessor {
    static let shared = LocalLLMPostProcessor()
    typealias ProgressHandler = @Sendable (Double) -> Void
    static let mlxCacheLimitBytes = 512 * 1024 * 1024
    static let systemPrefixCacheCapacity = 4
    static let defaultIdleCacheReclaimDelayNanoseconds: UInt64 = 90_000_000_000
    private enum State {
        case idle
        case loading(UUID, Task<ModelContainer, Error>)
        case loaded(ModelContainer)
    }

    private final class DeferredStateRelease: @unchecked Sendable {
        private var state: State?

        init(_ state: State?) {
            self.state = state
        }

        func release() {
            state = nil
        }
    }

    final class PrefixCacheBox: @unchecked Sendable {
        let caches: [KVCache]

        init(_ caches: [KVCache]) {
            self.caches = caches
        }
    }

    struct ClonedSystemPrefix: Sendable {
        let prefixTokens: [Int]
        let cacheBox: PrefixCacheBox
    }

    private struct CachedSystemPrefix {
        let key: LocalLLMPrefixCacheKey
        let prefixTokens: [Int]
        let cacheBox: PrefixCacheBox
    }

    private struct InFlightPrefixBuild {
        let id: UUID
        let task: Task<CachedSystemPrefix?, Error>
    }

    private struct GenerationOutput {
        let text: String
        let prefixCacheStatus: LocalLLMPrefixCacheStatus
        let prefixCacheTokens: Int
    }

    // Sentinels must start with distinct tokens so longestCommonTokenPrefix stops
    // strictly at the chat-template boundary before user content begins.
    static let prefixSentinelA = "ALPHA_SENTINEL_A"
    static let prefixSentinelB = "OMEGA_SENTINEL_B"

    private var states: [LocalLLMModel: State] = [:]
    private var systemPrefixCache = LocalLLMPrefixLRUCache<LocalLLMPrefixCacheKey, CachedSystemPrefix>(
        capacity: LocalLLMPostProcessor.systemPrefixCacheCapacity
    )
    private var inFlightPrefixBuilds: [LocalLLMPrefixCacheKey: InFlightPrefixBuild] = [:]
    private var idleReclaimTask: Task<Void, Never>?
    private var runtimeUnavailableReason: String?

    private init() {
        Memory.cacheLimit = min(Memory.cacheLimit, Self.mlxCacheLimitBytes)
        Self.logMLXMemory(reason: "configured")
    }

    func correctedText(
        for rawText: String,
        model: LocalLLMModel,
        requiresEnabled: Bool,
        promptConfiguration: LocalLLMPromptConfiguration? = nil,
        generationProfile: LocalLLMGenerationProfile? = nil
    ) async throws -> String {
        try await correctedTextWithTrace(
            for: rawText,
            model: model,
            requiresEnabled: requiresEnabled,
            promptConfiguration: promptConfiguration,
            generationProfile: generationProfile
        ).text
    }

    func correctedTextWithTrace(
        for rawText: String,
        model: LocalLLMModel,
        requiresEnabled: Bool,
        promptConfiguration: LocalLLMPromptConfiguration? = nil,
        generationProfile: LocalLLMGenerationProfile? = nil,
        savePromptSnapshot: Bool = true,
        fallbackText: String? = nil
    ) async throws -> LocalLLMPostprocessResult {
        let totalStart = Self.now()
        let prepareStart = Self.now()
        var timings: [TraceTiming] = []
        var traceMetadata: [String: String] = [:]
        var debugInfo = LocalLLMPostprocessDebugInfo(
            systemPrompt: nil,
            userPrompt: nil,
            rawResponse: nil,
            cleanedResponse: nil
        )

        let input = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let fallbackRawText = fallbackText ?? rawText
        let promptConfiguration = promptConfiguration ?? .current
        let generationProfile = Self.effectiveGenerationProfile(
            generationProfile ?? .currentCorrection(for: input),
            for: model
        )
        let settingsEnabled = Self.isEnabled
        let shouldRun = !requiresEnabled || settingsEnabled
        let punctuationStyle = promptConfiguration.punctuationStyle
        traceMetadata["enabled"] = String(settingsEnabled)
        traceMetadata["requires_enabled"] = String(requiresEnabled)
        traceMetadata["input_chars"] = String(input.count)
        traceMetadata["model"] = model.repositoryID
        traceMetadata["model_display_name"] = model.displayName
        traceMetadata["model_state_before"] = modelStateDescription(for: model)
        traceMetadata["punctuation_style"] = punctuationStyle.rawValue
        traceMetadata["remove_filler_words"] = String(promptConfiguration.removeFillerWords)
        traceMetadata["soften_emotional_language"] = String(promptConfiguration.softenEmotionalLanguage)
        traceMetadata["output_style"] = promptConfiguration.outputStyle.rawValue
        traceMetadata["output_style_strength"] = promptConfiguration.outputStyleStrength.rawValue
        traceMetadata["translation_language"] = promptConfiguration.translationLanguage
        traceMetadata["reasoning_mode"] = generationProfile.reasoningMode.rawValue
        traceMetadata["model_enable_thinking"] = String(generationProfile.reasoningMode.modelEnableThinking)

        guard !input.isEmpty else {
            timings.append(TraceTiming(
                name: "correction.prepare",
                milliseconds: Self.milliseconds(since: prepareStart),
                metadata: ["reason": "empty_input"]
            ))
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            traceMetadata["outcome"] = "skipped"
            traceMetadata["reason"] = "empty_input"
            return LocalLLMPostprocessResult(
                text: fallbackRawText,
                timings: timings,
                metadata: traceMetadata,
                debugInfo: debugInfo
            )
        }

        guard shouldRun else {
            let normalized = Self.applyExplicitAliasNormalizations(
                to: fallbackRawText,
                vocabulary: promptConfiguration.vocabulary
            )
            let finalText = Self.applyPunctuationStyle(to: normalized, style: punctuationStyle)
            timings.append(TraceTiming(
                name: "correction.prepare",
                milliseconds: Self.milliseconds(since: prepareStart),
                metadata: ["reason": "disabled"]
            ))
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            traceMetadata["outcome"] = "skipped"
            traceMetadata["reason"] = "disabled"
            traceMetadata["output_chars"] = String(finalText.count)
            traceMetadata["deterministic_punctuation_applied"] = String(finalText != fallbackRawText)
            return LocalLLMPostprocessResult(
                text: finalText,
                timings: timings,
                metadata: traceMetadata,
                debugInfo: debugInfo
            )
        }

        if let runtimeUnavailableReason {
            let finalText = Self.fallbackText(
                for: fallbackRawText,
                vocabulary: promptConfiguration.vocabulary,
                punctuationStyle: punctuationStyle
            )
            AppLog.error("Local LLM postprocess skipped; runtime unavailable reason=\(runtimeUnavailableReason)")
            timings.append(TraceTiming(
                name: "correction.prepare",
                milliseconds: Self.milliseconds(since: prepareStart),
                metadata: ["reason": "runtime_unavailable"]
            ))
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            traceMetadata["outcome"] = "skipped"
            traceMetadata["reason"] = "runtime_unavailable"
            traceMetadata["output_chars"] = String(finalText.count)
            traceMetadata["deterministic_punctuation_applied"] = String(finalText != fallbackRawText)
            return LocalLLMPostprocessResult(
                text: finalText,
                timings: timings,
                metadata: traceMetadata,
                debugInfo: debugInfo
            )
        }

        let isDownloaded: Bool
        if case .loaded = states[model] {
            isDownloaded = true
        } else {
            isDownloaded = model.isDownloaded
        }
        traceMetadata["model_downloaded"] = String(isDownloaded)
        timings.append(TraceTiming(name: "correction.prepare", milliseconds: Self.milliseconds(since: prepareStart)))

        guard isDownloaded else {
            let finalText = Self.fallbackText(
                for: fallbackRawText,
                vocabulary: promptConfiguration.vocabulary,
                punctuationStyle: punctuationStyle
            )
            AppLog.error("Local LLM postprocess skipped; model not downloaded model=\(model.repositoryID)")
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            traceMetadata["outcome"] = "skipped"
            traceMetadata["reason"] = "model_not_downloaded"
            traceMetadata["output_chars"] = String(finalText.count)
            traceMetadata["deterministic_punctuation_applied"] = String(finalText != fallbackRawText)
            return LocalLLMPostprocessResult(
                text: finalText,
                timings: timings,
                metadata: traceMetadata,
                debugInfo: debugInfo
            )
        }

        var precomputedSafeCandidates: [VocabularyCandidate]?
        do {
            let loadStart = Self.now()
            let container = try await modelContainer(for: model)
            timings.append(TraceTiming(
                name: "correction.load_model",
                milliseconds: Self.milliseconds(since: loadStart),
                metadata: ["model_state_before": traceMetadata["model_state_before"] ?? "unknown"]
            ))

            let promptStart = Self.now()
            let promptBundle = Self.buildCorrectionPrompts(
                for: input,
                configuration: promptConfiguration,
                model: model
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
                    traceMetadata["prompt_snapshot_path"] = snapshotURL.path
                }
            }
            timings.append(TraceTiming(
                name: "correction.build_prompt",
                milliseconds: Self.milliseconds(since: promptStart),
                metadata: [
                    "instructions_chars": String(instructions.count),
                    "prompt_chars": String(userPrompt.count),
                    "vocabulary_chars": String(promptConfiguration.vocabulary.count),
                    "punctuation_style": punctuationStyle.rawValue,
                    "remove_filler_words": String(promptConfiguration.removeFillerWords),
                    "soften_emotional_language": String(promptConfiguration.softenEmotionalLanguage),
                    "output_style": promptConfiguration.outputStyle.rawValue,
                    "output_style_strength": promptConfiguration.outputStyleStrength.rawValue,
                    "translation_language": promptConfiguration.translationLanguage,
                    "reasoning_mode": generationProfile.reasoningMode.rawValue,
                    "model_enable_thinking": String(generationProfile.reasoningMode.modelEnableThinking),
                    "max_tokens": generationProfile.maxTokens.map(String.init) ?? "unlimited"
                ]
            ))

            AppLog.info("Local LLM postprocess start model=\(model.repositoryID) inputChars=\(input.count)")
            cancelIdleMLXCacheReclaim()
            let generateStart = Self.now()
            Self.logMLXMemory(reason: "generation_start")
            let generationOutput: GenerationOutput
            do {
                generationOutput = try await generateResponse(
                    model: model,
                    container: container,
                    instructions: instructions,
                    userPrompt: userPrompt,
                    generationProfile: generationProfile
                )
            } catch {
                Self.reclaimMLXCache(reason: "generation_failed")
                throw error
            }
            let response = generationOutput.text
            traceMetadata["prefix_cache"] = generationOutput.prefixCacheStatus.rawValue
            traceMetadata["prefix_cache_tokens"] = String(generationOutput.prefixCacheTokens)
            scheduleIdleMLXCacheReclaim()
            debugInfo = LocalLLMPostprocessDebugInfo(
                systemPrompt: instructions,
                userPrompt: userPrompt,
                rawResponse: response,
                cleanedResponse: nil
            )
            timings.append(TraceTiming(
                name: "correction.generate",
                milliseconds: Self.milliseconds(since: generateStart),
                metadata: [
                    "response_chars": String(response.count),
                    "prefix_cache": generationOutput.prefixCacheStatus.rawValue,
                    "prefix_cache_tokens": String(generationOutput.prefixCacheTokens)
                ]
            ))

            let cleanStart = Self.now()
            let cleaned = Self.cleanResponse(response)
            debugInfo = LocalLLMPostprocessDebugInfo(
                systemPrompt: instructions,
                userPrompt: userPrompt,
                rawResponse: response,
                cleanedResponse: cleaned
            )
            guard Self.isUsableCorrection(
                cleaned,
                original: Self.validationOriginal(input: input, fallbackRawText: fallbackRawText),
                allowEmpty: model.isS1Mini && Self.isS1MiniEmptyOutputCandidate(input),
                recentDictationContext: promptConfiguration.recentDictationContext,
                environmentContext: promptConfiguration.environmentContext,
                selectedText: promptConfiguration.selectedText,
                translationLanguage: promptConfiguration.translationLanguage
            ) else {
                let finalText: String
                if fallbackRawText == input, let cachedSafe = precomputedSafeCandidates {
                    let normalized = Self.applyVocabularyCandidates(cachedSafe, to: fallbackRawText)
                    finalText = Self.applyPunctuationStyle(to: normalized, style: punctuationStyle)
                } else {
                    finalText = Self.fallbackText(
                        for: fallbackRawText,
                        vocabulary: promptConfiguration.vocabulary,
                        punctuationStyle: punctuationStyle
                    )
                }
                timings.append(TraceTiming(
                    name: "correction.clean_validate",
                    milliseconds: Self.milliseconds(since: cleanStart),
                    metadata: [
                        "output_chars": String(cleaned.count),
                        "accepted": "false"
                    ]
                ))
                timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
                traceMetadata["outcome"] = "rejected"
                traceMetadata["output_chars"] = String(finalText.count)
                traceMetadata["punctuation_style"] = punctuationStyle.rawValue
                AppLog.error("Local LLM postprocess rejected outputChars=\(cleaned.count)")
                return LocalLLMPostprocessResult(
                    text: finalText,
                    timings: timings,
                    metadata: traceMetadata,
                    debugInfo: debugInfo
                )
            }

            let vocabularyNormalized: String
            if cleaned == input, let cachedSafe = precomputedSafeCandidates {
                vocabularyNormalized = Self.applyVocabularyCandidates(cachedSafe, to: cleaned)
            } else {
                vocabularyNormalized = Self.applyVocabularyNormalizations(
                    to: cleaned,
                    vocabulary: promptConfiguration.vocabulary
                )
            }
            let finalText = Self.applyPunctuationStyle(to: vocabularyNormalized, style: punctuationStyle)

            timings.append(TraceTiming(
                name: "correction.clean_validate",
                milliseconds: Self.milliseconds(since: cleanStart),
                metadata: [
                    "output_chars": String(finalText.count),
                    "accepted": "true",
                    "punctuation_style": punctuationStyle.rawValue
                ]
            ))
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            traceMetadata["outcome"] = finalText == input ? "unchanged" : "corrected"
            traceMetadata["output_chars"] = String(finalText.count)
            traceMetadata["punctuation_style"] = punctuationStyle.rawValue
            AppLog.info("Local LLM postprocess done outputChars=\(finalText.count)")
            return LocalLLMPostprocessResult(
                text: finalText,
                timings: timings,
                metadata: traceMetadata,
                debugInfo: debugInfo
            )
        } catch {
            let finalText: String
            if fallbackRawText == input, let cachedSafe = precomputedSafeCandidates {
                let normalized = Self.applyVocabularyCandidates(cachedSafe, to: fallbackRawText)
                finalText = Self.applyPunctuationStyle(to: normalized, style: punctuationStyle)
            } else {
                finalText = Self.fallbackText(
                    for: fallbackRawText,
                    vocabulary: promptConfiguration.vocabulary,
                    punctuationStyle: punctuationStyle
                )
            }
            markRuntimeUnavailableIfNeeded(error)
            timings.append(TraceTiming(name: "correction.total", milliseconds: Self.milliseconds(since: totalStart)))
            traceMetadata["outcome"] = "failed"
            traceMetadata["error"] = error.localizedDescription
            traceMetadata["output_chars"] = String(finalText.count)
            traceMetadata["deterministic_punctuation_applied"] = String(finalText != fallbackRawText)
            AppLog.error("Local LLM postprocess failed; using deterministic fallback error=\(error.localizedDescription)")
            return LocalLLMPostprocessResult(
                text: finalText,
                timings: timings,
                metadata: traceMetadata,
                debugInfo: debugInfo
            )
        }
    }

    func completeRaw(
        instructions: String,
        userPrompt: String,
        model: LocalLLMModel = LocalLLMPostProcessor.configuredModel,
        maxTokens: Int = 1024
    ) async throws -> String {
        if let runtimeUnavailableReason {
            throw LocalLLMCompletionError.runtimeUnavailable(runtimeUnavailableReason)
        }

        let isDownloaded: Bool
        if case .loaded = states[model] {
            isDownloaded = true
        } else {
            isDownloaded = model.isDownloaded
        }
        guard isDownloaded else {
            throw LocalLLMCompletionError.modelNotDownloaded(model.displayName)
        }

        let container = try await modelContainer(for: model)
        cancelIdleMLXCacheReclaim()
        let generationOutput: GenerationOutput
        do {
            generationOutput = try await generateResponse(
                model: model,
                container: container,
                instructions: instructions,
                userPrompt: userPrompt,
                generationProfile: LocalLLMGenerationProfile(
                    reasoningMode: .disabled,
                    maxTokens: maxTokens
                )
            )
        } catch {
            Self.reclaimMLXCache(reason: "complete_raw_failed")
            markRuntimeUnavailableIfNeeded(error)
            throw error
        }
        scheduleIdleMLXCacheReclaim()
        return generationOutput.text
    }

    func preload(
        _ model: LocalLLMModel,
        onProgress: ProgressHandler? = nil
    ) async throws {
        _ = try await modelContainer(for: model, onProgress: onProgress)
        let promptConfiguration = LocalLLMPromptConfiguration.fromSettings(contextSnapshot: .empty)
        Task(priority: .utility) { [weak self] in
            await self?.prewarmSystemPrefixIfLoaded(
                model: model,
                promptConfiguration: promptConfiguration
            )
        }
    }

    func downloadModel(
        _ model: LocalLLMModel,
        onProgress: ProgressHandler? = nil
    ) async throws {
        guard case .huggingFace(let repositoryID) = model.source else {
            return
        }
        guard let repoID = LocalLLMModel.hubRepoID(from: repositoryID) else {
            throw HuggingFaceDownloaderError.invalidRepositoryID(repositoryID)
        }

        try Task.checkCancellation()
        AppLog.info("Local LLM model download start model=\(repositoryID)")
        let stagingDirectory = try prepareSnapshotDownloadStagingDirectory(for: model)
        let progressReporter = LocalLLMDownloadProgressReporter(
            repositoryID: repositoryID,
            stagingDirectory: stagingDirectory,
            onProgress: onProgress
        )
        progressReporter.startSampling()
        defer {
            progressReporter.stopSampling()
            try? FileManager.default.removeItem(at: stagingDirectory)
        }
        _ = try await HubClient().downloadSnapshot(
            of: repoID,
            to: stagingDirectory,
            revision: "main",
            matching: LocalLLMModel.downloadSnapshotFilePatterns,
            progressHandler: { progress in
                progressReporter.update(from: progress)
            }
        )
        try syncStagedSnapshotFilesToCacheSnapshot(for: model, stagingDirectory: stagingDirectory)
        progressReporter.complete()
        try Task.checkCancellation()
        AppLog.info("Local LLM model download complete model=\(repositoryID)")
    }

    private func prepareSnapshotDownloadStagingDirectory(for model: LocalLLMModel) throws -> URL {
        guard let cacheURL = model.cacheURL else {
            return FileManager.default.temporaryDirectory
                .appendingPathComponent("douvo-local-model-downloads", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
        }
        let stagingRoot = cacheURL.appendingPathComponent("douvo-download-staging", isDirectory: true)
        let stagingDirectory = stagingRoot.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        return stagingDirectory
    }

    private func syncStagedSnapshotFilesToCacheSnapshot(
        for model: LocalLLMModel,
        stagingDirectory: URL
    ) throws {
        guard let cacheURL = model.cacheURL,
              let snapshotURL = currentHuggingFaceSnapshotURL(in: cacheURL)
        else {
            return
        }
        guard FileManager.default.fileExists(atPath: stagingDirectory.path) else { return }

        let stagedWeights = (try? FileManager.default.contentsOfDirectory(
            at: stagingDirectory,
            includingPropertiesForKeys: nil
        ).filter { $0.pathExtension == "safetensors" }) ?? []
        for stagedWeight in stagedWeights {
            let targetURL = snapshotURL.appendingPathComponent(stagedWeight.lastPathComponent)
            if FileManager.default.fileExists(atPath: targetURL.path) {
                continue
            }
            try FileManager.default.createDirectory(
                at: targetURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.copyItem(at: stagedWeight, to: targetURL)
        }
    }

    private func currentHuggingFaceSnapshotURL(in cacheURL: URL) -> URL? {
        let refsMainURL = cacheURL
            .appendingPathComponent("refs", isDirectory: true)
            .appendingPathComponent("main")
        guard let commit = try? String(contentsOf: refsMainURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !commit.isEmpty
        else {
            return nil
        }
        return cacheURL
            .appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent(commit, isDirectory: true)
    }

    func deleteDownloadedModel(_ model: LocalLLMModel) async throws {
        let scheduleStart = Self.now()
        guard let cacheURL = model.cacheURL else {
            AppLog.info("Local LLM delete skipped for local directory model=\(model.repositoryID)")
            invalidateSystemPrefixCache(for: model, reason: "delete_local_directory")
            let removedState = states.removeValue(forKey: model)
            if case .loading(_, let task) = removedState {
                task.cancel()
            }
            let stateRelease = DeferredStateRelease(removedState)
            Task.detached(priority: .utility) {
                stateRelease.release()
            }
            return
        }
        let cleanupURL: URL?
        AppLog.info("Local LLM delete actor entered model=\(model.repositoryID) path=\(cacheURL.path) exists=\(FileManager.default.fileExists(atPath: cacheURL.path)) state=\(modelStateDescription(for: model))")
        if FileManager.default.fileExists(atPath: cacheURL.path) {
            let moveStart = Self.now()
            let deletingURL = Self.deletingURL(for: cacheURL)
            AppLog.info("Scheduling local LLM model delete model=\(model.repositoryID) path=\(cacheURL.path) deletingPath=\(deletingURL.path)")
            try FileManager.default.moveItem(at: cacheURL, to: deletingURL)
            cleanupURL = deletingURL
            AppLog.info("Local LLM model cache detached model=\(model.repositoryID) move_ms=\(Self.milliseconds(since: moveStart))")
        } else {
            cleanupURL = nil
        }

        cancelIdleMLXCacheReclaim()
        invalidateSystemPrefixCache(for: model, reason: "delete_model")
        let removedState = states.removeValue(forKey: model)
        if case .loading(_, let task) = removedState {
            task.cancel()
        }
        let stateRelease = DeferredStateRelease(removedState)

        Task.detached(priority: .utility) {
            let unloadStart = Self.now()
            stateRelease.release()
            Self.reclaimMLXCache(reason: "delete_model")
            let unloadMilliseconds = Self.milliseconds(since: unloadStart)

            let removeStart = Self.now()
            do {
                if let cleanupURL, FileManager.default.fileExists(atPath: cleanupURL.path) {
                    try FileManager.default.removeItem(at: cleanupURL)
                }
                AppLog.info("Local LLM delete cleanup complete model=\(model.repositoryID) unload_ms=\(unloadMilliseconds) remove_cache_ms=\(Self.milliseconds(since: removeStart))")
            } catch {
                AppLog.error("Local LLM delete cleanup failed model=\(model.repositoryID) path=\(cleanupURL?.path ?? "none") unload_ms=\(unloadMilliseconds) remove_cache_ms=\(Self.milliseconds(since: removeStart)) error=\(error.localizedDescription)")
            }
        }

        AppLog.info("Local LLM delete returned model=\(model.repositoryID) schedule_ms=\(Self.milliseconds(since: scheduleStart))")
    }

    func retainOnly(_ model: LocalLLMModel, reason: String) {
        releaseCachedModels(except: model, reason: reason)
    }

    func releaseAll(reason: String) {
        cancelIdleMLXCacheReclaim()
        invalidateSystemPrefixCache(reason: reason)
        let staleModels = Array(states.keys)
        guard !staleModels.isEmpty else { return }

        let releasedStates = staleModels.compactMap { staleModel -> DeferredStateRelease? in
            guard let removedState = states.removeValue(forKey: staleModel) else {
                return nil
            }
            if case .loading(_, let task) = removedState {
                task.cancel()
            }
            AppLog.info("Local LLM cached model released reason=\(reason) released=\(staleModel.repositoryID)")
            return DeferredStateRelease(removedState)
        }

        Task.detached(priority: .utility) {
            for releasedState in releasedStates {
                releasedState.release()
            }
            Self.reclaimMLXCache(reason: "release_all")
        }
    }

    private func modelContainer(
        for model: LocalLLMModel,
        onProgress: ProgressHandler? = nil
    ) async throws -> ModelContainer {
        releaseCachedModels(except: model, reason: "activate")

        switch states[model] ?? .idle {
        case .idle:
            let loadID = UUID()
            let task = Task {
                try Task.checkCancellation()
                AppLog.info("Loading local LLM model=\(model.repositoryID)")
                let progressHandler: @Sendable (Progress) -> Void = { progress in
                    let fractionCompleted = progress.fractionCompleted
                    onProgress?(fractionCompleted)
                    let percent = Int(fractionCompleted * 100)
                    AppLog.info("Local LLM download model=\(model.repositoryID) progress=\(percent)% completed=\(progress.completedUnitCount) total=\(progress.totalUnitCount)")
                }
                let container: ModelContainer
                if model.isSpark2_5 {
                    container = try await Spark2_5ModelFactory.shared.loadContainer(
                        from: #hubDownloader(),
                        using: #huggingFaceTokenizerLoader(),
                        configuration: model.configuration,
                        progressHandler: progressHandler
                    )
                } else {
                    container = try await #huggingFaceLoadModelContainer(
                        configuration: model.configuration,
                        progressHandler: progressHandler
                    )
                }
                try Task.checkCancellation()
                onProgress?(1)
                AppLog.info("Loaded local LLM model=\(model.repositoryID)")
                return container
            }
            states[model] = .loading(loadID, task)
            do {
                let container = try await task.value
                guard case .loading(let currentLoadID, _) = states[model],
                      currentLoadID == loadID
                else {
                    AppLog.info("Local LLM loaded obsolete model discarded model=\(model.repositoryID)")
                    throw CancellationError()
                }
                states[model] = .loaded(container)
                return container
            } catch {
                if case .loading(let currentLoadID, _) = states[model],
                   currentLoadID == loadID {
                    states.removeValue(forKey: model)
                }
                markRuntimeUnavailableIfNeeded(error)
                throw error
            }

        case .loading(_, let task):
            return try await task.value

        case .loaded(let container):
            return container
        }
    }

    private func modelStateDescription(for model: LocalLLMModel) -> String {
        switch states[model] ?? .idle {
        case .idle:
            "idle"
        case .loading:
            "loading"
        case .loaded:
            "loaded"
        }
    }

    private func releaseCachedModels(except retainedModel: LocalLLMModel, reason: String) {
        invalidateSystemPrefixCache(except: retainedModel, reason: reason)
        let staleModels = states.keys.filter { $0 != retainedModel }
        guard !staleModels.isEmpty else { return }

        let releasedStates = staleModels.compactMap { staleModel -> DeferredStateRelease? in
            guard let removedState = states.removeValue(forKey: staleModel) else {
                return nil
            }
            if case .loading(_, let task) = removedState {
                task.cancel()
            }
            AppLog.info("Local LLM cached model released reason=\(reason) retained=\(retainedModel.repositoryID) released=\(staleModel.repositoryID)")
            return DeferredStateRelease(removedState)
        }

        Task.detached(priority: .utility) {
            for releasedState in releasedStates {
                releasedState.release()
            }
            Self.reclaimMLXCache(reason: "release_stale_models")
        }
    }

    func prewarmSystemPrefixIfLoaded(
        model: LocalLLMModel = LocalLLMPostProcessor.configuredModel,
        promptConfiguration: LocalLLMPromptConfiguration? = nil,
        generationProfile: LocalLLMGenerationProfile = .currentCorrection
    ) async {
        guard case .loaded(let container) = states[model] else { return }
        let resolvedPromptConfiguration: LocalLLMPromptConfiguration
        if let promptConfiguration {
            resolvedPromptConfiguration = promptConfiguration
        } else if LocalLLMSettingsStore.systemPrompt.contains("active_app_bundle_id") {
            resolvedPromptConfiguration = .current
        } else {
            resolvedPromptConfiguration = .fromSettings(contextSnapshot: .empty)
        }
        guard Self.isStaticSystemPromptTemplate(resolvedPromptConfiguration.systemPromptTemplate) else { return }
        let effectiveProfile = Self.effectiveGenerationProfile(generationProfile, for: model)
        let instructions = Self.instructions(
            for: "",
            configuration: resolvedPromptConfiguration,
            model: model
        )
        let key = LocalLLMPrefixCacheKey(
            model: model,
            instructions: instructions,
            enableThinking: effectiveProfile.reasoningMode.modelEnableThinking
        )
        if systemPrefixCache.contains(key) {
            _ = systemPrefixCache.get(key)
            return
        }
        let started = Self.now()
        let result = await getOrBuildSystemPrefix(
            container: container,
            key: key,
            additionalContext: effectiveProfile.additionalContext,
            parameters: GenerateParameters(maxTokens: effectiveProfile.maxTokens, temperature: 0)
        )
        if let built = result.prefix, result.status == .miss {
            AppLog.info("Local LLM prefix cache prewarmed model=\(model.repositoryID) tokens=\(built.prefixTokens.count) ms=\(Self.milliseconds(since: started))")
        }
    }

    func clonedSystemPrefix(for key: LocalLLMPrefixCacheKey) -> ClonedSystemPrefix? {
        guard let cached = systemPrefixCache.get(key) else { return nil }
        let clonedCaches = cached.cacheBox.caches.map { $0.copy() }
        return ClonedSystemPrefix(
            prefixTokens: cached.prefixTokens,
            cacheBox: PrefixCacheBox(clonedCaches)
        )
    }

    private func invalidateSystemPrefixCache(for model: LocalLLMModel? = nil, reason: String) {
        let removedCount: Int
        if let model {
            removedCount = systemPrefixCache.removeAll { $0.model == model }
            for (key, inFlight) in inFlightPrefixBuilds where key.model == model {
                inFlight.task.cancel()
                inFlightPrefixBuilds.removeValue(forKey: key)
            }
        } else {
            removedCount = systemPrefixCache.count
            systemPrefixCache.removeAll()
            for (_, inFlight) in inFlightPrefixBuilds {
                inFlight.task.cancel()
            }
            inFlightPrefixBuilds.removeAll()
        }
        if removedCount > 0 {
            AppLog.info("Local LLM prefix cache invalidated model=\(model?.repositoryID ?? "all") count=\(removedCount) reason=\(reason)")
        }
    }

    private func invalidateSystemPrefixCache(except retainedModel: LocalLLMModel, reason: String) {
        let removedCount = systemPrefixCache.removeAll { $0.model != retainedModel }
        for (key, inFlight) in inFlightPrefixBuilds where key.model != retainedModel {
            inFlight.task.cancel()
            inFlightPrefixBuilds.removeValue(forKey: key)
        }
        if removedCount > 0 {
            AppLog.info("Local LLM prefix cache invalidated retained=\(retainedModel.repositoryID) count=\(removedCount) reason=\(reason)")
        }
    }

    private func getOrBuildSystemPrefix(
        container: ModelContainer,
        key: LocalLLMPrefixCacheKey,
        additionalContext: [String: any Sendable]?,
        parameters: GenerateParameters
    ) async -> (prefix: CachedSystemPrefix?, status: LocalLLMPrefixCacheStatus) {
        if let existing = systemPrefixCache.get(key) {
            return (existing, .hit)
        }

        if let existingBuild = inFlightPrefixBuilds[key] {
            if let built = try? await existingBuild.task.value {
                return (built, .hit)
            }
            return (nil, .fallback)
        }

        let buildID = UUID()
        let task = Task<CachedSystemPrefix?, Error> {
            try await Self.buildSystemPrefixCache(
                container: container,
                key: key,
                additionalContext: additionalContext,
                parameters: parameters
            )
        }
        inFlightPrefixBuilds[key] = InFlightPrefixBuild(id: buildID, task: task)

        do {
            let built = try await task.value
            let isStillCurrentBuild = inFlightPrefixBuilds[key]?.id == buildID
            if isStillCurrentBuild {
                inFlightPrefixBuilds.removeValue(forKey: key)
            }
            guard let built else {
                return (nil, .fallback)
            }
            if isStillCurrentBuild, case .loaded = states[key.model] {
                systemPrefixCache.insert(built, forKey: key)
            }
            return (built, .miss)
        } catch {
            if inFlightPrefixBuilds[key]?.id == buildID {
                inFlightPrefixBuilds.removeValue(forKey: key)
            }
            AppLog.info("Local LLM prefix cache build skipped model=\(key.model.repositoryID) error=\(error.localizedDescription)")
            return (nil, .fallback)
        }
    }

    private func cancelIdleMLXCacheReclaim() {
        idleReclaimTask?.cancel()
        idleReclaimTask = nil
    }

    private func scheduleIdleMLXCacheReclaim(
        delayNanoseconds: UInt64 = LocalLLMPostProcessor.defaultIdleCacheReclaimDelayNanoseconds
    ) {
        idleReclaimTask?.cancel()
        idleReclaimTask = Task(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            } catch {
                return
            }
            guard !Task.isCancelled else { return }
            await self?.performIdleMLXCacheReclaim()
        }
    }

    private func performIdleMLXCacheReclaim() {
        idleReclaimTask = nil
        Task.detached(priority: .utility) {
            Self.reclaimMLXCache(reason: "idle_timeout")
        }
    }

    private func generateResponse(
        model: LocalLLMModel,
        container: ModelContainer,
        instructions: String,
        userPrompt: String,
        generationProfile: LocalLLMGenerationProfile
    ) async throws -> GenerationOutput {
        let parameters = GenerateParameters(
            maxTokens: generationProfile.maxTokens,
            temperature: 0
        )
        let key = LocalLLMPrefixCacheKey(
            model: model,
            instructions: instructions,
            enableThinking: generationProfile.reasoningMode.modelEnableThinking
        )

        let prefixResult = await getOrBuildSystemPrefix(
            container: container,
            key: key,
            additionalContext: generationProfile.additionalContext,
            parameters: parameters
        )

        if let prefix = prefixResult.prefix,
           let cachedResponse = try await Self.generateWithPrefixCache(
               container: container,
               prefix: prefix,
               instructions: instructions,
               userPrompt: userPrompt,
               additionalContext: generationProfile.additionalContext,
               parameters: parameters
           ) {
            return GenerationOutput(
                text: cachedResponse,
                prefixCacheStatus: prefixResult.status,
                prefixCacheTokens: prefix.prefixTokens.count
            )
        }

        let fallbackResponse = try await Self.generateResponseCold(
            container: container,
            instructions: instructions,
            userPrompt: userPrompt,
            generationProfile: generationProfile
        )
        return GenerationOutput(
            text: fallbackResponse,
            prefixCacheStatus: .fallback,
            prefixCacheTokens: 0
        )
    }

    private static func buildSystemPrefixCache(
        container: ModelContainer,
        key: LocalLLMPrefixCacheKey,
        additionalContext: [String: any Sendable]?,
        parameters: GenerateParameters
    ) async throws -> CachedSystemPrefix? {
        guard !key.instructions.isEmpty else { return nil }
        let result: (tokens: [Int], cacheBox: PrefixCacheBox)? = try await container.perform { context in
            let messagesA: [[String: any Sendable]] = [
                ["role": "system", "content": key.instructions],
                ["role": "user", "content": Self.prefixSentinelA]
            ]
            let messagesB: [[String: any Sendable]] = [
                ["role": "system", "content": key.instructions],
                ["role": "user", "content": Self.prefixSentinelB]
            ]
            let tokensA = try context.tokenizer.applyChatTemplate(
                messages: messagesA,
                tools: nil,
                additionalContext: additionalContext
            )
            let tokensB = try context.tokenizer.applyChatTemplate(
                messages: messagesB,
                tools: nil,
                additionalContext: additionalContext
            )
            let prefixTokens = Self.longestCommonTokenPrefix(tokensA, tokensB)
            guard !prefixTokens.isEmpty else { return nil }

            let cache = context.model.newCache(parameters: parameters)
            let input = LMInput(tokens: MLXArray(prefixTokens))
            switch try context.model.prepare(input, cache: cache, windowSize: parameters.prefillStepSize) {
            case .tokens(let remainder):
                _ = context.model(remainder[text: .newAxis], cache: cache, state: nil)
            case .logits:
                break
            }
            // Only evaluate the KV cache tensors so MLX dead-code-eliminates the unused lm_head projection.
            eval(cache)
            return (prefixTokens, PrefixCacheBox(cache))
        }
        guard let result else { return nil }
        return CachedSystemPrefix(
            key: key,
            prefixTokens: result.tokens,
            cacheBox: result.cacheBox
        )
    }

    private static func generateWithPrefixCache(
        container: ModelContainer,
        prefix: CachedSystemPrefix,
        instructions: String,
        userPrompt: String,
        additionalContext: [String: any Sendable]?,
        parameters: GenerateParameters
    ) async throws -> String? {
        let streamAndTask: (AsyncStream<Generation>, Task<Void, Never>)? = try await container.perform { context in
            let messages: [[String: any Sendable]] = [
                ["role": "system", "content": instructions],
                ["role": "user", "content": userPrompt]
            ]
            let fullTokens = try context.tokenizer.applyChatTemplate(
                messages: messages,
                tools: nil,
                additionalContext: additionalContext
            )
            guard fullTokens.count > prefix.prefixTokens.count,
                  fullTokens.starts(with: prefix.prefixTokens)
            else {
                return nil
            }
            let suffixTokens = Array(fullTokens.dropFirst(prefix.prefixTokens.count))
            let clonedCache = prefix.cacheBox.caches.map { $0.copy() }
            let input = LMInput(tokens: MLXArray(suffixTokens))
            let iterator = try TokenIterator(
                input: input,
                model: context.model,
                cache: clonedCache,
                parameters: parameters
            )
            return MLXLMCommon.generateTask(
                promptTokenCount: suffixTokens.count,
                modelConfiguration: context.configuration,
                tokenizer: context.tokenizer,
                iterator: iterator
            )
        }
        guard let (stream, task) = streamAndTask else {
            return nil
        }

        var output = ""
        for await item in stream {
            if Task.isCancelled {
                task.cancel()
                break
            }
            if let chunk = item.chunk {
                output += chunk
            }
        }
        await task.value
        try Task.checkCancellation()
        return output
    }

    private static func generateResponseCold(
        container: ModelContainer,
        instructions: String,
        userPrompt: String,
        generationProfile: LocalLLMGenerationProfile
    ) async throws -> String {
        let session = ChatSession(
            container,
            instructions: instructions,
            generateParameters: GenerateParameters(
                maxTokens: generationProfile.maxTokens,
                temperature: 0
            ),
            additionalContext: generationProfile.additionalContext
        )
        return try await session.respond(to: userPrompt)
    }

    static func longestCommonTokenPrefix(_ lhs: [Int], _ rhs: [Int]) -> [Int] {
        let limit = min(lhs.count, rhs.count)
        var length = 0
        while length < limit, lhs[length] == rhs[length] {
            length += 1
        }
        return Array(lhs.prefix(length))
    }

    static func isStaticSystemPromptTemplate(_ template: String) -> Bool {
        let dynamicVariables = ["original", "vocabularies", "environment_context", "recent_dictation_context"]
        for variable in dynamicVariables {
            if template.contains("{{\(variable)}}")
                || template.contains("{{ \(variable) }}")
                || template.contains("#if \(variable)") {
                return false
            }
        }
        return true
    }

    func containerForIncrementalRevision(model: LocalLLMModel) async throws -> ModelContainer {
        let isAvailable: Bool
        if case .loaded = states[model] {
            isAvailable = true
        } else {
            isAvailable = model.isDownloaded
        }
        guard runtimeUnavailableReason == nil, isAvailable else {
            throw IncrementalRevisionError.localModelUnavailable
        }
        return try await modelContainer(for: model)
    }

    static func reclaimMLXCache(reason: String) {
        let before = Memory.snapshot()
        Memory.clearCache()
        let after = Memory.snapshot()
        AppLog.info(
            "Local LLM memory reclaimed reason=\(reason) "
                + "active_bytes=\(after.activeMemory) "
                + "cache_before_bytes=\(before.cacheMemory) "
                + "cache_after_bytes=\(after.cacheMemory) "
                + "peak_bytes=\(after.peakMemory)"
        )
    }

    private static func logMLXMemory(reason: String) {
        let snapshot = Memory.snapshot()
        AppLog.info(
            "Local LLM memory reason=\(reason) "
                + "active_bytes=\(snapshot.activeMemory) "
                + "cache_bytes=\(snapshot.cacheMemory) "
                + "peak_bytes=\(snapshot.peakMemory) "
                + "cache_limit_bytes=\(Memory.cacheLimit)"
        )
    }

    private func markRuntimeUnavailableIfNeeded(_ error: Error) {
        let description = String(describing: error)
        let localizedDescription = error.localizedDescription
        let combined = "\(description) \(localizedDescription)".lowercased()
        guard combined.contains("metallib")
            || combined.contains("metal library")
            || combined.contains("failed to load the default")
        else {
            return
        }

        runtimeUnavailableReason = localizedDescription
    }

    static var isCorrectionEnabled: Bool {
        let value = ProcessInfo.processInfo.environment["DOUVO_LOCAL_LLM_POSTPROCESS"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        if let value {
            return value != "0" && value != "false" && value != "off"
        }
        return LocalLLMSettingsStore.postProcessingEnabled
    }

    static var configuredModel: LocalLLMModel {
        let value = ProcessInfo.processInfo.environment["DOUVO_LOCAL_LLM_MODEL"]?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return LocalLLMModel(rawValue: value ?? "") ?? LocalLLMSettingsStore.selectedModel
    }

    private static var isEnabled: Bool {
        isCorrectionEnabled
    }

    struct CorrectionPromptBundle: Sendable {
        let instructions: String
        let userPrompt: String
        let safeCandidates: [VocabularyCandidate]
    }

    struct VocabularyCandidate: Hashable, Sendable {
        let source: String
        let target: String
    }

    static func buildCorrectionPrompts(
        for text: String,
        configuration: LocalLLMPromptConfiguration,
        model: LocalLLMModel? = nil
    ) -> CorrectionPromptBundle {
        if model?.isS1Mini == true {
            let safeCandidates = safeVocabularyCandidates(in: text, vocabulary: configuration.vocabulary)
            let transcript = applyVocabularyCandidates(safeCandidates, to: text)
            let userPrompt = s1MiniPrompt(fromNormalizedTranscript: transcript, configuration: configuration)
            return CorrectionPromptBundle(
                instructions: s1MiniSystemPrompt,
                userPrompt: userPrompt,
                safeCandidates: safeCandidates
            )
        }

        let systemTemplate = configuration.systemPromptTemplate
        let userTemplate = configuration.userPromptTemplate
        let systemNeedsCandidates = templateReferencesVariable(systemTemplate, name: "vocabularies")
        let userNeedsCandidates = templateReferencesVariable(userTemplate, name: "vocabularies")
        let systemNeedsReference = templateReferencesVariable(systemTemplate, name: "vocabulary_reference")
        let userNeedsReference = templateReferencesVariable(userTemplate, name: "vocabulary_reference")

        let index: CompiledVocabularyIndex? = (systemNeedsCandidates || userNeedsCandidates || systemNeedsReference || userNeedsReference)
            ? CompiledVocabularyIndex.cached(for: configuration.vocabulary)
            : nil

        let safeCandidates: [VocabularyCandidate]
        let formattedVocabulary: String
        if let index, systemNeedsCandidates || userNeedsCandidates {
            let analysis = UtteranceVocabularyAnalysis(text: text, index: index)
            safeCandidates = safeVocabularyCandidates(in: text, index: index, analysis: analysis)
            let hints = hintVocabularyCandidates(
                in: text,
                index: index,
                analysis: analysis,
                safeCandidates: safeCandidates
            )
            let allCandidates = mergeCandidates(safeCandidates + hints)
            formattedVocabulary = formatVocabularyCandidates(allCandidates)
        } else {
            safeCandidates = []
            formattedVocabulary = ""
        }

        let formattedReference = (systemNeedsReference || userNeedsReference)
            ? (index?.formattedFullReference ?? "")
            : ""

        let instructions = renderPromptTemplate(
            systemTemplate,
            original: text,
            formattedVocabulary: systemNeedsCandidates ? formattedVocabulary : "",
            formattedVocabularyReference: systemNeedsReference ? formattedReference : "",
            punctuationStyle: configuration.punctuationStyle,
            removeFillerWords: configuration.removeFillerWords,
            softenEmotionalLanguage: configuration.softenEmotionalLanguage,
            outputStyleInstruction: configuration.outputStyleInstruction,
            environmentContext: configuration.environmentContext,
            activeAppBundleID: configuration.activeAppBundleID,
            userIdentity: configuration.userIdentity,
            selectedText: configuration.selectedText,
            translationLanguage: configuration.translationLanguage,
            recentDictationContext: configuration.recentDictationContext
        )

        let userPrompt = renderPromptTemplate(
            userTemplate,
            original: text,
            formattedVocabulary: userNeedsCandidates ? formattedVocabulary : "",
            formattedVocabularyReference: userNeedsReference ? formattedReference : "",
            punctuationStyle: configuration.punctuationStyle,
            removeFillerWords: configuration.removeFillerWords,
            softenEmotionalLanguage: configuration.softenEmotionalLanguage,
            outputStyleInstruction: configuration.outputStyleInstruction,
            environmentContext: configuration.environmentContext,
            activeAppBundleID: configuration.activeAppBundleID,
            userIdentity: configuration.userIdentity,
            selectedText: configuration.selectedText,
            translationLanguage: configuration.translationLanguage,
            recentDictationContext: configuration.recentDictationContext
        )

        return CorrectionPromptBundle(
            instructions: instructions,
            userPrompt: userPrompt,
            safeCandidates: safeCandidates
        )
    }

    static func applyVocabularyCandidates(
        _ candidates: [VocabularyCandidate],
        to text: String
    ) -> String {
        guard !candidates.isEmpty else { return text }
        let sortedCandidates = candidates.enumerated().sorted { lhs, rhs in
            if lhs.element.source.count != rhs.element.source.count {
                return lhs.element.source.count > rhs.element.source.count
            }
            return lhs.offset < rhs.offset
        }.map(\.element)

        return sortedCandidates.reduce(text) { output, candidate in
            if isPureASCIIWithAlphanumeric(candidate.source) {
                let pattern = "(?<![A-Za-z0-9_])\(NSRegularExpression.escapedPattern(for: candidate.source))(?![A-Za-z0-9_])"
                if let regex = try? NSRegularExpression(pattern: pattern, options: []) {
                    let fullRange = NSRange(output.startIndex..<output.endIndex, in: output)
                    let escapedTarget = NSRegularExpression.escapedTemplate(for: candidate.target)
                    return regex.stringByReplacingMatches(
                        in: output,
                        options: [],
                        range: fullRange,
                        withTemplate: escapedTarget
                    )
                }
            }
            return output.replacingOccurrences(of: candidate.source, with: candidate.target)
        }
    }

    static func correctionInstructions(
        for text: String,
        configuration: LocalLLMPromptConfiguration,
        model: LocalLLMModel? = nil
    ) -> String {
        instructions(for: text, configuration: configuration, model: model)
    }

    static func correctionPrompt(
        for text: String,
        configuration: LocalLLMPromptConfiguration,
        model: LocalLLMModel? = nil
    ) -> String {
        prompt(for: text, configuration: configuration, model: model)
    }

    static func fallbackCorrectionText(
        for rawText: String,
        vocabulary: String,
        punctuationStyle: PunctuationStyle
    ) -> String {
        fallbackText(for: rawText, vocabulary: vocabulary, punctuationStyle: punctuationStyle)
    }

    static func applyExplicitAliasNormalizations(
        to text: String,
        vocabulary: String
    ) -> String {
        let index = CompiledVocabularyIndex.cached(for: vocabulary)
        guard index.hasAliasEntries else { return text }
        let analysis = UtteranceVocabularyAnalysis(text: text, index: index)
        var candidates: [VocabularyCandidate] = []
        var seen = Set<VocabularyCandidateKey>()

        for entry in index.safeEntries {
            guard case .alias(let aliasEntry) = entry else { continue }
            let phrase = aliasEntry.term
            let matches = aliasVocabularyMatches(for: aliasEntry, in: text, analysis: analysis)
            for match in matches where match != phrase && !isInsideExactVocabularyPhrase(match, phrase: phrase, text: text) {
                let key = VocabularyCandidateKey(source: match, target: phrase)
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                candidates.append(VocabularyCandidate(source: match, target: phrase))
            }
        }

        return applyVocabularyCandidates(candidates, to: text)
    }

    static func applyCorrectionVocabularyNormalizations(
        to text: String,
        vocabulary: String
    ) -> String {
        applyVocabularyNormalizations(to: text, vocabulary: vocabulary)
    }

    static func correctionVocabularyCandidates(
        for text: String,
        vocabulary: String
    ) -> [(source: String, target: String)] {
        correctionCandidates(in: text, vocabulary: vocabulary).map { candidate in
            (source: candidate.source, target: candidate.target)
        }
    }

    static func applyCorrectionPunctuationStyle(
        to text: String,
        style: PunctuationStyle
    ) -> String {
        applyPunctuationStyle(to: text, style: style)
    }

    static func cleanCorrectionResponse(_ response: String) -> String {
        cleanResponse(response)
    }

    static func hasBlockedStreamPrefix(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !trimmed.isEmpty else { return false }
        return blockedResponsePrefixes.contains(where: { trimmed.hasPrefix($0) })
    }

    private static func templateReferencesVariable(_ template: String, name: String) -> Bool {
        template.contains("{{") && template.contains(name)
    }

    private static func instructions(
        for text: String,
        configuration: LocalLLMPromptConfiguration,
        model: LocalLLMModel? = nil
    ) -> String {
        if model?.isS1Mini == true {
            return s1MiniSystemPrompt
        }

        let template = configuration.systemPromptTemplate
        let needsCandidates = templateReferencesVariable(template, name: "vocabularies")
        let needsReference = templateReferencesVariable(template, name: "vocabulary_reference")
        let formattedVocabulary = needsCandidates
            ? formatVocabularyForPrompt(configuration.vocabulary, in: text)
            : ""
        let formattedVocabularyReference = needsReference
            ? formatFullVocabularyForPrompt(configuration.vocabulary)
            : ""
        let punctuationStyle = configuration.punctuationStyle
        return renderPromptTemplate(
            template,
            original: text,
            formattedVocabulary: formattedVocabulary,
            formattedVocabularyReference: formattedVocabularyReference,
            punctuationStyle: punctuationStyle,
            removeFillerWords: configuration.removeFillerWords,
            softenEmotionalLanguage: configuration.softenEmotionalLanguage,
            outputStyleInstruction: configuration.outputStyleInstruction,
            environmentContext: configuration.environmentContext,
            activeAppBundleID: configuration.activeAppBundleID,
            userIdentity: configuration.userIdentity,
            selectedText: configuration.selectedText,
            translationLanguage: configuration.translationLanguage,
            recentDictationContext: configuration.recentDictationContext
        )
    }

    private static func prompt(
        for text: String,
        configuration: LocalLLMPromptConfiguration,
        model: LocalLLMModel? = nil
    ) -> String {
        if model?.isS1Mini == true {
            return s1MiniPrompt(for: text, configuration: configuration)
        }

        let template = configuration.userPromptTemplate
        let needsCandidates = templateReferencesVariable(template, name: "vocabularies")
        let needsReference = templateReferencesVariable(template, name: "vocabulary_reference")
        let formattedVocabulary = needsCandidates
            ? formatVocabularyForPrompt(configuration.vocabulary, in: text)
            : ""
        let formattedVocabularyReference = needsReference
            ? formatFullVocabularyForPrompt(configuration.vocabulary)
            : ""
        let punctuationStyle = configuration.punctuationStyle
        return renderPromptTemplate(
            template,
            original: text,
            formattedVocabulary: formattedVocabulary,
            formattedVocabularyReference: formattedVocabularyReference,
            punctuationStyle: punctuationStyle,
            removeFillerWords: configuration.removeFillerWords,
            softenEmotionalLanguage: configuration.softenEmotionalLanguage,
            outputStyleInstruction: configuration.outputStyleInstruction,
            environmentContext: configuration.environmentContext,
            activeAppBundleID: configuration.activeAppBundleID,
            userIdentity: configuration.userIdentity,
            selectedText: configuration.selectedText,
            translationLanguage: configuration.translationLanguage,
            recentDictationContext: configuration.recentDictationContext
        )
    }

    private static func renderPromptTemplate(
        _ template: String,
        original: String,
        formattedVocabulary: String,
        formattedVocabularyReference: String,
        punctuationStyle: PunctuationStyle,
        removeFillerWords: Bool,
        softenEmotionalLanguage: Bool,
        outputStyleInstruction: String,
        environmentContext: String,
        activeAppBundleID: String,
        userIdentity: String,
        selectedText: String,
        translationLanguage: String,
        recentDictationContext: String = ""
    ) -> String {
        return PromptTemplateRenderer.render(
            template,
            values: [
                "original": original,
                "selected_text": selectedText,
                "vocabularies": formattedVocabulary,
                "vocabulary_reference": formattedVocabularyReference,
                "punctuation_style": punctuationStyle.promptValue,
                "punctuation_instruction": punctuationStyle.instruction,
                "remove_filler_words": removeFillerWords ? "true" : "",
                "soften_emotional_language": softenEmotionalLanguage ? "true" : "",
                "output_style_instruction": outputStyleInstruction,
                "environment_context": environmentContext,
                "active_app_bundle_id": activeAppBundleID,
                "user_identity": userIdentity,
                "translation_language": translationLanguage,
                "recent_dictation_context": recentDictationContext
            ]
        )
    }

    private static func validationOriginal(input: String, fallbackRawText: String) -> String {
        fallbackRawText.count > input.count ? fallbackRawText : input
    }

    private static let s1MiniSystemPrompt = "You are a text normalizer for speech-to-text transcripts. The input begins with a control line specifying the styling, structure, and context settings; clean the transcript to match those settings and output only the cleaned text."

    private static func s1MiniPrompt(
        for text: String,
        configuration: LocalLLMPromptConfiguration
    ) -> String {
        let transcript = applyVocabularyNormalizations(
            to: text,
            vocabulary: configuration.vocabulary
        )
        return s1MiniPrompt(fromNormalizedTranscript: transcript, configuration: configuration)
    }

    private static func s1MiniPrompt(
        fromNormalizedTranscript transcript: String,
        configuration: LocalLLMPromptConfiguration
    ) -> String {
        let styling: String
        switch configuration.punctuationStyle {
        case .complete:
            styling = "semi-formal"
        case .omitFinal:
            styling = "semi-casual"
        case .spaces, .questionMarksOnly:
            styling = "casual"
        }

        let structure = configuration.outputStyle == .structured ? "lists" : "prose"
        return "[Styling: \(styling)] [Structure: \(structure)] [Context: general]\n\(transcript)"
    }

    private static func effectiveGenerationProfile(
        _ profile: LocalLLMGenerationProfile,
        for model: LocalLLMModel
    ) -> LocalLLMGenerationProfile {
        guard model.isS1Mini else { return profile }
        return LocalLLMGenerationProfile(reasoningMode: .disabled, maxTokens: profile.maxTokens)
    }

    private static func formatVocabularyCandidates(_ candidates: [VocabularyCandidate]) -> String {
        guard !candidates.isEmpty else { return "" }
        return candidates
            .map { "- \($0.source) => \($0.target)" }
            .joined(separator: "\n")
    }

    private static func formatVocabularyForPrompt(_ vocabulary: String, in text: String) -> String {
        formatVocabularyCandidates(correctionCandidates(in: text, vocabulary: vocabulary))
    }

    private static func formatFullVocabularyForPrompt(_ vocabulary: String) -> String {
        CompiledVocabularyIndex.cached(for: vocabulary).formattedFullReference
    }

    private static func fallbackText(
        for rawText: String,
        vocabulary: String,
        punctuationStyle: PunctuationStyle
    ) -> String {
        let normalized = applyVocabularyNormalizations(to: rawText, vocabulary: vocabulary)
        return applyPunctuationStyle(to: normalized, style: punctuationStyle)
    }

    private static func applyVocabularyNormalizations(
        to text: String,
        vocabulary: String
    ) -> String {
        applyVocabularyCandidates(
            safeVocabularyCandidates(in: text, vocabulary: vocabulary),
            to: text
        )
    }

    private static func correctionCandidates(in text: String, vocabulary: String) -> [VocabularyCandidate] {
        let index = CompiledVocabularyIndex.cached(for: vocabulary)
        guard !index.phrases.isEmpty else { return [] }
        let analysis = UtteranceVocabularyAnalysis(text: text, index: index)
        let safe = safeVocabularyCandidates(in: text, index: index, analysis: analysis)
        let hints = hintVocabularyCandidates(
            in: text,
            index: index,
            analysis: analysis,
            safeCandidates: safe
        )
        return mergeCandidates(safe + hints)
    }

    private struct VocabularyCandidateKey: Hashable {
        let source: String
        let target: String
    }

    final class CompiledVocabularyIndex: @unchecked Sendable {
        struct AliasEntry {
            let term: String
            let alias: String
            let isLatinBoundary: Bool
            let regex: NSRegularExpression?
        }

        struct CodeEntry {
            let phrase: String
            let targetKey: String
            let maxWindow: Int
        }

        struct LatinEntry {
            let phrase: String
            let regex: NSRegularExpression
        }

        struct ChineseEntry {
            let phrase: String
            let phrasePinyin: String
            let phrasePinyinBytes: [UInt8]
            let phrasePinyinMask: UInt32
            let phraseCharacterCount: Int
            let allowedCharacterDifference: Int
            let orderedWindowSizes: [Int]
        }

        enum SafeEntry {
            case alias(AliasEntry)
            case code(CodeEntry)
            case latin(LatinEntry)
            case chinese(ChineseEntry)

            var phrase: String {
                switch self {
                case .alias(let entry): entry.term
                case .code(let entry): entry.phrase
                case .latin(let entry): entry.phrase
                case .chinese(let entry): entry.phrase
                }
            }
        }

        struct HintEntry {
            let phrase: String
            let phraseTokenCount: Int
            let comparableKey: String
            let nearSoundTargetKeys: [Set<String>]?
            let transliterationTargetKey: String?
            let transliterationTargetBytes: [UInt8]
            let transliterationTargetMask: UInt32
            let transliterationDistanceLimit: Int
        }

        let phrases: [String]
        let formattedFullReference: String
        let safeEntries: [SafeEntry]
        let hintEntries: [HintEntry]
        let hasAliasEntries: Bool
        let hasCodeEntries: Bool
        let hasLatinEntries: Bool
        let hasChineseEntries: Bool
        let hasNearSoundEntries: Bool
        let hasTransliterationEntries: Bool

        private final class IndexCache: @unchecked Sendable {
            private let lock = NSLock()
            private var lru = LocalLLMPrefixLRUCache<String, CompiledVocabularyIndex>(capacity: 8)
            private var compileCount = 0

            func index(for vocabulary: String) -> CompiledVocabularyIndex {
                lock.lock()
                if let cached = lru.get(vocabulary) {
                    lock.unlock()
                    return cached
                }
                lock.unlock()

                let compiled = CompiledVocabularyIndex(vocabulary: vocabulary)

                lock.lock()
                if let existing = lru.get(vocabulary) {
                    lock.unlock()
                    return existing
                }
                lru.insert(compiled, forKey: vocabulary)
                compileCount += 1
                lock.unlock()
                return compiled
            }

            func clear() {
                lock.lock()
                lru.removeAll()
                lock.unlock()
            }

            var debugCompileCount: Int {
                lock.lock()
                defer { lock.unlock() }
                return compileCount
            }
        }

        private static let cache = IndexCache()

        static func cached(for vocabulary: String) -> CompiledVocabularyIndex {
            cache.index(for: vocabulary)
        }

        static var debugCompileCount: Int {
            cache.debugCompileCount
        }

        static func clearCache() {
            cache.clear()
        }

        private init(vocabulary: String) {
            let entries = VocabularyStore.parseEntries(from: vocabulary)
            let phrases = entries.map(\.term)
            self.phrases = phrases
            if !entries.isEmpty, entries.count <= 80, vocabulary.count <= 4000 {
                self.formattedFullReference = entries.map { entry in
                    if entry.aliases.isEmpty {
                        "- \(entry.term)"
                    } else {
                        "- \(entry.term)（常见误识别：\(entry.aliases.joined(separator: "、"))）"
                    }
                }.joined(separator: "\n")
            } else {
                self.formattedFullReference = ""
            }

            var aliasEntries: [AliasEntry] = []
            for entry in entries {
                for alias in entry.aliases {
                    let isLatinBoundary = LocalLLMPostProcessor.isPureASCIIWithAlphanumeric(alias)
                    let regex: NSRegularExpression?
                    if isLatinBoundary {
                        let tokens = alias
                            .split(whereSeparator: \.isWhitespace)
                            .map { NSRegularExpression.escapedPattern(for: String($0)) }
                        let corePattern = tokens.joined(separator: "\\s+")
                        let pattern = "(?<![A-Za-z0-9_])\(corePattern)(?![A-Za-z0-9_])"
                        regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
                    } else {
                        let pattern = NSRegularExpression.escapedPattern(for: alias)
                        regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
                    }
                    aliasEntries.append(AliasEntry(
                        term: entry.term,
                        alias: alias,
                        isLatinBoundary: isLatinBoundary,
                        regex: regex
                    ))
                }
            }
            aliasEntries.sort { $0.alias.count > $1.alias.count }

            var safeEntries: [SafeEntry] = aliasEntries.map { .alias($0) }
            var hintEntries: [HintEntry] = []
            var hasCode = false
            var hasLatin = false
            var hasChinese = false
            var hasNearSound = false
            var hasTransliteration = false

            for phrase in phrases {
                if LocalLLMPostProcessor.isCodeVocabularyPhrase(phrase) {
                    let targetKey = LocalLLMPostProcessor.codeVocabularyKey(for: phrase)
                    if !targetKey.isEmpty {
                        let maxWindow = max(LocalLLMPostProcessor.phraseCodeComponentCount(phrase) * 3, 6)
                        safeEntries.append(.code(CodeEntry(
                            phrase: phrase,
                            targetKey: targetKey,
                            maxWindow: maxWindow
                        )))
                        hasCode = true
                    }
                } else if LocalLLMPostProcessor.isLatinVocabularyPhrase(phrase) {
                    let pattern = phrase
                        .map { NSRegularExpression.escapedPattern(for: String($0)) }
                        .joined(separator: "[\\s_-]*")
                    if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) {
                        safeEntries.append(.latin(LatinEntry(phrase: phrase, regex: regex)))
                        hasLatin = true
                    }
                } else if LocalLLMPostProcessor.isChineseVocabularyPhrase(phrase) {
                    let phrasePinyin = LocalLLMPostProcessor.pinyinKey(for: phrase)
                    let phraseCharacterCount = LocalLLMPostProcessor.cjkCharacterCount(in: phrase)
                    if !phrasePinyin.isEmpty,
                       phraseCharacterCount >= 2,
                       phraseCharacterCount <= LocalLLMPostProcessor.chinesePinyinMaximumWindowSize {
                        let allowedDiff = phraseCharacterCount <= 2 ? 0 : 1
                        let orderedSizes = LocalLLMPostProcessor.chinesePinyinWindowSizes(
                            upTo: LocalLLMPostProcessor.chinesePinyinMaximumWindowSize,
                            preferredSize: phraseCharacterCount
                        ).filter { size in
                            size >= 2 && abs(size - phraseCharacterCount) <= allowedDiff
                        }
                        let phrasePinyinBytes = Array(phrasePinyin.utf8)
                        safeEntries.append(.chinese(ChineseEntry(
                            phrase: phrase,
                            phrasePinyin: phrasePinyin,
                            phrasePinyinBytes: phrasePinyinBytes,
                            phrasePinyinMask: LocalLLMPostProcessor.asciiLowercaseLetterMask(phrasePinyinBytes),
                            phraseCharacterCount: phraseCharacterCount,
                            allowedCharacterDifference: allowedDiff,
                            orderedWindowSizes: orderedSizes
                        )))
                        hasChinese = true
                    }
                }

                if LocalLLMPostProcessor.isLatinHintVocabularyPhrase(phrase) {
                    let phraseTokens = LocalLLMPostProcessor.latinVocabularyTokens(in: phrase)
                    var nearSoundKeys: [Set<String>]?
                    if !phraseTokens.isEmpty,
                       phraseTokens.count <= 4,
                       phraseTokens.count > 1 || phraseTokens[0].count >= 5 {
                        let keys = phraseTokens.map(LocalLLMPostProcessor.doubleMetaphoneKeys(for:))
                        if keys.allSatisfy({ !$0.isEmpty }) {
                            nearSoundKeys = keys
                            hasNearSound = true
                        }
                    }

                    var transliterationKey: String?
                    var transliterationBytes: [UInt8] = []
                    var transliterationLimit = 0
                    if phraseTokens.count == 1 {
                        let key = LocalLLMPostProcessor.englishTransliterationKey(for: phraseTokens[0])
                        if key.count >= 4 {
                            transliterationKey = key
                            transliterationBytes = Array(key.utf8)
                            transliterationLimit = max(1, key.count / 5)
                            hasTransliteration = true
                        }
                    }

                    if nearSoundKeys != nil || transliterationKey != nil {
                        hintEntries.append(HintEntry(
                            phrase: phrase,
                            phraseTokenCount: phraseTokens.count,
                            comparableKey: LocalLLMPostProcessor.latinComparableKey(for: phraseTokens),
                            nearSoundTargetKeys: nearSoundKeys,
                            transliterationTargetKey: transliterationKey,
                            transliterationTargetBytes: transliterationBytes,
                            transliterationTargetMask: LocalLLMPostProcessor.asciiLowercaseLetterMask(transliterationBytes),
                            transliterationDistanceLimit: transliterationLimit
                        ))
                    }
                }
            }

            self.safeEntries = safeEntries
            self.hintEntries = hintEntries
            self.hasAliasEntries = !aliasEntries.isEmpty
            self.hasCodeEntries = hasCode
            self.hasLatinEntries = hasLatin
            self.hasChineseEntries = hasChinese
            self.hasNearSoundEntries = hasNearSound
            self.hasTransliterationEntries = hasTransliteration
        }
    }

    private struct PrecomputedCJKWindow {
        let text: String
        let pinyin: String
        let pinyinBytes: [UInt8]
        let pinyinMask: UInt32
    }

    private struct PrecomputedCJKSpan {
        let characterCount: Int
        /// Indexed by `[windowSize - 2][startIndex]` for windowSize in 2...min(4, characterCount).
        let windowsByLength: [[PrecomputedCJKWindow]]

        init(characters: [Character]) {
            self.characterCount = characters.count
            guard characters.count >= 2 else {
                self.windowsByLength = []
                return
            }
            let maxWindow = min(LocalLLMPostProcessor.chinesePinyinMaximumWindowSize, characters.count)
            var byLength: [[PrecomputedCJKWindow]] = []
            byLength.reserveCapacity(maxWindow - 1)
            for windowSize in 2...maxWindow {
                let count = characters.count - windowSize + 1
                var row: [PrecomputedCJKWindow] = []
                row.reserveCapacity(count)
                for startIndex in 0..<count {
                    let candidate = String(characters[startIndex..<(startIndex + windowSize)])
                    let pinyin = LocalLLMPostProcessor.pinyinKey(for: candidate)
                    let pinyinBytes = Array(pinyin.utf8)
                    row.append(PrecomputedCJKWindow(
                        text: candidate,
                        pinyin: pinyin,
                        pinyinBytes: pinyinBytes,
                        pinyinMask: LocalLLMPostProcessor.asciiLowercaseLetterMask(pinyinBytes)
                    ))
                }
                byLength.append(row)
            }
            self.windowsByLength = byLength
        }

        func window(start: Int, length: Int) -> PrecomputedCJKWindow? {
            let lengthIndex = length - 2
            guard lengthIndex >= 0,
                  lengthIndex < windowsByLength.count,
                  start >= 0,
                  start < windowsByLength[lengthIndex].count
            else {
                return nil
            }
            return windowsByLength[lengthIndex][start]
        }
    }

    private struct UtteranceVocabularyAnalysis {
        let fullNSRange: NSRange
        let hasASCIIAlphanumerics: Bool
        let whitespaceRanges: [Range<String.Index>]
        let whitespaceTokenCodeKeys: [String]
        let cjkSpans: [PrecomputedCJKSpan]
        let latinRanges: [Range<String.Index>]
        let latinTokens: [String]
        let latinMetaphoneKeys: [Set<String>]

        init(text: String, index: CompiledVocabularyIndex) {
            self.fullNSRange = NSRange(text.startIndex..<text.endIndex, in: text)
            self.hasASCIIAlphanumerics = text.utf8.contains { byte in
                (byte >= 48 && byte <= 57)
                    || (byte >= 65 && byte <= 90)
                    || (byte >= 97 && byte <= 122)
            }

            if index.hasCodeEntries {
                let ranges = LocalLLMPostProcessor.whitespaceTokenRanges(in: text)
                self.whitespaceRanges = ranges
                self.whitespaceTokenCodeKeys = ranges.map { range in
                    LocalLLMPostProcessor.codeVocabularyKey(for: String(text[range]))
                }
            } else {
                self.whitespaceRanges = []
                self.whitespaceTokenCodeKeys = []
            }

            if index.hasChineseEntries || index.hasTransliterationEntries {
                self.cjkSpans = LocalLLMPostProcessor.cjkTokenRanges(in: text).map { tokenRange in
                    PrecomputedCJKSpan(characters: Array(text[tokenRange]))
                }
            } else {
                self.cjkSpans = []
            }

            if index.hasNearSoundEntries {
                let ranges = LocalLLMPostProcessor.latinTokenRanges(in: text)
                let tokens = ranges.map { String(text[$0]).lowercased() }
                self.latinRanges = ranges
                self.latinTokens = tokens
                self.latinMetaphoneKeys = tokens.map(LocalLLMPostProcessor.doubleMetaphoneKeys(for:))
            } else {
                self.latinRanges = []
                self.latinTokens = []
                self.latinMetaphoneKeys = []
            }
        }
    }

    private final class PinyinMemoCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: String] = [:]
        private let maxEntries = 4096
        private var transformCount = 0

        func pinyin(for text: String) -> String {
            lock.lock()
            if let cached = storage[text] {
                lock.unlock()
                return cached
            }
            lock.unlock()

            let mutable = NSMutableString(string: text)
            CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
            CFStringTransform(mutable, nil, kCFStringTransformStripCombiningMarks, false)
            let computed = String(mutable)
                .lowercased()
                .filter { character in
                    character >= "a" && character <= "z"
                }

            lock.lock()
            if storage.count >= maxEntries {
                storage.removeAll(keepingCapacity: true)
            }
            storage[text] = computed
            transformCount += 1
            lock.unlock()
            return computed
        }

        func clear() {
            lock.lock()
            storage.removeAll()
            lock.unlock()
        }

        var debugTransformCount: Int {
            lock.lock()
            defer { lock.unlock() }
            return transformCount
        }
    }

    private static let pinyinCache = PinyinMemoCache()

    static var debugPinyinTransformCount: Int {
        pinyinCache.debugTransformCount
    }

    static func clearVocabularyCachesForTesting() {
        CompiledVocabularyIndex.clearCache()
        pinyinCache.clear()
    }

    private static func safeVocabularyCandidates(in text: String, vocabulary: String) -> [VocabularyCandidate] {
        let index = CompiledVocabularyIndex.cached(for: vocabulary)
        guard !index.safeEntries.isEmpty else { return [] }
        let analysis = UtteranceVocabularyAnalysis(text: text, index: index)
        return safeVocabularyCandidates(in: text, index: index, analysis: analysis)
    }

    private static func safeVocabularyCandidates(
        in text: String,
        index: CompiledVocabularyIndex,
        analysis: UtteranceVocabularyAnalysis
    ) -> [VocabularyCandidate] {
        guard !index.safeEntries.isEmpty else { return [] }
        var candidates: [VocabularyCandidate] = []
        var seen = Set<VocabularyCandidateKey>()

        for entry in index.safeEntries {
            let phrase = entry.phrase
            let matches: [String]
            switch entry {
            case .alias(let aliasEntry):
                matches = aliasVocabularyMatches(for: aliasEntry, in: text, analysis: analysis)
            case .code(let codeEntry):
                matches = codeVocabularyMatches(for: codeEntry, in: text, analysis: analysis)
            case .latin(let latinEntry):
                matches = latinVocabularyMatches(for: latinEntry, in: text, analysis: analysis)
            case .chinese(let chineseEntry):
                matches = chineseVocabularyMatches(for: chineseEntry, analysis: analysis)
            }

            for match in matches where match != phrase && !isInsideExactVocabularyPhrase(match, phrase: phrase, text: text) {
                let key = VocabularyCandidateKey(source: match, target: phrase)
                guard !seen.contains(key) else { continue }
                seen.insert(key)
                candidates.append(VocabularyCandidate(source: match, target: phrase))
            }
        }

        return candidates
    }

    private static func isInsideExactVocabularyPhrase(_ match: String, phrase: String, text: String) -> Bool {
        guard !match.isEmpty, !phrase.isEmpty, match != phrase else { return false }
        var phraseSearchStart = text.startIndex

        while let phraseRange = text.range(of: phrase, range: phraseSearchStart..<text.endIndex) {
            var matchSearchStart = phraseRange.lowerBound
            while let matchRange = text.range(of: match, range: matchSearchStart..<phraseRange.upperBound) {
                if phraseRange.lowerBound <= matchRange.lowerBound && matchRange.upperBound <= phraseRange.upperBound {
                    return true
                }
                matchSearchStart = matchRange.upperBound
            }
            phraseSearchStart = phraseRange.upperBound
        }

        return false
    }

    private static func hintVocabularyCandidates(
        in text: String,
        index: CompiledVocabularyIndex,
        analysis: UtteranceVocabularyAnalysis,
        safeCandidates: [VocabularyCandidate]
    ) -> [VocabularyCandidate] {
        guard !index.hintEntries.isEmpty else { return [] }
        var candidates: [VocabularyCandidate] = []
        var seen = Set<VocabularyCandidateKey>()
        let safeKeys = Set(safeCandidates.map {
            VocabularyCandidateKey(source: $0.source, target: $0.target)
        })

        for entry in index.hintEntries {
            let matches = latinNearSoundMatches(for: entry, in: text, analysis: analysis)
                + chineseTransliterationMatches(for: entry, analysis: analysis)
            for match in matches where match != entry.phrase {
                let key = VocabularyCandidateKey(source: match, target: entry.phrase)
                guard !seen.contains(key), !safeKeys.contains(key) else { continue }
                seen.insert(key)
                candidates.append(VocabularyCandidate(source: match, target: entry.phrase))
            }
        }

        return candidates
    }

    private static func mergeCandidates(_ candidates: [VocabularyCandidate]) -> [VocabularyCandidate] {
        var merged: [VocabularyCandidate] = []
        var seen = Set<VocabularyCandidateKey>()
        for candidate in candidates where candidate.source != candidate.target {
            let key = VocabularyCandidateKey(source: candidate.source, target: candidate.target)
            guard !seen.contains(key) else { continue }
            seen.insert(key)
            merged.append(candidate)
        }
        return merged
    }

    private static func vocabularyPhrases(from vocabulary: String) -> [String] {
        VocabularyStore.canonicalTerms(from: vocabulary)
    }

    private static func isPureASCIIWithAlphanumeric(_ text: String) -> Bool {
        var hasAlphanumeric = false
        for scalar in text.unicodeScalars {
            guard scalar.isASCII else { return false }
            if CharacterSet.alphanumerics.contains(scalar) {
                hasAlphanumeric = true
            }
        }
        return hasAlphanumeric
    }

    private static func aliasVocabularyMatches(
        for entry: CompiledVocabularyIndex.AliasEntry,
        in text: String,
        analysis: UtteranceVocabularyAnalysis
    ) -> [String] {
        if entry.isLatinBoundary && !analysis.hasASCIIAlphanumerics {
            return []
        }
        guard let regex = entry.regex else { return [] }
        return regex.matches(in: text, options: [], range: analysis.fullNSRange).compactMap { match in
            guard let matchRange = Range(match.range, in: text) else { return nil }
            return String(text[matchRange])
        }
    }

    private static func isLatinVocabularyPhrase(_ phrase: String) -> Bool {
        phrase.unicodeScalars.allSatisfy { scalar in
            CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII
        }
    }

    private static func isCodeVocabularyPhrase(_ phrase: String) -> Bool {
        phrase.unicodeScalars.contains { scalar in
            CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII
        } && phrase.unicodeScalars.contains { scalar in
            codeVocabularySeparators.contains(Character(scalar))
        }
    }

    private static func isChineseVocabularyPhrase(_ phrase: String) -> Bool {
        phrase.count >= 2 && phrase.unicodeScalars.contains(where: isCJKScalar)
    }

    private static func isLatinHintVocabularyPhrase(_ phrase: String) -> Bool {
        var hasAlphanumeric = false
        for character in phrase {
            if character.isWhitespace { continue }
            guard isASCIIAlphanumeric(character) else { return false }
            hasAlphanumeric = true
        }
        return hasAlphanumeric
    }

    private static func codeVocabularyMatches(
        for entry: CompiledVocabularyIndex.CodeEntry,
        in text: String,
        analysis: UtteranceVocabularyAnalysis
    ) -> [String] {
        let ranges = analysis.whitespaceRanges
        guard !ranges.isEmpty else { return [] }
        let tokenKeys = analysis.whitespaceTokenCodeKeys
        let targetKey = entry.targetKey
        let targetCount = targetKey.count

        var matches: [String] = []
        for startIndex in ranges.indices {
            let endLimit = min(ranges.count - 1, startIndex + entry.maxWindow - 1)
            var runningKey = ""
            runningKey.reserveCapacity(targetCount + 16)
            for endIndex in startIndex...endLimit {
                runningKey += tokenKeys[endIndex]
                if runningKey.count > targetCount {
                    break
                }
                guard runningKey == targetKey else { continue }
                let range = ranges[startIndex].lowerBound..<ranges[endIndex].upperBound
                let candidate = String(text[range])
                guard candidate != entry.phrase else { continue }
                matches.append(candidate)
            }
        }
        return matches
    }

    private static func whitespaceTokenRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, text[index].isWhitespace {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { break }
            let start = index
            while index < text.endIndex, !text[index].isWhitespace {
                index = text.index(after: index)
            }
            ranges.append(start..<index)
        }
        return ranges
    }

    private static func phraseCodeComponentCount(_ phrase: String) -> Int {
        phrase
            .split { character in
                !character.isLetter && !character.isNumber
            }
            .count
    }

    private static func codeVocabularyKey(for text: String) -> String {
        text
            .lowercased()
            .replacingOccurrences(of: "点", with: "")
            .replacingOccurrences(of: "斜杠", with: "")
            .filter { character in
                character.isLetter || character.isNumber
            }
    }

    private static func latinVocabularyMatches(
        for entry: CompiledVocabularyIndex.LatinEntry,
        in text: String,
        analysis: UtteranceVocabularyAnalysis
    ) -> [String] {
        guard analysis.hasASCIIAlphanumerics else { return [] }
        return entry.regex.matches(in: text, options: [], range: analysis.fullNSRange).compactMap { match in
            guard let matchRange = Range(match.range, in: text) else { return nil }
            return String(text[matchRange])
        }
    }

    private static func latinNearSoundMatches(
        for entry: CompiledVocabularyIndex.HintEntry,
        in text: String,
        analysis: UtteranceVocabularyAnalysis
    ) -> [String] {
        guard let targetKeys = entry.nearSoundTargetKeys else { return [] }
        let windowSize = entry.phraseTokenCount
        let ranges = analysis.latinRanges
        guard ranges.count >= windowSize else { return [] }

        let tokens = analysis.latinTokens
        let metaphoneKeys = analysis.latinMetaphoneKeys
        var matches: [String] = []
        for startIndex in 0...(ranges.count - windowSize) {
            var phoneticMatch = true
            for offset in 0..<windowSize {
                if metaphoneKeys[startIndex + offset].isDisjoint(with: targetKeys[offset]) {
                    phoneticMatch = false
                    break
                }
            }
            guard phoneticMatch else { continue }

            let endIndex = startIndex + windowSize - 1
            let candidateComparableKey = tokens[startIndex...endIndex].joined()
            guard candidateComparableKey != entry.comparableKey else { continue }

            let range = ranges[startIndex].lowerBound..<ranges[endIndex].upperBound
            matches.append(String(text[range]))
        }
        return matches
    }

    private static func chineseTransliterationMatches(
        for entry: CompiledVocabularyIndex.HintEntry,
        analysis: UtteranceVocabularyAnalysis
    ) -> [String] {
        guard entry.transliterationTargetKey != nil else { return [] }
        let targetBytes = entry.transliterationTargetBytes
        let targetMask = entry.transliterationTargetMask
        let distanceLimit = entry.transliterationDistanceLimit

        var matches: [String] = []
        for span in analysis.cjkSpans {
            for row in span.windowsByLength {
                for window in row {
                    guard window.pinyinBytes.count >= 4,
                          abs(window.pinyinBytes.count - targetBytes.count) <= distanceLimit,
                          asciiLetterMaskLowerBound(window.pinyinMask, targetMask) <= distanceLimit,
                          asciiLevenshteinDistance(window.pinyinBytes, targetBytes, maxDistance: distanceLimit) <= distanceLimit
                    else {
                        continue
                    }
                    matches.append(window.text)
                }
            }
        }
        return matches
    }

    private static func chineseVocabularyMatches(
        for entry: CompiledVocabularyIndex.ChineseEntry,
        analysis: UtteranceVocabularyAnalysis
    ) -> [String] {
        var matches: [String] = []
        var seen = Set<String>()
        let entryMask = entry.phrasePinyinMask
        for span in analysis.cjkSpans {
            var startIndex = 0
            while startIndex < span.characterCount {
                var matched = false
                let maxWindow = min(chinesePinyinMaximumWindowSize, span.characterCount - startIndex)

                for windowSize in entry.orderedWindowSizes where windowSize <= maxWindow {
                    guard let window = span.window(start: startIndex, length: windowSize),
                          window.text != entry.phrase,
                          !window.pinyinBytes.isEmpty
                    else {
                        continue
                    }
                    let limit = chinesePinyinDistanceLimit(
                        candidateLength: window.pinyinBytes.count,
                        phraseLength: entry.phrasePinyinBytes.count
                    )
                    guard abs(window.pinyinBytes.count - entry.phrasePinyinBytes.count) <= limit,
                          asciiLetterMaskLowerBound(window.pinyinMask, entryMask) <= limit,
                          asciiLevenshteinDistance(window.pinyinBytes, entry.phrasePinyinBytes, maxDistance: limit) <= limit
                    else {
                        continue
                    }

                    if !seen.contains(window.text) {
                        seen.insert(window.text)
                        matches.append(window.text)
                    }
                    startIndex += windowSize
                    matched = true
                    break
                }

                if !matched {
                    startIndex += 1
                }
            }
        }
        return matches
    }

    private static func chinesePinyinWindowSizes(upTo maxWindow: Int, preferredSize: Int) -> [Int] {
        Array(1...maxWindow).sorted { lhs, rhs in
            let lhsDistance = abs(lhs - preferredSize)
            let rhsDistance = abs(rhs - preferredSize)
            if lhsDistance != rhsDistance {
                return lhsDistance < rhsDistance
            }
            return lhs > rhs
        }
    }

    private static func latinVocabularyTokens(in text: String) -> [String] {
        latinTokenRanges(in: text).map { range in
            String(text[range]).lowercased()
        }
    }

    private static func latinTokenRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, !isASCIIAlphanumeric(text[index]) {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { break }
            let start = index
            while index < text.endIndex, isASCIIAlphanumeric(text[index]) {
                index = text.index(after: index)
            }
            ranges.append(start..<index)
        }
        return ranges
    }

    private static func cjkTokenRanges(in text: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        var index = text.startIndex
        while index < text.endIndex {
            while index < text.endIndex, !text[index].unicodeScalars.contains(where: isCJKScalar) {
                index = text.index(after: index)
            }
            guard index < text.endIndex else { break }
            let start = index
            while index < text.endIndex, text[index].unicodeScalars.contains(where: isCJKScalar) {
                index = text.index(after: index)
            }
            ranges.append(start..<index)
        }
        return ranges
    }

    private static func latinComparableKey(for tokens: [String]) -> String {
        tokens.joined().filter { isASCIIAlphanumeric($0) }
    }

    private static func englishTransliterationKey(for token: String) -> String {
        var key = token.lowercased().filter { $0 >= "a" && $0 <= "z" }
        if key.hasSuffix("r"), key.count > 4 {
            key.removeLast()
        }
        return key
            .replacingOccurrences(of: "ph", with: "f")
            .replacingOccurrences(of: "ck", with: "k")
            .replacingOccurrences(of: "qu", with: "kw")
    }

    private static func doubleMetaphonePhraseMatches(
        _ candidateTokens: [String],
        targetKeys: [Set<String>]
    ) -> Bool {
        guard candidateTokens.count == targetKeys.count else { return false }
        for (candidateToken, targetTokenKeys) in zip(candidateTokens, targetKeys) {
            let candidateTokenKeys = doubleMetaphoneKeys(for: candidateToken)
            guard !candidateTokenKeys.isDisjoint(with: targetTokenKeys) else { return false }
        }
        return true
    }

    private static func doubleMetaphoneKeys(for token: String) -> Set<String> {
        let letters = Array(token.uppercased().filter { $0 >= "A" && $0 <= "Z" })
        guard !letters.isEmpty else { return [] }

        var output = ""
        var index = 0

        while index < letters.count {
            let character = letters[index]
            let previous = index > 0 ? letters[index - 1] : "\0"
            let next = index + 1 < letters.count ? letters[index + 1] : "\0"
            let next2 = index + 2 < letters.count ? letters[index + 2] : "\0"

            switch character {
            case "A", "E", "I", "O", "U", "Y":
                if index == 0 {
                    appendPhoneticCode("A", to: &output)
                }
                index += 1
            case "B":
                appendPhoneticCode("P", to: &output)
                index += next == "B" ? 2 : 1
            case "C":
                if next == "H" {
                    appendPhoneticCode("X", to: &output)
                    index += 2
                } else if next == "I", next2 == "A" {
                    appendPhoneticCode("X", to: &output)
                    index += 3
                } else if ["I", "E", "Y"].contains(next) {
                    appendPhoneticCode("S", to: &output)
                    index += 2
                } else {
                    appendPhoneticCode("K", to: &output)
                    index += ["C", "K", "Q"].contains(next) ? 2 : 1
                }
            case "D":
                if next == "G", ["I", "E", "Y"].contains(next2) {
                    appendPhoneticCode("J", to: &output)
                    index += 3
                } else {
                    appendPhoneticCode("T", to: &output)
                    index += next == "D" ? 2 : 1
                }
            case "F":
                appendPhoneticCode("F", to: &output)
                index += next == "F" ? 2 : 1
            case "G":
                if next == "H" {
                    if index > 0, isEnglishVowel(previous) {
                        index += 2
                    } else {
                        appendPhoneticCode("K", to: &output)
                        index += 2
                    }
                } else if next == "N" {
                    appendPhoneticCode("N", to: &output)
                    index += 2
                } else if ["I", "E", "Y"].contains(next) {
                    appendPhoneticCode("J", to: &output)
                    index += 2
                } else {
                    appendPhoneticCode("K", to: &output)
                    index += next == "G" ? 2 : 1
                }
            case "H":
                if (index == 0 || !isEnglishVowel(previous)), isEnglishVowel(next) {
                    appendPhoneticCode("H", to: &output)
                }
                index += 1
            case "J":
                appendPhoneticCode("J", to: &output)
                index += next == "J" ? 2 : 1
            case "K":
                if previous != "C" {
                    appendPhoneticCode("K", to: &output)
                }
                index += next == "K" ? 2 : 1
            case "L":
                appendPhoneticCode("L", to: &output)
                index += next == "L" ? 2 : 1
            case "M":
                appendPhoneticCode("M", to: &output)
                index += next == "M" ? 2 : 1
            case "N":
                appendPhoneticCode("N", to: &output)
                index += next == "N" ? 2 : 1
            case "P":
                if next == "H" {
                    appendPhoneticCode("F", to: &output)
                    index += 2
                } else {
                    appendPhoneticCode("P", to: &output)
                    index += next == "P" ? 2 : 1
                }
            case "Q":
                appendPhoneticCode("K", to: &output)
                index += next == "Q" ? 2 : 1
            case "R":
                appendPhoneticCode("R", to: &output)
                index += next == "R" ? 2 : 1
            case "S":
                if next == "H" {
                    appendPhoneticCode("X", to: &output)
                    index += 2
                } else if (next == "I" && ["A", "O"].contains(next2)) {
                    appendPhoneticCode("X", to: &output)
                    index += 3
                } else {
                    appendPhoneticCode("S", to: &output)
                    index += next == "S" ? 2 : 1
                }
            case "T":
                if next == "H" {
                    appendPhoneticCode("0", to: &output)
                    index += 2
                } else if next == "I", ["A", "O"].contains(next2) {
                    appendPhoneticCode("X", to: &output)
                    index += 3
                } else if next == "C", next2 == "H" {
                    index += 3
                } else {
                    appendPhoneticCode("T", to: &output)
                    index += next == "T" ? 2 : 1
                }
            case "V":
                appendPhoneticCode("F", to: &output)
                index += next == "V" ? 2 : 1
            case "W":
                if next == "R" {
                    index += 1
                } else {
                    if isEnglishVowel(next) {
                        appendPhoneticCode("W", to: &output)
                    }
                    index += 1
                }
            case "X":
                if index == 0 {
                    appendPhoneticCode("S", to: &output)
                } else {
                    appendPhoneticCode("K", to: &output)
                    appendPhoneticCode("S", to: &output)
                }
                index += 1
            case "Z":
                appendPhoneticCode("S", to: &output)
                index += next == "Z" ? 2 : 1
            default:
                index += 1
            }
        }

        return output.isEmpty ? [] : [output]
    }

    private static func appendPhoneticCode(_ code: String, to output: inout String) {
        guard output.last != code.last else { return }
        output.append(code)
    }

    private static func isEnglishVowel(_ character: Character) -> Bool {
        ["A", "E", "I", "O", "U", "Y"].contains(character)
    }

    private static func isASCIIAlphanumeric(_ character: Character) -> Bool {
        character.unicodeScalars.allSatisfy { scalar in
            scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)
        }
    }

    private static func chinesePinyinDistanceLimit(
        candidateLength: Int,
        phraseLength: Int
    ) -> Int {
        let maxLength = max(candidateLength, phraseLength)
        guard maxLength >= 9 else {
            return max(1, maxLength / 4)
        }
        return max(1, Int((Double(maxLength) * 0.25).rounded(.up)))
    }

    private static func pinyinKey(for text: String) -> String {
        pinyinCache.pinyin(for: text)
    }

    private static func asciiLowercaseLetterMask(_ bytes: [UInt8]) -> UInt32 {
        var mask: UInt32 = 0
        for byte in bytes where byte >= 97 && byte <= 122 {
            mask |= 1 << UInt32(byte - 97)
        }
        return mask
    }

    @inline(__always)
    private static func asciiLetterMaskLowerBound(_ leftMask: UInt32, _ rightMask: UInt32) -> Int {
        max((leftMask & ~rightMask).nonzeroBitCount, (rightMask & ~leftMask).nonzeroBitCount)
    }

    private static func asciiLevenshteinDistance(
        _ left: [UInt8],
        _ right: [UInt8],
        maxDistance: Int = Int.max
    ) -> Int {
        let leftCount = left.count
        let rightCount = right.count
        guard leftCount > 0 else { return rightCount }
        guard rightCount > 0 else { return leftCount }
        if maxDistance < Int.max, abs(leftCount - rightCount) > maxDistance {
            return maxDistance + 1
        }

        let rowWidth = rightCount + 1
        return withUnsafeTemporaryAllocation(of: Int.self, capacity: rowWidth * 2) { buffer in
            var prevOffset = 0
            var currOffset = rowWidth
            for j in 0...rightCount {
                buffer[j] = j
            }

            let infinity = maxDistance < Int.max ? (maxDistance + 1) : (leftCount + rightCount + 1)
            for i in 1...leftCount {
                let leftByte = left[i - 1]
                buffer[currOffset] = i

                let bandStart = maxDistance < Int.max ? max(1, i - maxDistance) : 1
                let bandEnd = maxDistance < Int.max ? min(rightCount, i + maxDistance) : rightCount
                if bandStart > 1 {
                    buffer[currOffset + bandStart - 1] = infinity
                }
                if bandEnd < rightCount {
                    buffer[currOffset + bandEnd + 1] = infinity
                }

                var rowMin = i
                if bandStart <= bandEnd {
                    for j in bandStart...bandEnd {
                        let cost = leftByte == right[j - 1] ? 0 : 1
                        let del = buffer[prevOffset + j] + 1
                        let ins = buffer[currOffset + j - 1] + 1
                        let sub = buffer[prevOffset + j - 1] + cost
                        let best = min(del, min(ins, sub))
                        buffer[currOffset + j] = best
                        if best < rowMin {
                            rowMin = best
                        }
                    }
                }
                if maxDistance < Int.max, rowMin > maxDistance {
                    return maxDistance + 1
                }
                swap(&prevOffset, &currOffset)
            }

            return buffer[prevOffset + rightCount]
        }
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(Int(scalar.value))
    }

    private static func cjkCharacterCount(in text: String) -> Int {
        text.reduce(0) { count, character in
            character.unicodeScalars.contains(where: isCJKScalar) ? count + 1 : count
        }
    }

    static func applyPunctuationStyle(
        to text: String,
        style: PunctuationStyle
    ) -> String {
        switch style {
        case .complete:
            return text
        case .omitFinal:
            return removeFinalPunctuation(from: text)
        case .spaces:
            return replacePunctuationWithSpaces(in: text)
        case .questionMarksOnly:
            return keepQuestionMarksOnly(in: text)
        }
    }

    private static func removeFinalPunctuation(from text: String) -> String {
        var output = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while let last = output.last, finalPunctuationCharacters.contains(last) {
            output.removeLast()
            output = output.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return output
    }

    private static func replacePunctuationWithSpaces(in text: String) -> String {
        let replaced = text.map { character in
            spaceReplacementPunctuationCharacters.contains(character) ? " " : String(character)
        }.joined()
        return replaced
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func keepQuestionMarksOnly(in text: String) -> String {
        let characters = Array(text)
        let replaced = characters.indices.map { index in
            let character = characters[index]
            if questionMarkCharacters.contains(character) {
                return String(character)
            }
            if character == "." {
                return shouldPreserveDot(in: characters, at: index) ? "." : " "
            }
            return removablePunctuationCharacters.contains(character) ? " " : String(character)
        }.joined()
        return normalizeSpacingAroundQuestionMarks(in: replaced)
    }

    private static func shouldPreserveDot(in characters: [Character], at index: Int) -> Bool {
        guard index > characters.startIndex,
              index < characters.index(before: characters.endIndex)
        else {
            return false
        }
        return isASCIIAlphanumeric(characters[characters.index(before: index)])
            && isASCIIAlphanumeric(characters[characters.index(after: index)])
    }

    private static func normalizeSpacingAroundQuestionMarks(in text: String) -> String {
        text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .replacingOccurrences(of: " ?", with: "?")
            .replacingOccurrences(of: " ？", with: "？")
    }

    private static func cleanResponse(_ response: String) -> String {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)

        if let finalText = finalAnswerFromThinkingResponse(text) {
            text = finalText
        } else {
            while let start = text.range(of: "<think>"),
                  let end = text.range(of: "</think>", range: start.upperBound..<text.endIndex) {
                text.removeSubrange(start.lowerBound..<end.upperBound)
                text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        text = stripCodeFence(text)
        text = stripFinalAnswerLabel(text)
        text = stripTranscriptTagWrapper(text)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func finalAnswerFromThinkingResponse(_ response: String) -> String? {
        if let marker = response.range(
            of: "</think>",
            options: [.caseInsensitive, .backwards]
        ) {
            let finalText = response[marker.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return finalText.isEmpty ? nil : finalText
        }

        guard !containsUnclosedReasoning(response) else {
            return nil
        }

        for label in finalAnswerLabels {
            if let marker = response.range(
                of: label,
                options: [.caseInsensitive, .backwards]
            ) {
                let finalText = response[marker.upperBound...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !finalText.isEmpty {
                    return finalText
                }
            }
        }

        return nil
    }

    private static func containsUnclosedReasoning(_ response: String) -> Bool {
        let lowercasedResponse = response.lowercased()
        return lowercasedResponse.contains("<think>")
            || lowercasedResponse.contains("thinking process:")
            || lowercasedResponse.contains("思考过程：")
            || lowercasedResponse.contains("思考:")
            || lowercasedResponse.contains("思考：")
    }

    private static func stripCodeFence(_ response: String) -> String {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("```") else {
            return text
        }

        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        if lines.count >= 2 {
            text = lines.dropFirst().joined(separator: "\n")
            if text.hasSuffix("```") {
                text = String(text.dropLast(3))
            }
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func stripFinalAnswerLabel(_ response: String) -> String {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        for label in finalAnswerLabels {
            if text.range(of: label, options: [.caseInsensitive])?.lowerBound == text.startIndex {
                text.removeSubrange(text.startIndex..<text.index(text.startIndex, offsetBy: label.count))
                return text.trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return text
    }

    private static func stripTranscriptTagWrapper(_ response: String) -> String {
        let text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercased = text.lowercased()
        let openTag = "<transcript>"
        let closeTag = "</transcript>"
        guard lowercased.hasPrefix(openTag), lowercased.hasSuffix(closeTag) else {
            return text
        }
        let innerStart = text.index(text.startIndex, offsetBy: openTag.count)
        let innerEnd = text.index(text.endIndex, offsetBy: -closeTag.count)
        guard innerStart <= innerEnd else { return text }
        let inner = String(text[innerStart..<innerEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
        let lowercasedInner = inner.lowercased()
        guard !lowercasedInner.contains(openTag), !lowercasedInner.contains(closeTag) else {
            return text
        }
        return inner
    }

    static func isUsableCorrection(
        _ corrected: String,
        original: String,
        allowEmpty: Bool = false,
        recentDictationContext: String = "",
        environmentContext: String = "",
        selectedText: String = "",
        translationLanguage: String = ""
    ) -> Bool {
        let output = corrected.trimmingCharacters(in: .whitespacesAndNewlines)
        if output.isEmpty {
            return allowEmpty
        }
        guard output.count <= max(original.count * 3, original.count + 120) else { return false }

        let lowercasedOutput = output.lowercased()
        guard !blockedResponsePrefixes.contains(where: { lowercasedOutput.hasPrefix($0) }) else { return false }
        guard !blockedResponseFragments.contains(where: { lowercasedOutput.contains($0) }) else { return false }
        guard !looksLikeMultiRoutePromptLeak(lowercasedOutput) else { return false }
        guard !containsEnvironmentContextLeak(
            output: output,
            original: original,
            environmentContext: environmentContext
        ) else {
            return false
        }
        guard !containsRecentDictationContextLeak(
            output: output,
            original: original,
            recentDictationContext: recentDictationContext,
            selectedText: selectedText,
            translationLanguage: translationLanguage
        ) else {
            return false
        }
        return true
    }

    static func containsEnvironmentContextLeak(
        output: String,
        original: String,
        environmentContext: String
    ) -> Bool {
        let lowercasedOutput = output.lowercased()
        let lowercasedOriginal = original.lowercased()
        let promptSectionMarkers = [
            "# 当前环境",
            "# 最近口述上下文",
            "# 可能的 asr 误识别映射"
        ]
        if promptSectionMarkers.contains(where: { lowercasedOutput.contains($0) && !lowercasedOriginal.contains($0) }) {
            return true
        }

        let trimmedEnv = environmentContext.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedEnv.isEmpty else { return false }

        let lowercasedEnv = trimmedEnv.lowercased()
        let fieldMarkers = [
            "current_time:",
            "frontmost_app:",
            "window_title:",
            "weekday:",
            "timezone:",
            "current_time",
            "frontmost_app",
            "window_title"
        ]
        return fieldMarkers.contains { marker in
            lowercasedEnv.contains(marker)
                && lowercasedOutput.contains(marker)
                && !lowercasedOriginal.contains(marker)
        }
    }

    static func containsRecentDictationContextLeak(
        output: String,
        original: String,
        recentDictationContext: String,
        selectedText: String = "",
        translationLanguage: String = ""
    ) -> Bool {
        let trimmedHistory = recentDictationContext.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedHistory.isEmpty else { return false }

        let outputChars = normalizedSpokenCharacters(output)
        guard !outputChars.isEmpty else { return false }

        let allowedSourceText = selectedText.isEmpty ? original : "\(original)\n\(selectedText)"
        let allowedSourceChars = normalizedSpokenCharacters(allowedSourceText)
        let novelOutputChars = subtractCharacters(outputChars, removing: allowedSourceChars)
        let historyEntries = splitRecentDictationEntries(trimmedHistory)
        let isStandardDictation = selectedText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && translationLanguage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        for entry in historyEntries {
            let entryChars = normalizedSpokenCharacters(entry)
            guard entryChars.count >= 4 else { continue }

            let match = longestCommonSubstring(outputChars, entryChars)
            if match.count >= 4 {
                let sourceOverlap = longestCommonSubstring(match, allowedSourceChars).count
                let isNovelMatch = sourceOverlap * 2 < match.count

                let cjkCount = match.reduce(0) { count, character in
                    character.unicodeScalars.contains(where: isCJKScalar) ? count + 1 : count
                }
                let isMultiWordLatinMatch = cjkCount == 0
                    && containsMultiWordMatch(in: entry, normalizedMatch: match)

                if isNovelMatch {
                    if cjkCount >= 6 {
                        return true
                    }

                    let isFullEntry = match.count == entryChars.count
                    let entryWordCount = entry
                        .split(whereSeparator: { $0.isWhitespace || $0.isPunctuation })
                        .count
                    if isFullEntry, match.count >= 6, cjkCount >= 4 || entryWordCount >= 2 {
                        return true
                    }

                    if cjkCount == 0,
                       match.count >= 12,
                       isMultiWordLatinMatch {
                        return true
                    }
                }

                if isStandardDictation,
                   allowedSourceChars.count >= 4,
                   cjkCount >= 4 || isMultiWordLatinMatch,
                   match.count * 5 >= outputChars.count * 4,
                   sourceOverlap * 4 < outputChars.count,
                   sharedCharacterRatio(outputChars, allowedSourceChars) < 0.25 {
                    return true
                }
            }

            if isStandardDictation,
               novelOutputChars.count >= 6,
               sharedCharacterRatio(novelOutputChars, entryChars) >= 0.60 {
                let novelMatch = longestCommonSubstring(novelOutputChars, entryChars)
                let novelCJKCount = novelMatch.reduce(0) { count, character in
                    character.unicodeScalars.contains(where: isCJKScalar) ? count + 1 : count
                }
                if novelCJKCount >= 3 {
                    return true
                }
                if novelCJKCount == 0,
                   novelOutputChars.count >= 14,
                   outputChars.count >= allowedSourceChars.count + 10,
                   containsMultiWordMatch(in: entry, normalizedMatch: novelMatch) {
                    return true
                }
            }
        }

        return false
    }

    private static func subtractCharacters(_ lhs: [Character], removing rhs: [Character]) -> [Character] {
        guard !rhs.isEmpty else { return lhs }
        var counts: [Character: Int] = [:]
        counts.reserveCapacity(rhs.count)
        for ch in rhs {
            counts[ch, default: 0] += 1
        }
        var remaining: [Character] = []
        remaining.reserveCapacity(lhs.count)
        for ch in lhs {
            if let count = counts[ch], count > 0 {
                counts[ch] = count - 1
            } else {
                remaining.append(ch)
            }
        }
        return remaining
    }

    private static func splitRecentDictationEntries(_ history: String) -> [String] {
        history
            .replacingOccurrences(of: "\n---\n", with: "\n")
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0 != "---" }
    }

    private static func normalizedSpokenCharacters(_ text: String) -> [Character] {
        var result: [Character] = []
        result.reserveCapacity(text.count)
        for ch in text {
            guard ch.isLetter || ch.isNumber else { continue }
            for lowered in String(ch).lowercased() {
                result.append(lowered)
            }
        }
        return result
    }

    private static func longestCommonSubstring(_ lhs: [Character], _ rhs: [Character]) -> [Character] {
        guard !lhs.isEmpty, !rhs.isEmpty else { return [] }
        var previous = Array(repeating: 0, count: rhs.count + 1)
        var current = Array(repeating: 0, count: rhs.count + 1)
        var bestLength = 0
        var bestEndIndex = 0

        for i in 0..<lhs.count {
            let leftChar = lhs[i]
            for j in 0..<rhs.count {
                if leftChar == rhs[j] {
                    let length = previous[j] + 1
                    current[j + 1] = length
                    if length > bestLength {
                        bestLength = length
                        bestEndIndex = i + 1
                    }
                } else {
                    current[j + 1] = 0
                }
            }
            swap(&previous, &current)
            for j in 0...rhs.count {
                current[j] = 0
            }
        }

        guard bestLength > 0 else { return [] }
        return Array(lhs[(bestEndIndex - bestLength)..<bestEndIndex])
    }

    private static func containsMultiWordMatch(in rawEntry: String, normalizedMatch: [Character]) -> Bool {
        guard !normalizedMatch.isEmpty else { return false }
        var normalizedChars: [Character] = []
        var rawIndices: [String.Index] = []
        normalizedChars.reserveCapacity(rawEntry.count)
        rawIndices.reserveCapacity(rawEntry.count)

        var index = rawEntry.startIndex
        while index < rawEntry.endIndex {
            let ch = rawEntry[index]
            if ch.isLetter || ch.isNumber {
                for lowered in String(ch).lowercased() {
                    normalizedChars.append(lowered)
                    rawIndices.append(index)
                }
            }
            index = rawEntry.index(after: index)
        }

        guard normalizedChars.count >= normalizedMatch.count else { return false }
        let limit = normalizedChars.count - normalizedMatch.count
        for start in 0...limit {
            var matched = true
            for offset in 0..<normalizedMatch.count {
                if normalizedChars[start + offset] != normalizedMatch[offset] {
                    matched = false
                    break
                }
            }
            if matched {
                let rawStart = rawIndices[start]
                let rawEnd = rawEntry.index(after: rawIndices[start + normalizedMatch.count - 1])
                let slice = rawEntry[rawStart..<rawEnd]
                let wordCount = slice.split(whereSeparator: { $0.isWhitespace || $0.isPunctuation }).count
                return wordCount >= 2
            }
        }
        return false
    }

    private static func sharedCharacterRatio(_ lhs: [Character], _ rhs: [Character]) -> Double {
        guard !lhs.isEmpty else { return 1 }
        var counts: [Character: Int] = [:]
        counts.reserveCapacity(rhs.count)
        for ch in rhs {
            counts[ch, default: 0] += 1
        }
        var shared = 0
        for ch in lhs {
            if let remaining = counts[ch], remaining > 0 {
                shared += 1
                counts[ch] = remaining - 1
            }
        }
        return Double(shared) / Double(lhs.count)
    }

    private static func isS1MiniEmptyOutputCandidate(_ text: String) -> Bool {
        let tokens = text
            .lowercased()
            .split { character in
                character.isWhitespace || character.isPunctuation
            }
            .map(String.init)
        guard !tokens.isEmpty else { return false }

        let fillers = Set(["um", "uh", "erm", "er", "hmm", "mm", "mhm"])
        return tokens.allSatisfy { fillers.contains($0) }
    }

    private static let finalAnswerLabels = [
        "Final Answer:",
        "Final answer:",
        "Final:",
        "Answer:",
        "最终答案：",
        "最终答案:",
        "最终正文：",
        "最终正文:",
        "校正后：",
        "校正后:",
        "输出：",
        "输出:"
    ]

    private static let blockedResponsePrefixes = [
        "thinking process:",
        "thinking:",
        "思考过程：",
        "思考：",
        "分析：",
        "原文：",
        "最终文本：",
        "校正后："
    ]

    private static let blockedResponseFragments = [
        "<think>",
        "</think>",
        "<context>",
        "</context>",
        "<recent_context>",
        "</recent_context>",
        "<glossary>",
        "</glossary>",
        "<transcript>",
        "</transcript>",
        "thinking process:",
        "only output final body text",
        "analyze the request",
        "specific vocabulary list",
        "asr correction",
        "output format:",
        "只输出最终正文",
        "原始转写：",
        "高置信度",
        "中置信度"
    ]

    private static func looksLikeMultiRoutePromptLeak(_ lowercasedOutput: String) -> Bool {
        let directInstructionMarkers = [
            "本次语音输入有多路 asr 识别结果",
            "请综合所有信号",
            "多路内容可能有重叠",
            "多路 asr 输入"
        ]
        if directInstructionMarkers.contains(where: { lowercasedOutput.contains($0) }) {
            return true
        }

        let hasMultipleProviderLabels = ["web", "android", "bage shuo", "叭哥说", "chatterfly"]
            .filter { lowercasedOutput.contains($0) }
            .count >= 2
        if lowercasedOutput.contains("识别结果") && hasMultipleProviderLabels {
            return true
        }

        let hasDoubaoProviderLabel = lowercasedOutput.contains("doubao web")
            || lowercasedOutput.contains("doubao android")
        return hasDoubaoProviderLabel && lowercasedOutput.contains("识别结果")
    }

    private static func now() -> TimeInterval {
        ProcessInfo.processInfo.systemUptime
    }

    private static func milliseconds(since start: TimeInterval) -> Int {
        Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
    }

    private static func deletingURL(for cacheURL: URL) -> URL {
        cacheURL
            .deletingLastPathComponent()
            .appendingPathComponent(".douvo-deleting-\(cacheURL.lastPathComponent)-\(UUID().uuidString)", isDirectory: true)
    }

    private static let finalPunctuationCharacters = Set<Character>("。！？.!?")
    private static let spaceReplacementPunctuationCharacters = Set<Character>("。！？；，、：；!?;,")
    private static let questionMarkCharacters = Set<Character>("？?")
    private static let removablePunctuationCharacters = Set<Character>("。！，、；：；!;,")
    private static let codeVocabularySeparators = Set<Character>("./_-")
    private static let chinesePinyinMaximumWindowSize = 4
}

private final class LocalLLMDownloadProgressReporter: @unchecked Sendable {
    private let stagingDirectory: URL
    private let onProgress: LocalLLMPostProcessor.ProgressHandler?
    private let logger: LocalLLMDownloadProgressLogger
    private let lock = NSLock()
    private var totalUnitCount: Int64 = 0
    private var lastReportedFraction: Double = 0
    private var samplingTask: Task<Void, Never>?

    init(
        repositoryID: String,
        stagingDirectory: URL,
        onProgress: LocalLLMPostProcessor.ProgressHandler?
    ) {
        self.stagingDirectory = stagingDirectory
        self.onProgress = onProgress
        logger = LocalLLMDownloadProgressLogger(repositoryID: repositoryID)
    }

    func startSampling() {
        lock.lock()
        guard samplingTask == nil else {
            lock.unlock()
            return
        }
        let task = Task(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.sampleStagedFiles()
            }
        }
        samplingTask = task
        lock.unlock()
    }

    func stopSampling() {
        lock.lock()
        let task = samplingTask
        samplingTask = nil
        lock.unlock()
        task?.cancel()
    }

    func update(from progress: Progress) {
        let total = progress.totalUnitCount
        if total > 0 {
            lock.lock()
            totalUnitCount = max(totalUnitCount, total)
            lock.unlock()
        }
        report(
            fractionCompleted: progress.fractionCompleted,
            completedUnitCount: progress.completedUnitCount,
            totalUnitCount: progress.totalUnitCount,
            allowsComplete: progress.totalUnitCount > 0
                && progress.completedUnitCount >= progress.totalUnitCount
        )
    }

    func complete() {
        report(
            fractionCompleted: 1,
            completedUnitCount: totalUnitCount,
            totalUnitCount: totalUnitCount,
            allowsComplete: true
        )
    }

    private func sampleStagedFiles() {
        let completedUnitCount = stagedFileSize(in: stagingDirectory)
        guard completedUnitCount > 0 else { return }

        lock.lock()
        let total = totalUnitCount
        lock.unlock()
        guard total > 0 else { return }

        report(
            fractionCompleted: Double(completedUnitCount) / Double(total),
            completedUnitCount: completedUnitCount,
            totalUnitCount: total,
            allowsComplete: false
        )
    }

    private func report(
        fractionCompleted: Double,
        completedUnitCount: Int64,
        totalUnitCount: Int64,
        allowsComplete: Bool
    ) {
        let boundedFraction = max(0, min(1, fractionCompleted))
        let reportableFraction = allowsComplete ? boundedFraction : min(boundedFraction, 0.99)

        lock.lock()
        guard reportableFraction > lastReportedFraction else {
            lock.unlock()
            return
        }
        lastReportedFraction = reportableFraction
        lock.unlock()

        onProgress?(reportableFraction)
        logger.log(
            fractionCompleted: reportableFraction,
            completedUnitCount: completedUnitCount,
            totalUnitCount: totalUnitCount
        )
    }

    private func stagedFileSize(in directory: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: directory,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true
            else {
                continue
            }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}

private final class LocalLLMDownloadProgressLogger: @unchecked Sendable {
    private let repositoryID: String
    private let minimumInterval: TimeInterval
    private let lock = NSLock()
    private var lastLoggedPercent: Int?
    private var lastLoggedCompletedUnitCount: Int64 = -1
    private var lastLoggedAt: TimeInterval = 0

    init(repositoryID: String, minimumInterval: TimeInterval = 5) {
        self.repositoryID = repositoryID
        self.minimumInterval = minimumInterval
    }

    func log(_ progress: Progress) {
        log(
            fractionCompleted: progress.fractionCompleted,
            completedUnitCount: progress.completedUnitCount,
            totalUnitCount: progress.totalUnitCount
        )
    }

    func log(
        fractionCompleted: Double,
        completedUnitCount: Int64,
        totalUnitCount: Int64
    ) {
        let fractionCompleted = max(0, min(1, fractionCompleted))
        let percent = Int(fractionCompleted * 100)
        let isComplete = totalUnitCount > 0 && completedUnitCount >= totalUnitCount
        let now = ProcessInfo.processInfo.systemUptime

        lock.lock()
        let didPercentChange = lastLoggedPercent != percent
        let didBytesAdvance = completedUnitCount > lastLoggedCompletedUnitCount
        let hasIntervalElapsed = now - lastLoggedAt >= minimumInterval
        let shouldLog = lastLoggedPercent == nil
            || didPercentChange
            || isComplete
            || (didBytesAdvance && hasIntervalElapsed)

        guard shouldLog else {
            lock.unlock()
            return
        }

        lastLoggedPercent = percent
        lastLoggedCompletedUnitCount = completedUnitCount
        lastLoggedAt = now
        lock.unlock()

        AppLog.info("Local LLM model download progress model=\(repositoryID) progress=\(percent)% completed=\(completedUnitCount) total=\(totalUnitCount)")
    }
}

private enum PromptTemplateRenderer {
    static func render(_ template: String, values: [String: String]) -> String {
        var index = template.startIndex
        return renderSection(
            template,
            index: &index,
            values: values,
            stopTags: []
        ).output
    }

    private static func renderSection(
        _ template: String,
        index: inout String.Index,
        values: [String: String],
        stopTags: Set<String>
    ) -> (output: String, stopTag: String?) {
        var output = ""

        while index < template.endIndex {
            guard let openRange = template.range(of: "{{", range: index..<template.endIndex) else {
                output += String(template[index..<template.endIndex])
                index = template.endIndex
                return (output, nil)
            }

            output += String(template[index..<openRange.lowerBound])

            guard let closeRange = template.range(of: "}}", range: openRange.upperBound..<template.endIndex) else {
                output += String(template[openRange.lowerBound..<template.endIndex])
                index = template.endIndex
                return (output, nil)
            }

            let tag = template[openRange.upperBound..<closeRange.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            index = closeRange.upperBound

            if stopTags.contains(tag) {
                return (output, tag)
            }

            if tag.hasPrefix("#if ") {
                let conditionExpression = String(tag.dropFirst(4))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let trueBranch = renderSection(
                    template,
                    index: &index,
                    values: values,
                    stopTags: ["else", "/if"]
                )
                let falseBranch: String
                if trueBranch.stopTag == "else" {
                    falseBranch = renderSection(
                        template,
                        index: &index,
                        values: values,
                        stopTags: ["/if"]
                    ).output
                } else {
                    falseBranch = ""
                }

                output += conditionMatches(conditionExpression, values: values)
                    ? trueBranch.output
                    : falseBranch
            } else if tag == "else" || tag == "/if" {
                continue
            } else {
                output += values[tag] ?? ""
            }
        }

        return (output, nil)
    }

    private static func isTruthy(_ value: String?) -> Bool {
        guard let value else {
            return false
        }
        return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private static func conditionMatches(
        _ expression: String,
        values: [String: String]
    ) -> Bool {
        let trimmedExpression = expression.trimmingCharacters(in: .whitespacesAndNewlines)
        if let equalityRange = trimmedExpression.range(of: "==") {
            let variableName = trimmedExpression[..<equalityRange.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let literal = trimmedExpression[equalityRange.upperBound...]
                .trimmingCharacters(in: .whitespacesAndNewlines)

            guard !variableName.isEmpty,
                  let expectedValue = quotedLiteral(from: literal)
            else {
                return false
            }
            return values[variableName] == expectedValue
        }

        return isTruthy(values[trimmedExpression])
    }

    private static func quotedLiteral(from value: String) -> String? {
        guard value.count >= 2,
              value.first == "\"",
              value.last == "\""
        else {
            return nil
        }

        let content = String(value.dropFirst().dropLast())
        return content
            .replacingOccurrences(of: "\\\\", with: "\\")
            .replacingOccurrences(of: "\\\"", with: "\"")
    }
}

actor LocalMLXIncrementalTurnClient: IncrementalRevisionTurnClient {
    private final class ChatSessionBox: @unchecked Sendable {
        let session: ChatSession

        init(_ session: ChatSession) {
            self.session = session
        }

        func respond(to userPrompt: String, parameters: GenerateParameters) async throws -> String {
            session.generateParameters = parameters
            let response = try await session.respond(to: userPrompt)
            // Clear `instructions` after Turn 1 so mlx-swift-lm's ChatSession does not
            // re-tokenize and re-append the system prompt into the live KV cache on Turn 2+.
            if session.instructions != nil {
                session.instructions = nil
            }
            return response
        }
    }

    nonisolated let backendName = "local"
    nonisolated let modelName: String

    private let model: LocalLLMModel
    private var chatSessionBox: ChatSessionBox?

    init(model: LocalLLMModel) {
        self.model = model
        self.modelName = model.repositoryID
    }

    func reviseTurn(
        chunk: String,
        isFirstTurn: Bool,
        instructions: String,
        userPrompt: String,
        generationProfile: LocalLLMGenerationProfile
    ) async throws -> String {
        let parameters = GenerateParameters(
            maxTokens: generationProfile.maxTokens,
            temperature: 0
        )

        if let existing = chatSessionBox {
            return try await existing.respond(to: userPrompt, parameters: parameters)
        }

        let container = try await LocalLLMPostProcessor.shared.containerForIncrementalRevision(model: model)
        let prefixKey = LocalLLMPrefixCacheKey(
            model: model,
            instructions: instructions,
            enableThinking: generationProfile.reasoningMode.modelEnableThinking
        )

        if let seededPrefix = await LocalLLMPostProcessor.shared.clonedSystemPrefix(for: prefixKey),
           let turn1Result = try await Self.runTurn1WithPrefixCache(
               container: container,
               prefix: seededPrefix,
               instructions: instructions,
               userPrompt: userPrompt,
               additionalContext: generationProfile.additionalContext,
               parameters: parameters
           ) {
            let created = ChatSession(
                container,
                instructions: nil,
                cache: Array(turn1Result.updatedCache.caches),
                generateParameters: parameters,
                additionalContext: generationProfile.additionalContext
            )
            chatSessionBox = ChatSessionBox(created)
            return turn1Result.output
        }

        let created = ChatSession(
            container,
            instructions: instructions,
            generateParameters: parameters,
            additionalContext: generationProfile.additionalContext
        )
        let wrapped = ChatSessionBox(created)
        chatSessionBox = wrapped
        return try await wrapped.respond(to: userPrompt, parameters: parameters)
    }

    private static func runTurn1WithPrefixCache(
        container: ModelContainer,
        prefix: LocalLLMPostProcessor.ClonedSystemPrefix,
        instructions: String,
        userPrompt: String,
        additionalContext: [String: any Sendable]?,
        parameters: GenerateParameters
    ) async throws -> (output: String, updatedCache: LocalLLMPostProcessor.PrefixCacheBox)? {
        let streamAndTask: (AsyncStream<Generation>, Task<Void, Never>)? = try await container.perform { context in
            let messages: [[String: any Sendable]] = [
                ["role": "system", "content": instructions],
                ["role": "user", "content": userPrompt]
            ]
            let fullTokens = try context.tokenizer.applyChatTemplate(
                messages: messages,
                tools: nil,
                additionalContext: additionalContext
            )
            guard fullTokens.count > prefix.prefixTokens.count,
                  fullTokens.starts(with: prefix.prefixTokens)
            else {
                return nil
            }
            let suffixTokens = Array(fullTokens.dropFirst(prefix.prefixTokens.count))
            let input = LMInput(tokens: MLXArray(suffixTokens))
            let iterator = try TokenIterator(
                input: input,
                model: context.model,
                cache: prefix.cacheBox.caches,
                parameters: parameters
            )
            return MLXLMCommon.generateTask(
                promptTokenCount: suffixTokens.count,
                modelConfiguration: context.configuration,
                tokenizer: context.tokenizer,
                iterator: iterator
            )
        }
        guard let (stream, task) = streamAndTask else {
            return nil
        }

        var output = ""
        for await item in stream {
            if Task.isCancelled {
                task.cancel()
                break
            }
            if let chunk = item.chunk {
                output += chunk
            }
        }
        await task.value
        try Task.checkCancellation()
        return (output, prefix.cacheBox)
    }

    func release() async {
        guard chatSessionBox != nil else { return }
        chatSessionBox = nil
        Task.detached(priority: .utility) {
            LocalLLMPostProcessor.reclaimMLXCache(reason: "incremental_session_release")
        }
    }
}
