import Combine
import Foundation
import HuggingFace
import MLX

// MARK: - Unified Local ASR Output Alias

typealias LocalASRTranscriptionOutput = Qwen3ASRTranscriptionOutput

extension Qwen3ASRTranscriptionOutput {
    init(
        text: String,
        audioDurationSeconds: Double,
        inferenceDurationMs: Int,
        tokenCount: Int,
        usedTwoPass: Bool = false,
        recalledColdTailCount: Int = 0,
        pass2DurationMs: Int = 0
    ) {
        _ = audioDurationSeconds
        _ = pass2DurationMs
        self.init(
            text: text,
            language: nil,
            promptTokens: 0,
            generationTokens: tokenCount,
            durationMilliseconds: inferenceDurationMs,
            usedTwoPass: usedTwoPass,
            recalledHotwords: recalledColdTailCount > 0 ? Array(repeating: "", count: recalledColdTailCount) : [],
            cachedWindowHits: 0
        )
    }
}

// MARK: - Local ASR Engine Kind & Model Catalog

enum LocalASREngineKind: String, Codable, Hashable, Sendable {
    case appleSpeechAnalyzer
    case qwen3ASR
    case cohereTranscribe
    case mossTranscribeDiarize

    var badgeText: String {
        switch self {
        case .appleSpeechAnalyzer:
            "Apple"
        case .qwen3ASR:
            "Qwen3"
        case .cohereTranscribe:
            "Cohere 2.0"
        case .mossTranscribeDiarize:
            "MOSS TD"
        }
    }

    static func detect(in directory: URL) -> LocalASREngineKind? {
        let configURL = directory.appendingPathComponent("config.json")
        guard let data = try? Data(contentsOf: configURL),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let modelType = (object["model_type"] as? String)?.lowercased() else {
            return nil
        }
        if modelType.contains("qwen3_asr") {
            return .qwen3ASR
        }
        if modelType == "cohere_asr_v2" || modelType.contains("cohere_asr") {
            return .cohereTranscribe
        }
        if modelType == "moss_transcribe_diarize" || modelType.contains("moss_transcribe") {
            return .mossTranscribeDiarize
        }
        return nil
    }
}

struct LocalASRModel: Hashable, Identifiable, Sendable {
    enum Source: Hashable, Sendable {
        case systemAppleSpeech
        case huggingFace(repositoryID: String)
        case localDirectory(path: String)
    }

    let rawValue: String
    let displayName: String
    let detailText: String
    let downloadSizeText: String
    let engineKind: LocalASREngineKind
    let source: Source

    var id: String { rawValue }

    var isSystemModel: Bool {
        if case .systemAppleSpeech = source { return true }
        return false
    }

    var isHuggingFaceModel: Bool {
        if case .huggingFace = source { return true }
        return false
    }

    var isLocalDirectoryModel: Bool {
        if case .localDirectory = source { return true }
        return false
    }

    var repositoryID: String {
        switch source {
        case .systemAppleSpeech:
            "apple:SpeechAnalyzer"
        case .huggingFace(let repositoryID):
            repositoryID
        case .localDirectory(let path):
            "local:\(path)"
        }
    }

    var cacheURL: URL? {
        guard case .huggingFace(let repositoryID) = source else {
            return nil
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
            .appendingPathComponent(
                "models--\(repositoryID.replacingOccurrences(of: "/", with: "--"))",
                isDirectory: true
            )
    }

    var resolvedDirectoryURL: URL? {
        switch source {
        case .systemAppleSpeech:
            return nil
        case .localDirectory(let path):
            let url = URL(fileURLWithPath: path, isDirectory: true)
            return Self.isValidModelDirectory(url) ? url : nil
        case .huggingFace:
            guard let cacheURL else { return nil }
            return Self.resolveSnapshotDirectory(in: cacheURL)
        }
    }

    var isDownloaded: Bool {
        switch source {
        case .systemAppleSpeech:
            return AppleSpeechAnalyzerSupport.isSupportedOS
        case .huggingFace, .localDirectory:
            return resolvedDirectoryURL != nil
        }
    }

    static let appleSpeechAnalyzer = LocalASRModel(
        rawValue: "appleSpeechAnalyzer",
        displayName: "Apple SpeechAnalyzer (macOS 26+)",
        detailText: "System native · streaming · contextual hotwords",
        downloadSizeText: "Built-in",
        engineKind: .appleSpeechAnalyzer,
        source: .systemAppleSpeech
    )

    static let qwen3ASR06B8Bit = LocalASRModel(
        rawValue: "qwen3ASR06B8Bit",
        displayName: "Qwen3-ASR 0.6B 8bit",
        detailText: "Lightweight · ZH/EN · hotwords",
        downloadSizeText: "950 MB",
        engineKind: .qwen3ASR,
        source: .huggingFace(repositoryID: "mlx-community/Qwen3-ASR-0.6B-8bit")
    )

    static let qwen3ASR17B4Bit = LocalASRModel(
        rawValue: "qwen3ASR17B4Bit",
        displayName: "Qwen3-ASR 1.7B 4bit",
        detailText: "Recommended · ZH/EN · hotwords",
        downloadSizeText: "1.4 GB",
        engineKind: .qwen3ASR,
        source: .huggingFace(repositoryID: "mlx-community/Qwen3-ASR-1.7B-4bit")
    )

    static let qwen3ASR17B8Bit = LocalASRModel(
        rawValue: "qwen3ASR17B8Bit",
        displayName: "Qwen3-ASR 1.7B 8bit",
        detailText: "High accuracy · ZH/EN · hotwords",
        downloadSizeText: "2.4 GB",
        engineKind: .qwen3ASR,
        source: .huggingFace(repositoryID: "mlx-community/Qwen3-ASR-1.7B-8bit")
    )

    static let cohereTranscribe2Nano8Bit = LocalASRModel(
        rawValue: "cohereTranscribe2Nano8Bit",
        displayName: "Cohere Transcribe 2.0 Nano 8bit",
        detailText: "Ultra-fast · compact · clean output",
        downloadSizeText: "560 MB",
        engineKind: .cohereTranscribe,
        source: .huggingFace(repositoryID: "mlx-community/cohere-transcribe-2.0-nano-8bit")
    )

    static let cohereTranscribe28Bit = LocalASRModel(
        rawValue: "cohereTranscribe28Bit",
        displayName: "Cohere Transcribe 2.0 8bit",
        detailText: "Multilingual · high accuracy · clean",
        downloadSizeText: "2.3 GB",
        engineKind: .cohereTranscribe,
        source: .huggingFace(repositoryID: "mlx-community/cohere-transcribe-2.0-8bit")
    )

    static let mossTranscribeDiarize8Bit = LocalASRModel(
        rawValue: "mossTranscribeDiarize8Bit",
        displayName: "MOSS-Transcribe-Diarize 0.9B 8bit",
        detailText: "Hotwords · 90m long-form · speaker diarization",
        downloadSizeText: "1.0 GB",
        engineKind: .mossTranscribeDiarize,
        source: .huggingFace(repositoryID: "vanch007/mlx-MOSS-Transcribe-Diarize-8bit")
    )

    static let mossTranscribeDiarizeBF16 = LocalASRModel(
        rawValue: "mossTranscribeDiarizeBF16",
        displayName: "MOSS-Transcribe-Diarize 0.9B BF16",
        detailText: "Official OpenMOSS weights · hotwords & diarization",
        downloadSizeText: "1.8 GB",
        engineKind: .mossTranscribeDiarize,
        source: .huggingFace(repositoryID: "OpenMOSS-Team/MOSS-Transcribe-Diarize")
    )

    static var builtInCases: [LocalASRModel] {
        var list: [LocalASRModel] = []
        if AppleSpeechAnalyzerSupport.isSupportedOS {
            list.append(.appleSpeechAnalyzer)
        }
        list.append(contentsOf: [
            .qwen3ASR06B8Bit,
            .qwen3ASR17B4Bit,
            .qwen3ASR17B8Bit,
            .cohereTranscribe2Nano8Bit,
            .cohereTranscribe28Bit
        ])
        return list
    }

    private static let allKnownBuiltInsByRawValue: [String: LocalASRModel] = Dictionary(
        uniqueKeysWithValues: [
            LocalASRModel.appleSpeechAnalyzer,
            .qwen3ASR06B8Bit,
            .qwen3ASR17B4Bit,
            .qwen3ASR17B8Bit,
            .cohereTranscribe2Nano8Bit,
            .cohereTranscribe28Bit,
            .mossTranscribeDiarize8Bit,
            .mossTranscribeDiarizeBF16
        ].map { ($0.rawValue, $0) }
    )

    static var allCases: [LocalASRModel] {
        let custom = LocalASRSettingsStore.customModels
        return custom.isEmpty ? builtInCases : (builtInCases + custom)
    }

    init(
        rawValue: String,
        displayName: String,
        detailText: String,
        downloadSizeText: String,
        engineKind: LocalASREngineKind = .qwen3ASR,
        source: Source
    ) {
        self.rawValue = rawValue
        self.displayName = displayName
        self.detailText = detailText
        self.downloadSizeText = downloadSizeText
        self.engineKind = engineKind
        self.source = source
    }

    init?(rawValue: String) {
        if let builtIn = Self.allKnownBuiltInsByRawValue[rawValue] {
            if builtIn.isSystemModel && !AppleSpeechAnalyzerSupport.isSupportedOS {
                return nil
            }
            self = builtIn
            return
        }
        guard let custom = LocalASRSettingsStore.customModels.first(where: { $0.rawValue == rawValue }) else {
            return nil
        }
        self = custom
    }

    var recommendedDFlashDraft: LocalASRDFlashDraftModel? {
        guard engineKind == .qwen3ASR else { return nil }
        switch rawValue {
        case Self.qwen3ASR17B4Bit.rawValue, Self.qwen3ASR17B8Bit.rawValue:
            return .qwen3ASR17B
        case Self.qwen3ASR06B8Bit.rawValue:
            return .qwen3ASR06B
        default:
            // Detect hidden_size from custom local Qwen3-ASR folder config.json.
            guard let dir = resolvedDirectoryURL,
                  let data = try? Data(contentsOf: dir.appendingPathComponent("config.json")),
                  let cfg = try? JSONDecoder().decode(Qwen3ASRConfiguration.self, from: data) else {
                return nil
            }
            if cfg.textConfig.hiddenSize == 2048 {
                return .qwen3ASR17B
            }
            if cfg.textConfig.hiddenSize == 1024 {
                return .qwen3ASR06B
            }
            return nil
        }
    }

    static func localDirectory(id: String, displayName: String, path: String) -> LocalASRModel {
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let detected = LocalASREngineKind.detect(in: url) ?? .qwen3ASR
        return LocalASRModel(
            rawValue: id,
            displayName: displayName,
            detailText: "Local \(detected.badgeText) folder",
            downloadSizeText: "Local Folder",
            engineKind: detected,
            source: .localDirectory(path: path)
        )
    }

    static let downloadSnapshotFilePatterns = [
        "*.safetensors",
        "*.json",
        "*.jinja",
        "merges.txt",
        "vocab.txt",
        "*.txt",
        "*.model"
    ]

    static func isValidModelDirectory(_ directory: URL) -> Bool {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        let names = Set(contents.map(\.lastPathComponent))
        let hasConfig = names.contains("config.json")
        let hasWeights = contents.contains { $0.pathExtension == "safetensors" }
        let hasTokenizer = names.contains("tokenizer.json")
            || (names.contains("vocab.json") && names.contains("merges.txt"))
        guard hasConfig && hasWeights && hasTokenizer else {
            return false
        }
        return LocalASREngineKind.detect(in: directory) != nil
    }

    static func resolveSnapshotDirectory(in cacheURL: URL) -> URL? {
        let fm = FileManager.default
        let snapshotsRoot = cacheURL.appendingPathComponent("snapshots", isDirectory: true)

        let refsMain = cacheURL
            .appendingPathComponent("refs", isDirectory: true)
            .appendingPathComponent("main")
        if let revision = try? String(contentsOf: refsMain, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !revision.isEmpty {
            let candidate = snapshotsRoot.appendingPathComponent(revision, isDirectory: true)
            if isValidModelDirectory(candidate) {
                return candidate
            }
        }

        guard let snapshotDirs = try? fm.contentsOfDirectory(
            at: snapshotsRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let sorted = snapshotDirs.sorted { lhs, rhs in
            let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lhsDate > rhsDate
        }
        return sorted.first(where: isValidModelDirectory(_:))
    }
}

// MARK: - DFlash Speculative Draft Catalog

struct LocalASRDFlashDraftModel: Hashable, Identifiable, Sendable {
    let rawValue: String
    let displayName: String
    let detailText: String
    let downloadSizeText: String
    let repositoryID: String
    let targetHiddenSize: Int

    var id: String { rawValue }

    static let qwen3ASR17B = LocalASRDFlashDraftModel(
        rawValue: "qwen3ASR17BDFlash",
        displayName: "Qwen3-ASR 1.7B DFlash",
        detailText: "Lossless ~2-3× decoder speedup · ZH/EN/JA (8-bit runtime)",
        downloadSizeText: "726 MB",
        repositoryID: "wilsonzheng0327/Qwen3-ASR-1.7B-dflash",
        targetHiddenSize: 2048
    )

    static let qwen3ASR06B = LocalASRDFlashDraftModel(
        rawValue: "qwen3ASR06BDFlash",
        displayName: "Qwen3-ASR 0.6B DFlash",
        detailText: "Lossless ~2× decoder speedup · ZH/EN/JA (8-bit runtime)",
        downloadSizeText: "263 MB",
        repositoryID: "wilsonzheng0327/Qwen3-ASR-0.6B-dflash",
        targetHiddenSize: 1024
    )

    static let downloadSnapshotFilePatterns = [
        "*.safetensors",
        "config.json"
    ]

    var cacheURL: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cache/huggingface/hub", isDirectory: true)
            .appendingPathComponent(
                "models--\(repositoryID.replacingOccurrences(of: "/", with: "--"))",
                isDirectory: true
            )
    }

    var resolvedDirectoryURL: URL? {
        Self.resolveSnapshotDirectory(in: cacheURL)
    }

    var isDownloaded: Bool {
        resolvedDirectoryURL != nil
    }

    static func isValidDraftDirectory(_ directory: URL) -> Bool {
        let fm = FileManager.default
        guard let contents = try? fm.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else {
            return false
        }
        let names = Set(contents.map(\.lastPathComponent))
        let hasConfig = names.contains("config.json")
        let hasWeights = contents.contains { $0.pathExtension == "safetensors" }
        guard hasConfig && hasWeights else { return false }
        guard let data = try? Data(contentsOf: directory.appendingPathComponent("config.json")),
              (try? Qwen3ASRDFlashConfig.decode(from: data)) != nil else {
            return false
        }
        return true
    }

    static func resolveSnapshotDirectory(in cacheURL: URL) -> URL? {
        let fm = FileManager.default
        let snapshotsRoot = cacheURL.appendingPathComponent("snapshots", isDirectory: true)

        let refsMain = cacheURL
            .appendingPathComponent("refs", isDirectory: true)
            .appendingPathComponent("main")
        if let revision = try? String(contentsOf: refsMain, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !revision.isEmpty {
            let candidate = snapshotsRoot.appendingPathComponent(revision, isDirectory: true)
            if isValidDraftDirectory(candidate) {
                return candidate
            }
        }

        guard let snapshotDirs = try? fm.contentsOfDirectory(
            at: snapshotsRoot,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return nil
        }

        let sorted = snapshotDirs.sorted { lhs, rhs in
            let lhsDate = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let rhsDate = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return lhsDate > rhsDate
        }
        return sorted.first(where: isValidDraftDirectory(_:))
    }
}

// MARK: - Settings Store

enum LocalASRSettingsStore {
    private enum Key {
        static let model = "localASR.model"
        static let livePreviewEnabled = "localASR.livePreviewEnabled"
        static let speculativeDecodingEnabled = "localASR.speculativeDecodingEnabled"
        static let customModels = "localASR.customModels"
    }

    private struct StoredCustomModel: Codable {
        let id: String
        let displayName: String
        let path: String
    }

    private static var defaults: UserDefaults { UserDefaults.standard }

    static var model: LocalASRModel {
        get {
            if let rawValue = defaults.string(forKey: Key.model),
               let stored = LocalASRModel(rawValue: rawValue) {
                return stored
            }
            if let downloadedMLX = LocalASRModel.allCases.first(where: { !$0.isSystemModel && $0.isDownloaded }) {
                return downloadedMLX
            }
            if let ready = LocalASRModel.allCases.first(where: \.isDownloaded) {
                return ready
            }
            return .qwen3ASR17B4Bit
        }
        set {
            defaults.set(newValue.rawValue, forKey: Key.model)
            AppLog.info("Local ASR model set to \(newValue.repositoryID)")
        }
    }

    static var livePreviewEnabled: Bool {
        get {
            if defaults.object(forKey: Key.livePreviewEnabled) == nil {
                return true
            }
            return defaults.bool(forKey: Key.livePreviewEnabled)
        }
        set {
            defaults.set(newValue, forKey: Key.livePreviewEnabled)
        }
    }

    static var speculativeDecodingEnabled: Bool {
        get {
            if defaults.object(forKey: Key.speculativeDecodingEnabled) == nil {
                return true
            }
            return defaults.bool(forKey: Key.speculativeDecodingEnabled)
        }
        set {
            defaults.set(newValue, forKey: Key.speculativeDecodingEnabled)
            AppLog.info("Local ASR speculative decoding set to \(newValue)")
        }
    }

    static var customModels: [LocalASRModel] {
        guard let data = defaults.data(forKey: Key.customModels),
              let decoded = try? JSONDecoder().decode([StoredCustomModel].self, from: data) else {
            return []
        }
        return decoded.map {
            LocalASRModel.localDirectory(id: $0.id, displayName: $0.displayName, path: $0.path)
        }
    }

    @discardableResult
    static func addCustomLocalModel(directoryURL: URL) throws -> LocalASRModel {
        let standardized = directoryURL.standardizedFileURL
        guard LocalASRModel.isValidModelDirectory(standardized) else {
            throw NSError(
                domain: "Douvo.LocalASR",
                code: 20,
                userInfo: [NSLocalizedDescriptionKey: L10n.text(
                    en: "Folder does not contain a supported local ASR model (supports Qwen3-ASR, Cohere Transcribe 2.0, and MOSS-Transcribe-Diarize with config.json, .safetensors, and tokenizer files).",
                    zh: "该文件夹不是受支持的本地识别模型目录（支持 Qwen3-ASR、Cohere Transcribe 2.0、MOSS-Transcribe-Diarize，需包含 config.json、.safetensors 权重和分词器文件）。"
                )]
            )
        }

        var existing = storedCustomModels()
        if let found = existing.first(where: { $0.path == standardized.path }) {
            let model = LocalASRModel.localDirectory(id: found.id, displayName: found.displayName, path: found.path)
            self.model = model
            return model
        }

        let entry = StoredCustomModel(
            id: "localASR:\(UUID().uuidString)",
            displayName: standardized.lastPathComponent,
            path: standardized.path
        )
        existing.append(entry)
        saveCustomModels(existing)
        let model = LocalASRModel.localDirectory(id: entry.id, displayName: entry.displayName, path: entry.path)
        self.model = model
        return model
    }

    static func removeCustomLocalModel(_ model: LocalASRModel) {
        guard case .localDirectory = model.source else { return }
        var existing = storedCustomModels()
        existing.removeAll { $0.id == model.rawValue }
        saveCustomModels(existing)
        if self.model == model {
            self.model = .qwen3ASR17B4Bit
        }
    }

    private static func storedCustomModels() -> [StoredCustomModel] {
        guard let data = defaults.data(forKey: Key.customModels),
              let decoded = try? JSONDecoder().decode([StoredCustomModel].self, from: data) else {
            return []
        }
        return decoded
    }

    private static func saveCustomModels(_ models: [StoredCustomModel]) {
        if let data = try? JSONEncoder().encode(models) {
            defaults.set(data, forKey: Key.customModels)
        }
    }
}

// MARK: - Local ASR Download Manager

enum LocalASRDownloadState: Equatable, Sendable {
    case downloading(startedAt: TimeInterval, progress: Double)
    case failed(message: String)
}

@MainActor
final class LocalASRDownloadManager: ObservableObject, @unchecked Sendable {
    static let shared = LocalASRDownloadManager()

    typealias ProgressHandler = @MainActor @Sendable (Double) -> Void

    @Published private(set) var downloadStates: [LocalASRModel: LocalASRDownloadState] = [:]
    @Published private(set) var downloadErrors: [LocalASRModel: String] = [:]
    @Published private(set) var draftDownloadStates: [LocalASRDFlashDraftModel: LocalASRDownloadState] = [:]
    @Published private(set) var draftDownloadErrors: [LocalASRDFlashDraftModel: String] = [:]

    private struct ActiveDownload {
        let id: UUID
        let task: Task<Void, Never>
    }

    private var activeDownloads: [LocalASRModel: ActiveDownload] = [:]
    private var activeDraftDownloads: [LocalASRDFlashDraftModel: ActiveDownload] = [:]

    var activeDownloadCount: Int { activeDownloads.count + activeDraftDownloads.count }

    func isDownloading(_ model: LocalASRModel) -> Bool {
        activeDownloads[model] != nil
    }

    func startDownload(_ model: LocalASRModel) {
        guard model.isHuggingFaceModel, activeDownloads[model] == nil else { return }
        if model.isDownloaded {
            downloadStates.removeValue(forKey: model)
            downloadErrors.removeValue(forKey: model)
            return
        }

        let downloadID = UUID()
        let startedAt = ProcessInfo.processInfo.systemUptime
        downloadErrors.removeValue(forKey: model)
        downloadStates[model] = .downloading(startedAt: startedAt, progress: 0)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await Self.downloadSnapshot(for: model) { [weak self] progress in
                    guard let self, self.activeDownloads[model]?.id == downloadID else { return }
                    let clamped = max(0, min(1, progress))
                    self.downloadStates[model] = .downloading(startedAt: startedAt, progress: clamped)
                }
                try Task.checkCancellation()
                guard model.isDownloaded else {
                    throw NSError(
                        domain: "Douvo.LocalASR",
                        code: 30,
                        userInfo: [NSLocalizedDescriptionKey: "Downloaded files for \(model.displayName) are incomplete. Please retry."]
                    )
                }
                if self.activeDownloads[model]?.id == downloadID {
                    self.activeDownloads.removeValue(forKey: model)
                    self.downloadStates.removeValue(forKey: model)
                    self.downloadErrors.removeValue(forKey: model)
                    AppLog.info("Local ASR model download complete model=\(model.repositoryID)")
                }
            } catch is CancellationError {
                if self.activeDownloads[model]?.id == downloadID {
                    self.activeDownloads.removeValue(forKey: model)
                    self.downloadStates.removeValue(forKey: model)
                }
            } catch {
                if self.activeDownloads[model]?.id == downloadID {
                    self.activeDownloads.removeValue(forKey: model)
                    let message = error.localizedDescription
                    self.downloadErrors[model] = message
                    self.downloadStates[model] = .failed(message: message)
                    AppLog.error("Local ASR model download failed model=\(model.repositoryID) error=\(message)")
                }
            }
        }
        activeDownloads[model] = ActiveDownload(id: downloadID, task: task)
    }

    func cancelDownload(_ model: LocalASRModel) {
        activeDownloads[model]?.task.cancel()
        activeDownloads.removeValue(forKey: model)
        downloadStates.removeValue(forKey: model)
    }

    func deleteDownloadedModel(_ model: LocalASRModel) async throws {
        cancelDownload(model)
        await LocalASREngine.shared.unload(ifMatching: model)
        guard let cacheURL = model.cacheURL else { return }
        if FileManager.default.fileExists(atPath: cacheURL.path) {
            try FileManager.default.removeItem(at: cacheURL)
        }
        downloadStates.removeValue(forKey: model)
        downloadErrors.removeValue(forKey: model)
    }

    func startDraftDownload(_ draft: LocalASRDFlashDraftModel) {
        guard activeDraftDownloads[draft] == nil else { return }
        if draft.isDownloaded {
            draftDownloadStates.removeValue(forKey: draft)
            draftDownloadErrors.removeValue(forKey: draft)
            return
        }

        let downloadID = UUID()
        let startedAt = ProcessInfo.processInfo.systemUptime
        draftDownloadErrors.removeValue(forKey: draft)
        draftDownloadStates[draft] = .downloading(startedAt: startedAt, progress: 0)

        let task = Task { [weak self] in
            guard let self else { return }
            do {
                try await Self.downloadDraftSnapshot(for: draft) { [weak self] progress in
                    guard let self, self.activeDraftDownloads[draft]?.id == downloadID else { return }
                    let clamped = max(0, min(1, progress))
                    self.draftDownloadStates[draft] = .downloading(startedAt: startedAt, progress: clamped)
                }
                try Task.checkCancellation()
                guard draft.isDownloaded else {
                    throw NSError(
                        domain: "Douvo.LocalASR.DFlash",
                        code: 30,
                        userInfo: [NSLocalizedDescriptionKey: "Downloaded files for \(draft.displayName) are incomplete. Please retry."]
                    )
                }
                if self.activeDraftDownloads[draft]?.id == downloadID {
                    self.activeDraftDownloads.removeValue(forKey: draft)
                    self.draftDownloadStates.removeValue(forKey: draft)
                    self.draftDownloadErrors.removeValue(forKey: draft)
                    AppLog.info("Local ASR DFlash draft download complete draft=\(draft.repositoryID)")
                }
            } catch is CancellationError {
                if self.activeDraftDownloads[draft]?.id == downloadID {
                    self.activeDraftDownloads.removeValue(forKey: draft)
                    self.draftDownloadStates.removeValue(forKey: draft)
                }
            } catch {
                if self.activeDraftDownloads[draft]?.id == downloadID {
                    self.activeDraftDownloads.removeValue(forKey: draft)
                    let message = error.localizedDescription
                    self.draftDownloadErrors[draft] = message
                    self.draftDownloadStates[draft] = .failed(message: message)
                    AppLog.error("Local ASR DFlash draft download failed draft=\(draft.repositoryID) error=\(message)")
                }
            }
        }
        activeDraftDownloads[draft] = ActiveDownload(id: downloadID, task: task)
    }

    func cancelDraftDownload(_ draft: LocalASRDFlashDraftModel) {
        activeDraftDownloads[draft]?.task.cancel()
        activeDraftDownloads.removeValue(forKey: draft)
        draftDownloadStates.removeValue(forKey: draft)
    }

    func deleteDownloadedDraft(_ draft: LocalASRDFlashDraftModel) async throws {
        cancelDraftDownload(draft)
        await LocalASREngine.shared.detachDFlashDraft(ifMatching: draft)
        let cacheURL = draft.cacheURL
        if FileManager.default.fileExists(atPath: cacheURL.path) {
            try FileManager.default.removeItem(at: cacheURL)
        }
        draftDownloadStates.removeValue(forKey: draft)
        draftDownloadErrors.removeValue(forKey: draft)
    }

    private static func downloadDraftSnapshot(
        for draft: LocalASRDFlashDraftModel,
        onProgress: @escaping ProgressHandler
    ) async throws {
        guard let repoID = LocalLLMModel.hubRepoID(from: draft.repositoryID) else {
            throw NSError(
                domain: "Douvo.LocalASR.DFlash",
                code: 31,
                userInfo: [NSLocalizedDescriptionKey: "Invalid DFlash draft repository ID: \(draft.repositoryID)"]
            )
        }

        AppLog.info("Local ASR DFlash draft download start draft=\(draft.repositoryID)")
        let cacheURL = draft.cacheURL
        let stagingDirectory = cacheURL
            .appendingPathComponent("douvo-download-staging", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: stagingDirectory)
        }

        _ = try await HubClient().downloadSnapshot(
            of: repoID,
            to: stagingDirectory,
            revision: "main",
            matching: LocalASRDFlashDraftModel.downloadSnapshotFilePatterns,
            progressHandler: { progress in
                let fraction = progress.fractionCompleted
                Task { @MainActor in
                    onProgress(fraction)
                }
            }
        )

        if LocalASRDFlashDraftModel.resolveSnapshotDirectory(in: cacheURL) == nil {
            let snapshotsRoot = cacheURL.appendingPathComponent("snapshots", isDirectory: true)
            let refsMain = cacheURL.appendingPathComponent("refs/main")
            let revision = (try? String(contentsOf: refsMain, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines))
                .flatMap { $0.isEmpty ? nil : $0 } ?? "main"
            let targetSnapshot = snapshotsRoot.appendingPathComponent(revision, isDirectory: true)
            try FileManager.default.createDirectory(at: targetSnapshot, withIntermediateDirectories: true)
            let stagedFiles = (try? FileManager.default.contentsOfDirectory(
                at: stagingDirectory,
                includingPropertiesForKeys: nil
            )) ?? []
            for file in stagedFiles {
                let dest = targetSnapshot.appendingPathComponent(file.lastPathComponent)
                if !FileManager.default.fileExists(atPath: dest.path) {
                    try? FileManager.default.copyItem(at: file, to: dest)
                }
            }
        }

        onProgress(1.0)
    }

    private static func downloadSnapshot(
        for model: LocalASRModel,
        onProgress: @escaping ProgressHandler
    ) async throws {
        guard case .huggingFace(let repositoryID) = model.source,
              let repoID = LocalLLMModel.hubRepoID(from: repositoryID) else {
            throw NSError(
                domain: "Douvo.LocalASR",
                code: 31,
                userInfo: [NSLocalizedDescriptionKey: "Invalid local ASR repository ID: \(model.repositoryID)"]
            )
        }

        AppLog.info("Local ASR model download start model=\(repositoryID)")
        let cacheURL = model.cacheURL
        let stagingDirectory: URL
        if let cacheURL {
            stagingDirectory = cacheURL
                .appendingPathComponent("douvo-download-staging", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
        } else {
            stagingDirectory = FileManager.default.temporaryDirectory
                .appendingPathComponent("douvo-local-asr-downloads", isDirectory: true)
                .appendingPathComponent(UUID().uuidString, isDirectory: true)
        }
        try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: stagingDirectory)
        }

        _ = try await HubClient().downloadSnapshot(
            of: repoID,
            to: stagingDirectory,
            revision: "main",
            matching: LocalASRModel.downloadSnapshotFilePatterns,
            progressHandler: { progress in
                let fraction = progress.fractionCompleted
                Task { @MainActor in
                    onProgress(fraction)
                }
            }
        )

        // Ensure all required files exist in the HF hub cache snapshot directory.
        if let cacheURL {
            let snapshotsRoot = cacheURL.appendingPathComponent("snapshots", isDirectory: true)
            let targetSnapshot: URL
            if let existing = LocalASRModel.resolveSnapshotDirectory(in: cacheURL) {
                targetSnapshot = existing
            } else {
                let refsMain = cacheURL.appendingPathComponent("refs/main")
                let revision = (try? String(contentsOf: refsMain, encoding: .utf8)
                    .trimmingCharacters(in: .whitespacesAndNewlines))
                    .flatMap { $0.isEmpty ? nil : $0 } ?? "main"
                targetSnapshot = snapshotsRoot.appendingPathComponent(revision, isDirectory: true)
                try FileManager.default.createDirectory(at: targetSnapshot, withIntermediateDirectories: true)
                let stagedFiles = (try? FileManager.default.contentsOfDirectory(
                    at: stagingDirectory,
                    includingPropertiesForKeys: nil
                )) ?? []
                for file in stagedFiles {
                    let dest = targetSnapshot.appendingPathComponent(file.lastPathComponent)
                    if !FileManager.default.fileExists(atPath: dest.path) {
                        try? FileManager.default.copyItem(at: file, to: dest)
                    }
                }
            }
            if model.engineKind == .qwen3ASR || model.engineKind == .mossTranscribeDiarize {
                _ = try? Qwen3ASRModel.ensureTokenizerDirectory(for: targetSnapshot)
            }
        }

        onProgress(1.0)
    }
}

// MARK: - Resident MLX Engine Actor

private final class AtomicCancelFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false

    func cancel() {
        lock.withLock { cancelled = true }
    }

    var isCancelled: Bool {
        lock.withLock { cancelled }
    }
}

private enum LoadedLocalASRBackend: @unchecked Sendable {
    case qwen3(Qwen3ASRModel)
    case cohere(CohereTranscribeModel)
    case moss(MossTranscribeDiarizeModel)
}

actor LocalASREngine {
    static let shared = LocalASREngine()

    private static let defaultIdleUnloadSeconds: UInt64 = 300
    private static let postInferenceCacheReclaimDelaySeconds: UInt64 = 15

    private var loadedModelID: String?
    private var loadedModel: LoadedLocalASRBackend?
    private var loadedDraftID: String?
    private var inFlightLoad: (modelID: String, task: Task<LoadedLocalASRBackend, Error>)?
    private var idleUnloadTask: Task<Void, Never>?
    private var cacheReclaimTask: Task<Void, Never>?
    private var activePreviewCancel: AtomicCancelFlag?
    private var activeInferenceCount = 0
    private var lastIdleAt: TimeInterval?

    private func syncDFlashDraftIfNeeded(
        for model: LocalASRModel,
        qwen3: Qwen3ASRModel,
        speculativeEnabled: Bool
    ) {
        guard speculativeEnabled,
              let draftSpec = model.recommendedDFlashDraft,
              let draftDir = draftSpec.resolvedDirectoryURL else {
            if loadedDraftID != nil || qwen3.hasDFlashDraftModel {
                try? qwen3.attachDFlashDraftModel(nil)
                loadedDraftID = nil
                Memory.clearCache()
            }
            return
        }

        if loadedDraftID == draftSpec.rawValue && qwen3.hasDFlashDraftModel {
            return
        }

        let startedAt = ProcessInfo.processInfo.systemUptime
        do {
            let draft = try Qwen3ASRDFlashDraftModel.load(from: draftDir, runtimeQuantizeBits: 8)
            try qwen3.attachDFlashDraftModel(draft)
            loadedDraftID = draftSpec.rawValue
            let loadMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
            AppLog.info("Local ASR DFlash draft attached draft=\(draftSpec.repositoryID) quant=8bit loadMs=\(loadMs)")
        } catch {
            loadedDraftID = nil
            try? qwen3.attachDFlashDraftModel(nil)
            AppLog.error("Local ASR DFlash draft load failed draft=\(draftSpec.repositoryID) error=\(error.localizedDescription)")
        }
    }

    private func ensureLoaded(
        model: LocalASRModel,
        speculativeEnabled: Bool = LocalASRSettingsStore.speculativeDecodingEnabled
    ) async throws -> LoadedLocalASRBackend {
        cancelIdleUnload()
        if loadedModelID == model.rawValue, let loadedModel {
            if case .qwen3(let qwen3) = loadedModel {
                syncDFlashDraftIfNeeded(for: model, qwen3: qwen3, speculativeEnabled: speculativeEnabled)
            }
            scheduleIdleUnload()
            return loadedModel
        }

        if let inFlightLoad, inFlightLoad.modelID == model.rawValue {
            let instance = try await inFlightLoad.task.value
            if case .qwen3(let qwen3) = instance {
                syncDFlashDraftIfNeeded(for: model, qwen3: qwen3, speculativeEnabled: speculativeEnabled)
            }
            scheduleIdleUnload()
            return instance
        }

        guard let modelDir = model.resolvedDirectoryURL else {
            throw NSError(
                domain: "Douvo.LocalASR",
                code: 40,
                userInfo: [NSLocalizedDescriptionKey: L10n.text(
                    en: "Local ASR model \(model.displayName) is not downloaded yet. Download it in Settings first.",
                    zh: "本地识别模型 \(model.displayName) 尚未下载，请先在设置中下载。"
                )]
            )
        }

        let resolvedKind = LocalASREngineKind.detect(in: modelDir) ?? model.engineKind
        MLXMemoryCoordinator.shared.configureCacheLimitIfNeeded(reason: "local_asr")

        // Unload previous model before loading a new one to keep memory footprint bounded.
        if loadedModel != nil {
            loadedModel = nil
            loadedModelID = nil
            loadedDraftID = nil
            Memory.clearCache()
        }

        let loadTask = Task<LoadedLocalASRBackend, Error> {
            let startedAt = ProcessInfo.processInfo.systemUptime
            AppLog.info("Local ASR loading engine=\(resolvedKind.rawValue) model=\(model.repositoryID) path=\(modelDir.path)")
            let instance: LoadedLocalASRBackend
            switch resolvedKind {
            case .qwen3ASR:
                instance = .qwen3(try await Qwen3ASRModel.load(from: modelDir))
            case .cohereTranscribe:
                instance = .cohere(try await CohereTranscribeModel.load(from: modelDir))
            case .mossTranscribeDiarize:
                instance = .moss(try await MossTranscribeDiarizeModel.load(from: modelDir))
            case .appleSpeechAnalyzer:
                throw NSError(
                    domain: "Douvo.LocalASR",
                    code: 42,
                    userInfo: [NSLocalizedDescriptionKey: "Apple SpeechAnalyzer does not load MLX weights."]
                )
            }
            let loadMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
            AppLog.info("Local ASR model ready engine=\(resolvedKind.rawValue) model=\(model.repositoryID) loadMs=\(loadMs)")
            return instance
        }
        inFlightLoad = (model.rawValue, loadTask)

        do {
            let instance = try await loadTask.value
            if inFlightLoad?.modelID == model.rawValue {
                inFlightLoad = nil
            }
            loadedModelID = model.rawValue
            loadedModel = instance
            if case .qwen3(let qwen3) = instance {
                syncDFlashDraftIfNeeded(for: model, qwen3: qwen3, speculativeEnabled: speculativeEnabled)
            }
            scheduleIdleUnload()
            return instance
        } catch {
            if inFlightLoad?.modelID == model.rawValue {
                inFlightLoad = nil
            }
            throw error
        }
    }

    func prewarm(model: LocalASRModel) async {
        guard !model.isSystemModel else { return }
        if loadedModelID == model.rawValue, loadedModel != nil {
            scheduleIdleUnload()
            return
        }
        guard model.isDownloaded else { return }
        do {
            _ = try await ensureLoaded(model: model)
        } catch {
            AppLog.error("Local ASR prewarm failed model=\(model.repositoryID) error=\(error.localizedDescription)")
        }
    }

    func cancelActivePreview() {
        activePreviewCancel?.cancel()
    }

    func transcribePreview(
        model: LocalASRModel,
        samples: [Float],
        hotwords: [String],
        previousTranscript: String,
        hasWeakTrailingAudio: Bool,
        windowCache: Qwen3ASRWindowFeatureCache? = nil
    ) async throws -> Qwen3ASRTranscriptionOutput {
        guard !model.isSystemModel else {
            throw CancellationError()
        }
        let cancelFlag = AtomicCancelFlag()
        activePreviewCancel?.cancel()
        activePreviewCancel = cancelFlag
        defer {
            if activePreviewCancel === cancelFlag {
                activePreviewCancel = nil
            }
        }

        let instance = try await ensureLoaded(model: model)
        if cancelFlag.isCancelled || Task.isCancelled {
            throw CancellationError()
        }

        beginInference()
        defer { endInference(reclaimTemporaryCache: true) }

        let output: Qwen3ASRTranscriptionOutput
        switch instance {
        case .qwen3(let qwen3):
            output = try qwen3.transcribe(
                samples: samples,
                hotwords: hotwords,
                previousTranscript: previousTranscript,
                hasWeakTrailingAudio: hasWeakTrailingAudio,
                windowCache: windowCache,
                shouldCancel: { cancelFlag.isCancelled }
            )
        case .cohere(let cohere):
            output = cohere.transcribe(
                samples: samples,
                cleanMode: LocalLLMSettingsStore.removeFillerWords,
                isCancelled: { cancelFlag.isCancelled }
            )
        case .moss(let moss):
            output = moss.transcribe(
                samples: samples,
                hotwords: hotwords,
                isCancelled: { cancelFlag.isCancelled }
            )
        }
        return output
    }

    func transcribeFinal(
        model: LocalASRModel,
        samples: [Float],
        hotwords: [String],
        previousTranscript: String,
        hasWeakTrailingAudio: Bool,
        windowCache: Qwen3ASRWindowFeatureCache? = nil,
        coldTailRecall: (@Sendable (String) -> [String])? = nil,
        appleLocaleIdentifier: String? = nil,
        useSpeculativeDecoding: Bool? = nil
    ) async throws -> Qwen3ASRTranscriptionOutput {
        activePreviewCancel?.cancel()
        if model.engineKind == .appleSpeechAnalyzer {
            return try await AppleSpeechAnalyzerSupport.transcribeBatch(
                samples: samples,
                hotwords: hotwords,
                localeIdentifier: appleLocaleIdentifier
            )
        }
        let speculativeEnabled = useSpeculativeDecoding ?? LocalASRSettingsStore.speculativeDecodingEnabled
        let ensureDraftLoaded = useSpeculativeDecoding == nil
            ? speculativeEnabled
            : (speculativeEnabled || LocalASRSettingsStore.speculativeDecodingEnabled)
        let instance = try await ensureLoaded(model: model, speculativeEnabled: ensureDraftLoaded)
        beginInference()
        defer { endInference(reclaimTemporaryCache: true) }

        let output: Qwen3ASRTranscriptionOutput
        switch instance {
        case .qwen3(let qwen3):
            output = try qwen3.transcribe(
                samples: samples,
                hotwords: hotwords,
                previousTranscript: previousTranscript,
                hasWeakTrailingAudio: hasWeakTrailingAudio,
                windowCache: windowCache,
                coldTailRecall: coldTailRecall,
                useSpeculativeDecoding: speculativeEnabled
            )
        case .cohere(let cohere):
            output = cohere.transcribe(
                samples: samples,
                cleanMode: LocalLLMSettingsStore.removeFillerWords
            )
        case .moss(let moss):
            output = moss.transcribe(
                samples: samples,
                hotwords: hotwords,
                coldTailRecall: coldTailRecall
            )
        }
        return output
    }

    func handleMemoryPressure(
        level: MLXMemoryPressureLevel,
        idleThresholdSeconds: TimeInterval = MLXMemoryPressurePolicy.defaultIdleThresholdSeconds
    ) {
        let now = ProcessInfo.processInfo.systemUptime
        let idleSeconds = lastIdleAt.map { max(0, now - $0) }
        let decision = MLXMemoryPressurePolicy.action(
            isLoaded: loadedModel != nil,
            isBusy: activeInferenceCount > 0 || inFlightLoad != nil,
            idleSeconds: idleSeconds,
            thresholdSeconds: idleThresholdSeconds
        )
        switch decision {
        case .ignore:
            return
        case .unloadNow:
            AppLog.info(
                "Local ASR unloading under memory pressure level=\(level.rawValue) idleSeconds=\(Int(idleSeconds ?? 0))"
            )
            unload()
        case .scheduleUnload(let afterSeconds):
            AppLog.info(
                "Local ASR expediting idle unload under memory pressure level=\(level.rawValue) afterSeconds=\(Int(afterSeconds.rounded()))"
            )
            scheduleIdleUnload(afterSeconds: UInt64(max(1, Int(afterSeconds.rounded()))))
        }
    }

    func detachDFlashDraft(ifMatching draft: LocalASRDFlashDraftModel? = nil) {
        if let draft, loadedDraftID != draft.rawValue {
            return
        }
        if case .qwen3(let qwen3) = loadedModel {
            try? qwen3.attachDFlashDraftModel(nil)
        }
        loadedDraftID = nil
        Memory.clearCache()
    }

    func unload(ifMatching model: LocalASRModel? = nil) {
        if let model, loadedModelID != model.rawValue {
            return
        }
        cancelIdleUnload()
        cancelCacheReclaim()
        activePreviewCancel?.cancel()
        loadedModel = nil
        loadedModelID = nil
        loadedDraftID = nil
        lastIdleAt = nil
        Memory.clearCache()
        AppLog.info("Local ASR model unloaded")
    }

    private func beginInference() {
        cancelIdleUnload()
        cancelCacheReclaim()
        activeInferenceCount += 1
    }

    private func endInference(reclaimTemporaryCache: Bool) {
        activeInferenceCount = max(0, activeInferenceCount - 1)
        if activeInferenceCount == 0 {
            lastIdleAt = ProcessInfo.processInfo.systemUptime
            if reclaimTemporaryCache {
                scheduleTemporaryCacheReclaim()
            }
            scheduleIdleUnload()
        }
    }

    private func cancelCacheReclaim() {
        cacheReclaimTask?.cancel()
        cacheReclaimTask = nil
    }

    private func scheduleTemporaryCacheReclaim() {
        cacheReclaimTask?.cancel()
        cacheReclaimTask = Task(priority: .utility) { [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.postInferenceCacheReclaimDelaySeconds * 1_000_000_000)
            } catch {
                return
            }
            await self?.reclaimTemporaryCacheIfIdle()
        }
    }

    private func reclaimTemporaryCacheIfIdle() {
        cacheReclaimTask = nil
        guard activeInferenceCount == 0, loadedModel != nil else { return }
        let before = Memory.snapshot()
        Memory.clearCache()
        let after = Memory.snapshot()
        if before.cacheMemory > after.cacheMemory {
            AppLog.info(
                "Local ASR MLX cache reclaimed active_bytes=\(after.activeMemory) "
                    + "cache_before_bytes=\(before.cacheMemory) cache_after_bytes=\(after.cacheMemory)"
            )
        }
    }

    private func cancelIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
    }

    private func scheduleIdleUnload(afterSeconds: UInt64 = defaultIdleUnloadSeconds) {
        idleUnloadTask?.cancel()
        if lastIdleAt == nil && activeInferenceCount == 0 && loadedModel != nil {
            lastIdleAt = ProcessInfo.processInfo.systemUptime
        }
        idleUnloadTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: afterSeconds * 1_000_000_000)
            } catch {
                return
            }
            await self?.unload()
        }
    }
}

// MARK: - Audio Silence & Segment Helpers

enum LocalASRAudioSegmenter {
    static let sampleRate = 16_000
    static let minimumVoiceRMSThreshold: Float = 0.0008
    static let minimumPauseRMSThreshold: Float = 0.0014

    struct AdaptiveEnergyThresholds: Equatable, Sendable {
        let noiseFloor: Float
        let speechPeak: Float
        let startThreshold: Float
        let sustainThreshold: Float
        let pauseThreshold: Float
    }

    /// Computes RMS energy of a slice.
    static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSquares: Float = 0
        for sample in samples {
            sumSquares += sample * sample
        }
        return sqrtf(sumSquares / Float(samples.count))
    }

    /// Estimates adaptive noise floor (P15) and hysteresis voice thresholds from 20ms frame RMS values.
    /// Handles both clean low-gain USB microphones (quiet speech against a ~0.0001 floor) and noisy rooms.
    static func adaptiveThresholds(fromFrameEnergies energies: [Float]) -> AdaptiveEnergyThresholds {
        guard !energies.isEmpty else {
            return AdaptiveEnergyThresholds(
                noiseFloor: 0,
                speechPeak: 0,
                startThreshold: minimumVoiceRMSThreshold,
                sustainThreshold: 0.00045,
                pauseThreshold: minimumPauseRMSThreshold
            )
        }

        let sorted = energies.sorted()
        let p15Index = min(sorted.count - 1, max(0, Int(Float(sorted.count - 1) * 0.15)))
        // Use P98 instead of P95 so short spoken phrases inside longer recordings are not diluted by pauses.
        let p98Index = min(sorted.count - 1, max(0, Int(Float(sorted.count - 1) * 0.98)))
        let rawFloor = sorted[p15Index]
        let speechPeak = sorted[p98Index]

        let clampedFloor = min(0.03, max(0.00015, rawFloor))
        let startThreshold = max(minimumVoiceRMSThreshold, min(0.028, clampedFloor * 2.8))
        let sustainThreshold = max(0.00045, startThreshold * 0.55)
        let pauseThreshold = max(minimumPauseRMSThreshold, min(0.025, clampedFloor * 2.2))

        return AdaptiveEnergyThresholds(
            noiseFloor: rawFloor,
            speechPeak: speechPeak,
            startThreshold: startThreshold,
            sustainThreshold: sustainThreshold,
            pauseThreshold: pauseThreshold
        )
    }

    /// Detects whether the trailing `pauseWindowMs` slice has dropped into a relative low-energy
    /// pause compared to the utterance's own adaptive noise floor.
    static func isTrailingPause(
        in samples: [Float],
        pauseWindowMs: Int = 350,
        frameMs: Int = 20
    ) -> Bool {
        let pauseSamples = (sampleRate * pauseWindowMs) / 1000
        guard samples.count >= pauseSamples else { return false }

        let frameSize = max(1, (sampleRate * frameMs) / 1000)
        var energies: [Float] = []
        energies.reserveCapacity(samples.count / frameSize + 1)
        var offset = 0
        while offset < samples.count {
            let end = min(offset + frameSize, samples.count)
            energies.append(rms(samples[offset..<end]))
            offset = end
        }
        let thresholds = adaptiveThresholds(fromFrameEnergies: energies)
        let trailingEnergy = rms(samples[(samples.count - pauseSamples)..<samples.count])
        return trailingEnergy < thresholds.pauseThreshold
    }

    /// Trims leading and trailing near-silence using adaptive noise-floor hysteresis while keeping
    /// a short acoustic margin (`marginMs`). Rejects steady background noise with insufficient SNR.
    static func trimSilence(
        _ samples: [Float],
        marginMs: Int = 160,
        frameMs: Int = 20
    ) -> (trimmed: [Float], hasSpeech: Bool, hasWeakTrailingAudio: Bool) {
        guard !samples.isEmpty else {
            return ([], false, true)
        }
        let frameSize = max(1, (sampleRate * frameMs) / 1000)
        let marginSamples = (sampleRate * marginMs) / 1000

        var frameEnergies: [Float] = []
        frameEnergies.reserveCapacity(samples.count / frameSize + 1)
        var offset = 0
        while offset < samples.count {
            let end = min(offset + frameSize, samples.count)
            frameEnergies.append(rms(samples[offset..<end]))
            offset = end
        }

        let thresholds = adaptiveThresholds(fromFrameEnergies: frameEnergies)

        // Reject pure digital silence or flat steady background noise (low SNR).
        let requiredPeak = max(minimumVoiceRMSThreshold, thresholds.noiseFloor * 1.8)
        guard thresholds.speechPeak >= requiredPeak else {
            return ([], false, true)
        }

        let minConsecutiveHighFrames = frameEnergies.count >= 12 ? 2 : 1
        var firstVoiceFrame: Int?
        var lastVoiceFrame: Int?
        var run = 0
        for (idx, energy) in frameEnergies.enumerated() {
            if energy >= thresholds.startThreshold {
                run += 1
                if run >= minConsecutiveHighFrames {
                    if firstVoiceFrame == nil {
                        firstVoiceFrame = idx - run + 1
                    }
                    lastVoiceFrame = idx
                }
            } else {
                run = 0
            }
        }

        guard var first = firstVoiceFrame, var last = lastVoiceFrame else {
            return ([], false, true)
        }

        // Hysteresis expansion: include softer onset/offset consonants above sustainThreshold.
        while first > 0 && frameEnergies[first - 1] >= thresholds.sustainThreshold {
            first -= 1
        }
        while last + 1 < frameEnergies.count && frameEnergies[last + 1] >= thresholds.sustainThreshold {
            last += 1
        }

        let voiceEndSample = min(samples.count, (last + 1) * frameSize)
        let trailingSilenceSamples = samples.count - voiceEndSample
        let hasWeakTrailing = trailingSilenceSamples >= (sampleRate * 450) / 1000

        let startSample = max(0, first * frameSize - marginSamples)
        let endSample = min(samples.count, voiceEndSample + marginSamples)
        return (Array(samples[startSample..<endSample]), true, hasWeakTrailing)
    }

    /// Finds the lowest-energy cut index inside `[minCut, maxCut]` using a sliding energy window.
    static func findLowEnergyCutIndex(
        in samples: [Float],
        minCut: Int,
        maxCut: Int,
        windowMs: Int = 120
    ) -> Int {
        let clampedMin = max(0, min(minCut, samples.count))
        let clampedMax = max(clampedMin, min(maxCut, samples.count))
        let windowSamples = max(1, (sampleRate * windowMs) / 1000)
        guard clampedMax - clampedMin > windowSamples else {
            return clampedMax
        }

        var sumSquares: Float = 0
        for i in clampedMin..<(clampedMin + windowSamples) {
            sumSquares += samples[i] * samples[i]
        }
        var bestEnergy = sumSquares
        var bestStart = clampedMin

        let lastStart = clampedMax - windowSamples
        if lastStart > clampedMin {
            for start in (clampedMin + 1)...lastStart {
                let outgoing = samples[start - 1]
                let incoming = samples[start + windowSamples - 1]
                sumSquares += incoming * incoming - outgoing * outgoing
                if sumSquares < bestEnergy {
                    bestEnergy = sumSquares
                    bestStart = start
                }
            }
        }
        return bestStart + windowSamples / 2
    }

    /// Joins committed speech segments naturally without inserting extra spaces inside CJK text,
    /// while preserving spaces between Latin/ASCII words.
    static func joinSegments(_ segments: [String]) -> String {
        var result = ""
        for raw in segments {
            let piece = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !piece.isEmpty else { continue }
            if result.isEmpty {
                result = piece
                continue
            }
            if let prev = result.unicodeScalars.last,
               let next = piece.unicodeScalars.first,
               prev.isASCII && CharacterSet.alphanumerics.contains(prev),
               next.isASCII && CharacterSet.alphanumerics.contains(next) {
                result += " " + piece
            } else {
                result += piece
            }
        }
        return result
    }
}

// MARK: - Local ASR Client (Session-compatible)

final class LocalASRClient: @unchecked Sendable {
    var onOpen: (@Sendable () -> Void)?
    var onResult: (@Sendable (ASRRecognitionResult) -> Void)?
    var onFinish: (@Sendable () -> Void)?
    var onError: (@Sendable (Error?) -> Void)?

    private static let sampleRate = 16_000
    private static let softSegmentThresholdSamples = 14 * sampleRate
    private static let hardSegmentCapSamples = 24 * sampleRate
    private static let trailingPauseWindowSamples = (350 * sampleRate) / 1000
    private static let previewMinSamples = (12 * sampleRate) / 10
    private static let previewMinDeltaSamples = (65 * sampleRate) / 100
    private static let previewIntervalSeconds: TimeInterval = 1.5

    private let lock = NSLock()
    private var isActive = false
    private var isDisconnected = false
    private var didTriggerPrewarm = false
    private var model: LocalASRModel = .qwen3ASR17B4Bit
    private var hotwords: [String] = []
    private var fullVocabulary: String = ""
    private var activeAppBundleID: String = ""
    private var livePreviewEnabled = true
    private var activeWindowCache = Qwen3ASRWindowFeatureCache()

    private var samples: [Float] = []
    private var committedSampleOffset = 0
    private var committedSegments: [String] = []
    private var lastPreviewSampleCount = 0
    private var lastPreviewAt: TimeInterval = 0
    private var isPreviewInFlight = false
    private var isSegmentCommitInFlight = false
    private var segmentCommitTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var finalTask: Task<Void, Never>?
    private var appleStreamingClient: AnyObject?

    func connect(
        model: LocalASRModel = LocalASRSettingsStore.model,
        vocabulary: String = LocalLLMSettingsStore.effectiveVocabulary,
        activeAppBundleID: String = "",
        contextText: String = "",
        livePreviewEnabled: Bool = LocalASRSettingsStore.livePreviewEnabled,
        appleLocaleIdentifier: String? = nil
    ) {
        let rankedHotwords = VocabularyLexicon.rankedASRHotwords(
            from: vocabulary,
            activeAppBundleID: activeAppBundleID,
            contextText: contextText,
            limit: 80
        )

        if model.engineKind == .appleSpeechAnalyzer {
            guard #available(macOS 26.0, *) else {
                let error = NSError(
                    domain: "Douvo.AppleSpeech",
                    code: 1,
                    userInfo: [NSLocalizedDescriptionKey: L10n.text(
                        en: "Apple SpeechAnalyzer requires macOS 26 or later.",
                        zh: "Apple SpeechAnalyzer 需要 macOS 26 及以上系统。"
                    )]
                )
                onError?(error)
                return
            }

            let client = AppleSpeechAnalyzerStreamingClient()
            client.onOpen = { [weak self] in self?.onOpen?() }
            client.onResult = { [weak self] result in self?.onResult?(result) }
            client.onFinish = { [weak self] in self?.onFinish?() }
            client.onError = { [weak self] error in self?.onError?(error) }

            lock.withLock {
                self.isActive = true
                self.isDisconnected = false
                self.model = model
                self.appleStreamingClient = client
            }
            AppLog.info("Local ASR connect ready engine=appleSpeechAnalyzer hotwords=\(rankedHotwords.count) livePreview=\(livePreviewEnabled)")
            client.connect(
                hotwords: rankedHotwords,
                livePreviewEnabled: livePreviewEnabled,
                localeIdentifier: appleLocaleIdentifier
            )
            return
        }

        lock.withLock {
            self.appleStreamingClient = nil
            self.isActive = true
            self.isDisconnected = false
            self.didTriggerPrewarm = false
            self.model = model
            self.hotwords = rankedHotwords
            self.fullVocabulary = vocabulary
            self.activeAppBundleID = activeAppBundleID
            self.livePreviewEnabled = livePreviewEnabled
            self.activeWindowCache = Qwen3ASRWindowFeatureCache()
            self.samples.removeAll(keepingCapacity: true)
            self.samples.reserveCapacity(16_000 * 16)
            self.committedSampleOffset = 0
            self.committedSegments.removeAll(keepingCapacity: true)
            self.lastPreviewSampleCount = 0
            self.lastPreviewAt = 0
            self.isPreviewInFlight = false
            self.isSegmentCommitInFlight = false
        }

        guard model.isDownloaded else {
            let error = NSError(
                domain: "Douvo.LocalASR",
                code: 41,
                userInfo: [NSLocalizedDescriptionKey: L10n.text(
                    en: "Local ASR model \(model.displayName) is not downloaded. Open Settings to download it first.",
                    zh: "本地识别模型 \(model.displayName) 尚未下载，请先在设置中下载。"
                )]
            )
            AppLog.error("Local ASR connect failed: model not downloaded model=\(model.repositoryID)")
            onError?(error)
            return
        }

        AppLog.info("Local ASR connect ready model=\(model.repositoryID) hotwords=\(rankedHotwords.count) livePreview=\(livePreviewEnabled)")
        onOpen?()
    }

    func sendAudio(_ chunk: [Float]) {
        guard !chunk.isEmpty else { return }

        if #available(macOS 26.0, *),
           let appleClient = lock.withLock({ self.appleStreamingClient as? AppleSpeechAnalyzerStreamingClient }) {
            appleClient.sendAudio(chunk)
            return
        }

        var shouldPrewarmModel: LocalASRModel?
        var segmentToCommit: (
            slice: [Float],
            newOffset: Int,
            model: LocalASRModel,
            hotwords: [String],
            fullVocabulary: String,
            activeAppBundleID: String,
            prevText: String,
            windowCache: Qwen3ASRWindowFeatureCache
        )?
        var previewPayload: (
            slice: [Float],
            model: LocalASRModel,
            hotwords: [String],
            prevText: String,
            committedPrefix: String,
            windowCache: Qwen3ASRWindowFeatureCache
        )?

        let now = ProcessInfo.processInfo.systemUptime

        lock.withLock {
            guard isActive, !isDisconnected else { return }
            samples.append(contentsOf: chunk)

            // Trigger model prewarm AFTER first microphone frame (Voxt pattern: zero mic startup stall).
            if !didTriggerPrewarm {
                didTriggerPrewarm = true
                shouldPrewarmModel = model
            }

            let uncommittedCount = samples.count - committedSampleOffset

            // 1. Long-utterance adaptive silence-boundary segment pre-transcription so stop latency stays low.
            if !isSegmentCommitInFlight, uncommittedCount >= Self.softSegmentThresholdSamples {
                let reachedHardCap = uncommittedCount >= Self.hardSegmentCapSamples
                let uncommittedSlice = Array(samples[committedSampleOffset..<samples.count])
                let hasPause = LocalASRAudioSegmenter.isTrailingPause(in: uncommittedSlice)

                if hasPause || reachedHardCap {
                    let cutIndex: Int
                    if reachedHardCap {
                        cutIndex = LocalASRAudioSegmenter.findLowEnergyCutIndex(
                            in: samples,
                            minCut: max(committedSampleOffset + 4 * Self.sampleRate, samples.count - 4 * Self.sampleRate),
                            maxCut: samples.count
                        )
                    } else {
                        cutIndex = samples.count
                    }

                    if cutIndex > committedSampleOffset + Self.sampleRate {
                        let slice = Array(samples[committedSampleOffset..<cutIndex])
                        let prevText = LocalASRAudioSegmenter.joinSegments(committedSegments)
                        let currentCache = activeWindowCache
                        activeWindowCache = Qwen3ASRWindowFeatureCache()
                        isSegmentCommitInFlight = true
                        segmentToCommit = (
                            slice,
                            cutIndex,
                            model,
                            hotwords,
                            fullVocabulary,
                            activeAppBundleID,
                            prevText,
                            currentCache
                        )
                    }
                }
            }

            // 2. Optional live preview during recording when GPU is idle (reuses 8s full-window cache).
            if livePreviewEnabled,
               segmentToCommit == nil,
               !isSegmentCommitInFlight,
               !isPreviewInFlight,
               uncommittedCount >= Self.previewMinSamples,
               (samples.count - lastPreviewSampleCount) >= Self.previewMinDeltaSamples,
               (now - lastPreviewAt) >= Self.previewIntervalSeconds {
                let slice = Array(samples[committedSampleOffset..<samples.count])
                let committedPrefix = LocalASRAudioSegmenter.joinSegments(committedSegments)
                isPreviewInFlight = true
                lastPreviewSampleCount = samples.count
                lastPreviewAt = now
                previewPayload = (slice, model, hotwords, committedPrefix, committedPrefix, activeWindowCache)
            }
        }

        if let modelToPrewarm = shouldPrewarmModel {
            Task.detached(priority: .userInitiated) {
                await LocalASREngine.shared.prewarm(model: modelToPrewarm)
            }
        }

        if let segment = segmentToCommit {
            previewTask?.cancel()
            Task.detached(priority: .userInitiated) {
                await LocalASREngine.shared.cancelActivePreview()
            }
            segmentCommitTask = Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                let trimmed = LocalASRAudioSegmenter.trimSilence(segment.slice)
                let coldTailRecall = Self.makeColdTailRecall(
                    fullVocabulary: segment.fullVocabulary,
                    activeAppBundleID: segment.activeAppBundleID,
                    pass1Hotwords: segment.hotwords
                )
                do {
                    let segmentText: String
                    if trimmed.hasSpeech {
                        let output = try await LocalASREngine.shared.transcribeFinal(
                            model: segment.model,
                            samples: trimmed.trimmed,
                            hotwords: segment.hotwords,
                            previousTranscript: segment.prevText,
                            hasWeakTrailingAudio: trimmed.hasWeakTrailingAudio,
                            windowCache: segment.windowCache,
                            coldTailRecall: coldTailRecall
                        )
                        segmentText = output.text
                    } else {
                        segmentText = ""
                    }
                    segment.windowCache.clear()

                    let combinedPreview: String? = self.lock.withLock {
                        self.isSegmentCommitInFlight = false
                        guard !self.isDisconnected else { return nil }
                        self.committedSampleOffset = segment.newOffset
                        if !segmentText.isEmpty {
                            self.committedSegments.append(segmentText)
                        }
                        return LocalASRAudioSegmenter.joinSegments(self.committedSegments)
                    }

                    if let combinedPreview, !combinedPreview.isEmpty {
                        self.onResult?(.local(combinedPreview, isFinal: false, kind: "segment"))
                    }
                } catch {
                    segment.windowCache.clear()
                    self.lock.withLock {
                        self.isSegmentCommitInFlight = false
                    }
                    AppLog.error("Local ASR segment commit failed error=\(error.localizedDescription)")
                }
            }
        } else if let preview = previewPayload {
            previewTask = Task.detached(priority: .utility) { [weak self] in
                guard let self else { return }
                defer {
                    self.lock.withLock { self.isPreviewInFlight = false }
                }
                // Keep leading audio intact for preview so 8s windowCache fingerprints stay stable.
                let trailingWeak = LocalASRAudioSegmenter.isTrailingPause(in: preview.slice)
                let quickCheck = LocalASRAudioSegmenter.trimSilence(preview.slice)
                guard quickCheck.hasSpeech else { return }
                do {
                    let output = try await LocalASREngine.shared.transcribePreview(
                        model: preview.model,
                        samples: preview.slice,
                        hotwords: preview.hotwords,
                        previousTranscript: preview.prevText,
                        hasWeakTrailingAudio: trailingWeak,
                        windowCache: preview.windowCache
                    )
                    let shouldEmit = self.lock.withLock { self.isActive && !self.isDisconnected }
                    guard shouldEmit, !output.text.isEmpty else { return }
                    let combined = LocalASRAudioSegmenter.joinSegments([preview.committedPrefix, output.text])
                    self.onResult?(.local(combined, isFinal: false, kind: "preview"))
                } catch is CancellationError {
                    return
                } catch {
                    AppLog.info("Local ASR preview skipped error=\(error.localizedDescription)")
                }
            }
        }
    }

    private static func makeColdTailRecall(
        fullVocabulary: String,
        activeAppBundleID: String,
        pass1Hotwords: [String]
    ) -> (@Sendable (String) -> [String])? {
        guard !fullVocabulary.isEmpty else { return nil }
        return { pass1Text in
            VocabularyLexicon.retrieveColdTailHotwords(
                from: pass1Text,
                vocabulary: fullVocabulary,
                activeAppBundleID: activeAppBundleID,
                alreadySentHotwords: pass1Hotwords,
                limit: 12
            )
        }
    }

    func finishSending() {
        if #available(macOS 26.0, *),
           let appleClient = lock.withLock({ self.appleStreamingClient as? AppleSpeechAnalyzerStreamingClient }) {
            appleClient.finishSending()
            return
        }

        let inFlightSegmentTask: Task<Void, Never>? = lock.withLock {
            guard isActive, !isDisconnected else { return nil }
            isActive = false
            previewTask?.cancel()
            previewTask = nil
            return segmentCommitTask
        }

        finalTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await LocalASREngine.shared.cancelActivePreview()
            await inFlightSegmentTask?.value

            let snapshot: (
                remainingSamples: [Float],
                committedSegments: [String],
                model: LocalASRModel,
                hotwords: [String],
                fullVocabulary: String,
                activeAppBundleID: String,
                windowCache: Qwen3ASRWindowFeatureCache,
                disconnected: Bool
            ) = self.lock.withLock {
                let tail: [Float]
                if self.committedSampleOffset < self.samples.count {
                    tail = Array(self.samples[self.committedSampleOffset..<self.samples.count])
                } else {
                    tail = []
                }
                return (
                    tail,
                    self.committedSegments,
                    self.model,
                    self.hotwords,
                    self.fullVocabulary,
                    self.activeAppBundleID,
                    self.activeWindowCache,
                    self.isDisconnected
                )
            }
            defer { snapshot.windowCache.clear() }

            guard !snapshot.disconnected else { return }

            do {
                let committedPrefix = LocalASRAudioSegmenter.joinSegments(snapshot.committedSegments)
                let trimmed = LocalASRAudioSegmenter.trimSilence(snapshot.remainingSamples)
                let tailText: String
                if trimmed.hasSpeech {
                    // Reuse 8s windowCache if the cache already holds leading windows for this untrimmed prefix;
                    // otherwise feed the trimmed slice for cleanest acoustic bounds.
                    let useCacheAlignedInput = snapshot.windowCache.cachedWindowCount > 0
                    let audioForDecode = useCacheAlignedInput ? snapshot.remainingSamples : trimmed.trimmed
                    let coldTailRecall = Self.makeColdTailRecall(
                        fullVocabulary: snapshot.fullVocabulary,
                        activeAppBundleID: snapshot.activeAppBundleID,
                        pass1Hotwords: snapshot.hotwords
                    )
                    let output = try await LocalASREngine.shared.transcribeFinal(
                        model: snapshot.model,
                        samples: audioForDecode,
                        hotwords: snapshot.hotwords,
                        previousTranscript: committedPrefix,
                        hasWeakTrailingAudio: trimmed.hasWeakTrailingAudio,
                        windowCache: useCacheAlignedInput ? snapshot.windowCache : nil,
                        coldTailRecall: coldTailRecall
                    )
                    let meanAcceptText = output.speculativeMeanAcceptedTokens
                        .map { String(format: "%.2f", $0) } ?? "n/a"
                    AppLog.info(
                        "Local ASR final complete model=\(snapshot.model.repositoryID) durationMs=\(output.durationMilliseconds) promptTokens=\(output.promptTokens) genTokens=\(output.generationTokens) lang=\(output.language ?? "auto") chars=\(output.text.count) twoPass=\(output.usedTwoPass) recalled=\(output.recalledHotwords.count) cachedWindows=\(output.cachedWindowHits) specRounds=\(output.speculativeVerifyRounds) meanAccept=\(meanAcceptText)"
                    )
                    tailText = output.text
                } else {
                    AppLog.info(
                        "Local ASR final skipped: no speech detected by VAD samples=\(snapshot.remainingSamples.count) model=\(snapshot.model.repositoryID)"
                    )
                    tailText = ""
                }

                let stillConnected = self.lock.withLock { !self.isDisconnected }
                guard stillConnected else { return }

                let finalText = LocalASRAudioSegmenter.joinSegments([committedPrefix, tailText])
                self.onResult?(.local(finalText, isFinal: true, kind: "final"))
                self.onFinish?()
            } catch is CancellationError {
                return
            } catch {
                let stillConnected = self.lock.withLock { !self.isDisconnected }
                guard stillConnected else { return }
                AppLog.error("Local ASR final transcription failed error=\(error.localizedDescription)")
                self.onError?(error)
            }
        }
    }

    func disconnect() {
        let existingAppleClient: AnyObject? = lock.withLock {
            isActive = false
            isDisconnected = true
            let apple = appleStreamingClient
            appleStreamingClient = nil
            previewTask?.cancel()
            previewTask = nil
            segmentCommitTask?.cancel()
            segmentCommitTask = nil
            finalTask?.cancel()
            finalTask = nil
            activeWindowCache.clear()
            samples.removeAll(keepingCapacity: false)
            committedSegments.removeAll(keepingCapacity: false)
            return apple
        }
        if #available(macOS 26.0, *),
           let appleClient = existingAppleClient as? AppleSpeechAnalyzerStreamingClient {
            appleClient.disconnect()
        }
        Task.detached(priority: .utility) {
            await LocalASREngine.shared.cancelActivePreview()
        }
    }
}
