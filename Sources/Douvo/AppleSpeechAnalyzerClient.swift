@preconcurrency import AVFAudio
import CoreMedia
import Foundation
import Speech

// MARK: - Apple SpeechAnalyzer (macOS 26+) Availability & Asset Helper

enum AppleSpeechAssetState: String, Sendable, Equatable {
    case unavailableOS
    case unsupportedLocale
    case needsDownload
    case downloading
    case installed
}

enum AppleSpeechAnalyzerSupport {
    static var isSupportedOS: Bool {
        if #available(macOS 26.0, *) {
            return true
        }
        return false
    }

    static func resolveRequestedLocale(identifier: String? = nil) -> Locale {
        let trimmed = (identifier ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty, trimmed.lowercased() != "auto" {
            return Locale(identifier: trimmed)
        }
        return Locale(identifier: L10n.text(en: "en-US", zh: "zh-Hans-CN"))
    }

    static func checkAssetStatus(localeIdentifier: String? = nil) async -> AppleSpeechAssetState {
        guard #available(macOS 26.0, *) else {
            return .unavailableOS
        }
        let requested = resolveRequestedLocale(identifier: localeIdentifier)
        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: requested) else {
            return .unsupportedLocale
        }
        let transcriber = DictationTranscriber(locale: supported, preset: .progressiveLongDictation)
        let status = await AssetInventory.status(forModules: [transcriber])
        switch status {
        case .installed:
            return .installed
        case .downloading:
            return .downloading
        case .supported:
            return .needsDownload
        case .unsupported:
            return .unsupportedLocale
        @unknown default:
            return .needsDownload
        }
    }

    static func ensureAssetsInstalled(
        localeIdentifier: String? = nil,
        onProgress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Locale {
        guard #available(macOS 26.0, *) else {
            throw NSError(
                domain: "Douvo.AppleSpeech",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: L10n.text(
                    en: "Apple SpeechAnalyzer requires macOS 26 or later.",
                    zh: "Apple SpeechAnalyzer 需要 macOS 26 及以上系统。"
                )]
            )
        }

        let requested = resolveRequestedLocale(identifier: localeIdentifier)
        guard let supported = await DictationTranscriber.supportedLocale(equivalentTo: requested) else {
            throw NSError(
                domain: "Douvo.AppleSpeech",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: L10n.text(
                    en: "Apple SpeechAnalyzer does not support locale \(requested.identifier).",
                    zh: "Apple SpeechAnalyzer 暂不支持语言区域 \(requested.identifier)。"
                )]
            )
        }

        let transcriber = DictationTranscriber(locale: supported, preset: .progressiveLongDictation)
        let status = await AssetInventory.status(forModules: [transcriber])
        if status == .installed {
            onProgress?(1.0)
            return supported
        }

        _ = try? await AssetInventory.reserve(locale: supported)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            let progressTask = Task {
                while !Task.isCancelled {
                    let fraction = request.progress.fractionCompleted
                    onProgress?(max(0, min(1, fraction)))
                    if request.progress.isFinished { break }
                    try? await Task.sleep(nanoseconds: 150_000_000)
                }
            }
            defer { progressTask.cancel() }
            try await request.downloadAndInstall()
            onProgress?(1.0)
        }
        return supported
    }

    static func transcribeBatch(
        samples: [Float],
        hotwords: [String],
        localeIdentifier: String? = nil
    ) async throws -> LocalASRTranscriptionOutput {
        guard #available(macOS 26.0, *) else {
            throw NSError(
                domain: "Douvo.AppleSpeech",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Apple SpeechAnalyzer requires macOS 26 or later."]
            )
        }
        return try await AppleSpeechAnalyzerBatchRunner.transcribe(
            samples: samples,
            hotwords: hotwords,
            localeIdentifier: localeIdentifier
        )
    }
}

// MARK: - macOS 26+ Native Streaming DictationTranscriber Implementation

@available(macOS 26.0, *)
private enum AppleSpeechAudioConverter {
    static let sourceSampleRate: Double = 16_000

    static func makeSourceFormat() -> AVAudioFormat {
        AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: sourceSampleRate,
            channels: 1,
            interleaved: false
        )!
    }

    static func makePCMBuffer(
        from samples: [Float],
        sourceFormat: AVAudioFormat,
        targetFormat: AVAudioFormat,
        converter: AVAudioConverter?
    ) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty else { return nil }
        let frameCount = AVAudioFrameCount(samples.count)
        guard let srcBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: frameCount) else {
            return nil
        }
        srcBuffer.frameLength = frameCount
        if let dst = srcBuffer.floatChannelData?[0] {
            samples.withUnsafeBufferPointer { ptr in
                if let base = ptr.baseAddress {
                    dst.update(from: base, count: samples.count)
                }
            }
        }

        guard let converter, targetFormat != sourceFormat else {
            return srcBuffer
        }

        let ratio = targetFormat.sampleRate / sourceFormat.sampleRate
        let outCapacity = max(AVAudioFrameCount(ceil(Double(samples.count) * ratio)) + 64, 256)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return nil
        }

        final class OneShotInputState: @unchecked Sendable {
            var provided = false
        }
        let state = OneShotInputState()
        var convertError: NSError?
        let status = converter.convert(to: outBuffer, error: &convertError) { _, outStatus in
            if state.provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            state.provided = true
            outStatus.pointee = .haveData
            return srcBuffer
        }
        guard convertError == nil, status != .error, outBuffer.frameLength > 0 else {
            return nil
        }
        return outBuffer
    }
}

@available(macOS 26.0, *)
enum AppleSpeechAnalyzerBatchRunner {
    static func transcribe(
        samples: [Float],
        hotwords: [String],
        localeIdentifier: String? = nil
    ) async throws -> LocalASRTranscriptionOutput {
        let startTime = CFAbsoluteTimeGetCurrent()
        let audioSeconds = Double(samples.count) / AppleSpeechAudioConverter.sourceSampleRate
        guard !samples.isEmpty else {
            return LocalASRTranscriptionOutput(
                text: "",
                audioDurationSeconds: 0,
                inferenceDurationMs: 0,
                tokenCount: 0,
                usedTwoPass: false,
                recalledColdTailCount: 0,
                pass2DurationMs: 0
            )
        }

        let locale = try await AppleSpeechAnalyzerSupport.ensureAssetsInstalled(localeIdentifier: localeIdentifier)
        let transcriber = DictationTranscriber(
            locale: locale,
            contentHints: [],
            transcriptionOptions: [.punctuation],
            reportingOptions: [.frequentFinalization],
            attributeOptions: []
        )

        let sourceFormat = AppleSpeechAudioConverter.makeSourceFormat()
        let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
            compatibleWith: [transcriber],
            considering: sourceFormat
        ) ?? sourceFormat
        let converter = (targetFormat != sourceFormat)
            ? AVAudioConverter(from: sourceFormat, to: targetFormat)
            : nil

        let context = AnalysisContext()
        if !hotwords.isEmpty {
            context.contextualStrings[.general] = Array(hotwords.prefix(80))
        }

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        let analyzer = SpeechAnalyzer(
            modules: [transcriber],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
        )
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: targetFormat)

        let collectorTask = Task<String, Error> {
            var finalizedSegments: [String] = []
            var latestVolatile = ""
            for try await result in transcriber.results {
                let text = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                if result.isFinal {
                    if !text.isEmpty {
                        finalizedSegments.append(text)
                    }
                    latestVolatile = ""
                } else {
                    latestVolatile = text
                }
            }
            if !latestVolatile.isEmpty {
                finalizedSegments.append(latestVolatile)
            }
            return LocalASRAudioSegmenter.joinSegments(finalizedSegments)
        }

        try await analyzer.start(inputSequence: stream)

        // Feed audio in 0.25s chunks (4000 samples) to match real-time streaming behavior.
        let chunkSize = 4_000
        var offset = 0
        while offset < samples.count {
            let end = min(offset + chunkSize, samples.count)
            let slice = Array(samples[offset..<end])
            if let pcm = AppleSpeechAudioConverter.makePCMBuffer(
                from: slice,
                sourceFormat: sourceFormat,
                targetFormat: targetFormat,
                converter: converter
            ) {
                continuation.yield(AnalyzerInput(buffer: pcm))
            }
            offset = end
        }
        continuation.finish()
        try await analyzer.finalizeAndFinishThroughEndOfInput()

        let finalText = try await collectorTask.value
        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startTime) * 1000).rounded())
        return LocalASRTranscriptionOutput(
            text: finalText,
            audioDurationSeconds: audioSeconds,
            inferenceDurationMs: elapsedMs,
            tokenCount: finalText.count,
            usedTwoPass: false,
            recalledColdTailCount: 0,
            pass2DurationMs: 0
        )
    }
}

@available(macOS 26.0, *)
final class AppleSpeechAnalyzerStreamingClient: @unchecked Sendable {
    var onOpen: (@Sendable () -> Void)?
    var onResult: (@Sendable (ASRRecognitionResult) -> Void)?
    var onFinish: (@Sendable () -> Void)?
    var onError: (@Sendable (Error?) -> Void)?

    private let lock = NSLock()
    private var isActive = false
    private var isDisconnected = false
    private var isReadyForInput = false
    private var pendingChunks: [[Float]] = []
    private var sourceFormat = AppleSpeechAudioConverter.makeSourceFormat()
    private var targetFormat: AVAudioFormat?
    private var converter: AVAudioConverter?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private var startupTask: Task<Void, Never>?
    private var collectorTask: Task<String, Error>?
    private var finishTask: Task<Void, Never>?
    private var livePreviewEnabled = true

    func connect(
        hotwords: [String],
        livePreviewEnabled: Bool,
        localeIdentifier: String? = nil
    ) {
        lock.withLock {
            isActive = true
            isDisconnected = false
            isReadyForInput = false
            pendingChunks.removeAll(keepingCapacity: true)
            self.livePreviewEnabled = livePreviewEnabled
        }

        let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
        lock.withLock {
            inputContinuation = continuation
        }

        onOpen?()

        startupTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            do {
                let locale = try await AppleSpeechAnalyzerSupport.ensureAssetsInstalled(
                    localeIdentifier: localeIdentifier
                )
                let reporting: Set<DictationTranscriber.ReportingOption> = livePreviewEnabled
                    ? [.volatileResults, .frequentFinalization]
                    : [.frequentFinalization]
                let transcriber = DictationTranscriber(
                    locale: locale,
                    contentHints: [],
                    transcriptionOptions: [.punctuation],
                    reportingOptions: reporting,
                    attributeOptions: []
                )

                let srcFormat = self.lock.withLock { self.sourceFormat }
                let bestFormat = await SpeechAnalyzer.bestAvailableAudioFormat(
                    compatibleWith: [transcriber],
                    considering: srcFormat
                ) ?? srcFormat
                let conv = (bestFormat != srcFormat)
                    ? AVAudioConverter(from: srcFormat, to: bestFormat)
                    : nil

                let context = AnalysisContext()
                if !hotwords.isEmpty {
                    context.contextualStrings[.general] = Array(hotwords.prefix(80))
                }

                let analyzer = SpeechAnalyzer(
                    modules: [transcriber],
                    options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .lingering)
                )
                try await analyzer.setContext(context)
                try await analyzer.prepareToAnalyze(in: bestFormat)

                let collector = Task<String, Error> { [weak self] in
                    var finalizedSegments: [String] = []
                    var latestVolatile = ""
                    for try await result in transcriber.results {
                        let chunk = String(result.text.characters).trimmingCharacters(in: .whitespacesAndNewlines)
                        if result.isFinal {
                            if !chunk.isEmpty {
                                finalizedSegments.append(chunk)
                            }
                            latestVolatile = ""
                        } else {
                            latestVolatile = chunk
                        }

                        guard let self else { continue }
                        let shouldEmit = self.lock.withLock { !self.isDisconnected && self.livePreviewEnabled }
                        if shouldEmit {
                            let combinedParts = latestVolatile.isEmpty
                                ? finalizedSegments
                                : (finalizedSegments + [latestVolatile])
                            let combined = LocalASRAudioSegmenter.joinSegments(combinedParts)
                            if !combined.isEmpty {
                                self.onResult?(.local(
                                    combined,
                                    isFinal: false,
                                    kind: result.isFinal ? "apple_segment" : "apple_volatile"
                                ))
                            }
                        }
                    }
                    if !latestVolatile.isEmpty {
                        finalizedSegments.append(latestVolatile)
                    }
                    return LocalASRAudioSegmenter.joinSegments(finalizedSegments)
                }

                let shouldAbort: Bool = self.lock.withLock {
                    if self.isDisconnected {
                        return true
                    }
                    self.targetFormat = bestFormat
                    self.converter = conv
                    self.analyzer = analyzer
                    self.collectorTask = collector
                    return false
                }
                if shouldAbort {
                    continuation.finish()
                    await analyzer.cancelAndFinishNow()
                    collector.cancel()
                    return
                }

                try await analyzer.start(inputSequence: stream)

                let buffered: [[Float]] = self.lock.withLock {
                    self.isReadyForInput = true
                    let queued = self.pendingChunks
                    self.pendingChunks.removeAll(keepingCapacity: false)
                    return queued
                }
                for chunk in buffered {
                    self.yieldChunk(chunk)
                }

                AppLog.info("Apple SpeechAnalyzer ready locale=\(locale.identifier) hotwords=\(min(hotwords.count, 80))")
            } catch is CancellationError {
                return
            } catch {
                AppLog.error("Apple SpeechAnalyzer start failed error=\(error.localizedDescription)")
                self.lock.withLock {
                    self.isActive = false
                }
                self.onError?(error)
            }
        }
    }

    func sendAudio(_ chunk: [Float]) {
        guard !chunk.isEmpty else { return }
        let ready: Bool = lock.withLock {
            guard isActive, !isDisconnected else { return false }
            if !isReadyForInput {
                pendingChunks.append(chunk)
                return false
            }
            return true
        }
        if ready {
            yieldChunk(chunk)
        }
    }

    private func yieldChunk(_ chunk: [Float]) {
        let state: (AVAudioFormat, AVAudioFormat, AVAudioConverter?, AsyncStream<AnalyzerInput>.Continuation?) = lock.withLock {
            (sourceFormat, targetFormat ?? sourceFormat, converter, inputContinuation)
        }
        guard let continuation = state.3,
              let pcm = AppleSpeechAudioConverter.makePCMBuffer(
                  from: chunk,
                  sourceFormat: state.0,
                  targetFormat: state.1,
                  converter: state.2
              ) else {
            return
        }
        continuation.yield(AnalyzerInput(buffer: pcm))
    }

    func finishSending() {
        let tasks = lock.withLock { () -> (Task<Void, Never>?, AsyncStream<AnalyzerInput>.Continuation?) in
            guard isActive, !isDisconnected else { return (nil, nil) }
            isActive = false
            return (startupTask, inputContinuation)
        }

        finishTask = Task.detached(priority: .userInitiated) { [weak self] in
            guard let self else { return }
            await tasks.0?.value

            let snapshot = self.lock.withLock {
                (
                    disconnected: self.isDisconnected,
                    analyzer: self.analyzer,
                    collector: self.collectorTask,
                    continuation: self.inputContinuation
                )
            }
            guard !snapshot.disconnected else { return }

            snapshot.continuation?.finish()
            do {
                if let analyzer = snapshot.analyzer {
                    try await analyzer.finalizeAndFinishThroughEndOfInput()
                }
                let finalText = try await snapshot.collector?.value ?? ""
                let stillConnected = self.lock.withLock { !self.isDisconnected }
                guard stillConnected else { return }

                self.onResult?(.local(finalText, isFinal: true, kind: "apple_final"))
                self.onFinish?()
            } catch is CancellationError {
                return
            } catch {
                AppLog.error("Apple SpeechAnalyzer finalization failed error=\(error.localizedDescription)")
                self.onError?(error)
            }
        }
    }

    func disconnect() {
        let snapshot = lock.withLock { () -> (
            startup: Task<Void, Never>?,
            collector: Task<String, Error>?,
            finish: Task<Void, Never>?,
            continuation: AsyncStream<AnalyzerInput>.Continuation?,
            analyzer: SpeechAnalyzer?
        ) in
            isActive = false
            isDisconnected = true
            isReadyForInput = false
            pendingChunks.removeAll(keepingCapacity: false)
            let s = (startupTask, collectorTask, finishTask, inputContinuation, analyzer)
            startupTask = nil
            collectorTask = nil
            finishTask = nil
            inputContinuation = nil
            analyzer = nil
            return s
        }
        snapshot.continuation?.finish()
        snapshot.startup?.cancel()
        snapshot.collector?.cancel()
        snapshot.finish?.cancel()
        if let analyzer = snapshot.analyzer {
            Task.detached {
                await analyzer.cancelAndFinishNow()
            }
        }
    }
}
