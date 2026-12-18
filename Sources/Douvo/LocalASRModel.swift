import Combine
import Foundation
import HuggingFace
import MLX

// MARK: - Local ASR Model Catalog

struct LocalASRModel: Hashable, Identifiable, Sendable {
    enum Source: Hashable, Sendable {
        case huggingFace(repositoryID: String)
        case localDirectory(path: String)
    }

    let rawValue: String
    let displayName: String
    let detailText: String
    let downloadSizeText: String
    let source: Source

    var id: String { rawValue }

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
        case .localDirectory(let path):
            let url = URL(fileURLWithPath: path, isDirectory: true)
            return Self.isValidModelDirectory(url) ? url : nil
        case .huggingFace:
            guard let cacheURL else { return nil }
            return Self.resolveSnapshotDirectory(in: cacheURL)
        }
    }

    var isDownloaded: Bool {
        resolvedDirectoryURL != nil
    }

    static let qwen3ASR06B8Bit = LocalASRModel(
        rawValue: "qwen3ASR06B8Bit",
        displayName: "Qwen3-ASR 0.6B 8bit",
        detailText: "Fastest · low memory",
        downloadSizeText: "950 MB",
        source: .huggingFace(repositoryID: "mlx-community/Qwen3-ASR-0.6B-8bit")
    )

    static let qwen3ASR17B4Bit = LocalASRModel(
        rawValue: "qwen3ASR17B4Bit",
        displayName: "Qwen3-ASR 1.7B 4bit",
        detailText: "Recommended · best balance",
        downloadSizeText: "1.4 GB",
        source: .huggingFace(repositoryID: "mlx-community/Qwen3-ASR-1.7B-4bit")
    )

    static let qwen3ASR17B8Bit = LocalASRModel(
        rawValue: "qwen3ASR17B8Bit",
        displayName: "Qwen3-ASR 1.7B 8bit",
        detailText: "Highest accuracy",
        downloadSizeText: "2.4 GB",
        source: .huggingFace(repositoryID: "mlx-community/Qwen3-ASR-1.7B-8bit")
    )

    static let builtInCases: [LocalASRModel] = [
        .qwen3ASR06B8Bit,
        .qwen3ASR17B4Bit,
        .qwen3ASR17B8Bit
    ]

    private static let builtInCasesByRawValue: [String: LocalASRModel] = Dictionary(
        uniqueKeysWithValues: builtInCases.map { ($0.rawValue, $0) }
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
        source: Source
    ) {
        self.rawValue = rawValue
        self.displayName = displayName
        self.detailText = detailText
        self.downloadSizeText = downloadSizeText
        self.source = source
    }

    init?(rawValue: String) {
        if let builtIn = Self.builtInCasesByRawValue[rawValue] {
            self = builtIn
            return
        }
        guard let custom = LocalASRSettingsStore.customModels.first(where: { $0.rawValue == rawValue }) else {
            return nil
        }
        self = custom
    }

    static func localDirectory(id: String, displayName: String, path: String) -> LocalASRModel {
        LocalASRModel(
            rawValue: id,
            displayName: displayName,
            detailText: "Local Qwen3-ASR folder",
            downloadSizeText: "Local Folder",
            source: .localDirectory(path: path)
        )
    }

    static let downloadSnapshotFilePatterns = [
        "*.safetensors",
        "*.json",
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
        // Verify this is actually a Qwen3-ASR checkpoint rather than an arbitrary LLM folder.
        let configURL = directory.appendingPathComponent("config.json")
        if let data = try? Data(contentsOf: configURL),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let modelType = object["model_type"] as? String {
            return modelType.lowercased().contains("qwen3_asr")
        }
        return false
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

// MARK: - Settings Store

enum LocalASRSettingsStore {
    private enum Key {
        static let model = "localASR.model"
        static let livePreviewEnabled = "localASR.livePreviewEnabled"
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
            if let downloaded = LocalASRModel.allCases.first(where: \.isDownloaded) {
                return downloaded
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
                    en: "Folder does not contain a valid Qwen3-ASR MLX model (requires config.json with model_type qwen3_asr, .safetensors weights, and vocab.json/tokenizer.json).",
                    zh: "该文件夹不是有效的 Qwen3-ASR MLX 模型目录（需要包含 model_type 为 qwen3_asr 的 config.json、.safetensors 权重和 vocab.json/tokenizer.json）。"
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

    private struct ActiveDownload {
        let id: UUID
        let task: Task<Void, Never>
    }

    private var activeDownloads: [LocalASRModel: ActiveDownload] = [:]

    var activeDownloadCount: Int { activeDownloads.count }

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
            _ = try? Qwen3ASRModel.ensureTokenizerDirectory(for: targetSnapshot)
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

actor LocalASREngine {
    static let shared = LocalASREngine()

    private static let defaultIdleUnloadSeconds: UInt64 = 300

    private var loadedModelID: String?
    private var loadedModel: Qwen3ASRModel?
    private var inFlightLoad: (modelID: String, task: Task<Qwen3ASRModel, Error>)?
    private var idleUnloadTask: Task<Void, Never>?
    private var activePreviewCancel: AtomicCancelFlag?

    func ensureLoaded(model: LocalASRModel) async throws -> Qwen3ASRModel {
        cancelIdleUnload()
        if loadedModelID == model.rawValue, let loadedModel {
            scheduleIdleUnload()
            return loadedModel
        }

        if let inFlightLoad, inFlightLoad.modelID == model.rawValue {
            let instance = try await inFlightLoad.task.value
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

        // Unload previous model before loading a new one to keep memory footprint bounded.
        if loadedModel != nil {
            loadedModel = nil
            loadedModelID = nil
            Memory.clearCache()
        }

        let loadTask = Task<Qwen3ASRModel, Error> {
            let startedAt = ProcessInfo.processInfo.systemUptime
            AppLog.info("Local ASR loading model=\(model.repositoryID) path=\(modelDir.path)")
            let instance = try await Qwen3ASRModel.load(from: modelDir)
            let loadMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
            AppLog.info("Local ASR model ready model=\(model.repositoryID) loadMs=\(loadMs)")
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
        hasWeakTrailingAudio: Bool
    ) async throws -> Qwen3ASRTranscriptionOutput {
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

        let output = try instance.transcribe(
            samples: samples,
            hotwords: hotwords,
            previousTranscript: previousTranscript,
            hasWeakTrailingAudio: hasWeakTrailingAudio,
            shouldCancel: { cancelFlag.isCancelled }
        )
        scheduleIdleUnload()
        return output
    }

    func transcribeFinal(
        model: LocalASRModel,
        samples: [Float],
        hotwords: [String],
        previousTranscript: String,
        hasWeakTrailingAudio: Bool
    ) async throws -> Qwen3ASRTranscriptionOutput {
        activePreviewCancel?.cancel()
        let instance = try await ensureLoaded(model: model)
        let output = try instance.transcribe(
            samples: samples,
            hotwords: hotwords,
            previousTranscript: previousTranscript,
            hasWeakTrailingAudio: hasWeakTrailingAudio
        )
        scheduleIdleUnload()
        return output
    }

    func unload(ifMatching model: LocalASRModel? = nil) {
        if let model, loadedModelID != model.rawValue {
            return
        }
        cancelIdleUnload()
        activePreviewCancel?.cancel()
        loadedModel = nil
        loadedModelID = nil
        Memory.clearCache()
        AppLog.info("Local ASR model unloaded")
    }

    private func cancelIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = nil
    }

    private func scheduleIdleUnload() {
        idleUnloadTask?.cancel()
        idleUnloadTask = Task { [weak self] in
            do {
                try await Task.sleep(nanoseconds: Self.defaultIdleUnloadSeconds * 1_000_000_000)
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
    static let voiceRMSThreshold: Float = 0.0045
    static let pauseRMSThreshold: Float = 0.011

    /// Computes RMS energy of a slice.
    static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sumSquares: Float = 0
        for sample in samples {
            sumSquares += sample * sample
        }
        return sqrtf(sumSquares / Float(samples.count))
    }

    /// Trims leading and trailing near-silence while keeping a short acoustic margin (`marginMs`)
    /// so consonants and trailing syllables stay intact. Also reports whether the trailing audio
    /// window was very quiet (used to tighten Qwen3-ASR echo filtering).
    static func trimSilence(
        _ samples: [Float],
        marginMs: Int = 160,
        frameMs: Int = 20,
        threshold: Float = voiceRMSThreshold
    ) -> (trimmed: [Float], hasSpeech: Bool, hasWeakTrailingAudio: Bool) {
        guard !samples.isEmpty else {
            return ([], false, true)
        }
        let frameSize = max(1, (sampleRate * frameMs) / 1000)
        let marginSamples = (sampleRate * marginMs) / 1000

        var firstVoiceFrame: Int?
        var lastVoiceFrame: Int?
        var frameIndex = 0
        var offset = 0
        while offset < samples.count {
            let end = min(offset + frameSize, samples.count)
            let energy = rms(samples[offset..<end])
            if energy >= threshold {
                if firstVoiceFrame == nil {
                    firstVoiceFrame = frameIndex
                }
                lastVoiceFrame = frameIndex
            }
            offset = end
            frameIndex += 1
        }

        guard let first = firstVoiceFrame, let last = lastVoiceFrame else {
            return ([], false, true)
        }

        let voiceEndSample = min(samples.count, (last + 1) * frameSize)
        let trailingSilenceSamples = samples.count - voiceEndSample
        // Trailing >= 450ms of silence is the classic condition where LLM-ASR can echo dictionary words.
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
    private var livePreviewEnabled = true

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

    func connect(
        model: LocalASRModel = LocalASRSettingsStore.model,
        vocabulary: String = LocalLLMSettingsStore.effectiveVocabulary,
        activeAppBundleID: String = "",
        livePreviewEnabled: Bool = LocalASRSettingsStore.livePreviewEnabled
    ) {
        let rankedHotwords = VocabularyLexicon.rankedASRHotwords(
            from: vocabulary,
            activeAppBundleID: activeAppBundleID,
            limit: 80
        )

        lock.withLock {
            self.isActive = true
            self.isDisconnected = false
            self.didTriggerPrewarm = false
            self.model = model
            self.hotwords = rankedHotwords
            self.livePreviewEnabled = livePreviewEnabled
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

        var shouldPrewarmModel: LocalASRModel?
        var segmentToCommit: (slice: [Float], newOffset: Int, model: LocalASRModel, hotwords: [String], prevText: String)?
        var previewPayload: (slice: [Float], model: LocalASRModel, hotwords: [String], prevText: String, committedPrefix: String)?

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

            // 1. Long-utterance silence-boundary segment pre-transcription so stop latency stays low.
            if !isSegmentCommitInFlight, uncommittedCount >= Self.softSegmentThresholdSamples {
                let reachedHardCap = uncommittedCount >= Self.hardSegmentCapSamples
                let hasPause = samples.count >= Self.trailingPauseWindowSamples
                    && LocalASRAudioSegmenter.rms(
                        samples[(samples.count - Self.trailingPauseWindowSamples)..<samples.count]
                    ) < LocalASRAudioSegmenter.pauseRMSThreshold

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
                        isSegmentCommitInFlight = true
                        segmentToCommit = (slice, cutIndex, model, hotwords, prevText)
                    }
                }
            }

            // 2. Optional live preview during recording when GPU is idle.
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
                previewPayload = (slice, model, hotwords, committedPrefix, committedPrefix)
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
                do {
                    let segmentText: String
                    if trimmed.hasSpeech {
                        let output = try await LocalASREngine.shared.transcribeFinal(
                            model: segment.model,
                            samples: trimmed.trimmed,
                            hotwords: segment.hotwords,
                            previousTranscript: segment.prevText,
                            hasWeakTrailingAudio: trimmed.hasWeakTrailingAudio
                        )
                        segmentText = output.text
                    } else {
                        segmentText = ""
                    }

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
                let trimmed = LocalASRAudioSegmenter.trimSilence(preview.slice)
                guard trimmed.hasSpeech else { return }
                do {
                    let output = try await LocalASREngine.shared.transcribePreview(
                        model: preview.model,
                        samples: trimmed.trimmed,
                        hotwords: preview.hotwords,
                        previousTranscript: preview.prevText,
                        hasWeakTrailingAudio: trimmed.hasWeakTrailingAudio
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

    func finishSending() {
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
                disconnected: Bool
            ) = self.lock.withLock {
                let tail: [Float]
                if self.committedSampleOffset < self.samples.count {
                    tail = Array(self.samples[self.committedSampleOffset..<self.samples.count])
                } else {
                    tail = []
                }
                return (tail, self.committedSegments, self.model, self.hotwords, self.isDisconnected)
            }

            guard !snapshot.disconnected else { return }

            do {
                let committedPrefix = LocalASRAudioSegmenter.joinSegments(snapshot.committedSegments)
                let trimmed = LocalASRAudioSegmenter.trimSilence(snapshot.remainingSamples)
                let tailText: String
                if trimmed.hasSpeech {
                    let output = try await LocalASREngine.shared.transcribeFinal(
                        model: snapshot.model,
                        samples: trimmed.trimmed,
                        hotwords: snapshot.hotwords,
                        previousTranscript: committedPrefix,
                        hasWeakTrailingAudio: trimmed.hasWeakTrailingAudio
                    )
                    AppLog.info(
                        "Local ASR final complete model=\(snapshot.model.repositoryID) durationMs=\(output.durationMilliseconds) promptTokens=\(output.promptTokens) genTokens=\(output.generationTokens) lang=\(output.language ?? "auto") chars=\(output.text.count)"
                    )
                    tailText = output.text
                } else {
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
        lock.withLock {
            isActive = false
            isDisconnected = true
            previewTask?.cancel()
            previewTask = nil
            segmentCommitTask?.cancel()
            segmentCommitTask = nil
            finalTask?.cancel()
            finalTask = nil
            samples.removeAll(keepingCapacity: false)
            committedSegments.removeAll(keepingCapacity: false)
        }
        Task.detached(priority: .utility) {
            await LocalASREngine.shared.cancelActivePreview()
        }
    }
}
