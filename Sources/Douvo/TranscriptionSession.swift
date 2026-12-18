import Foundation

enum TranscriptionErrorMetadata {
    static let userInfoKey = "Douvo.TranscriptionErrorMetadata"
}

struct TranscriptionSessionError: Error, LocalizedError, Sendable {
    let domain: String
    let code: Int
    let localizedDescription: String
    let metadata: [String: String]

    var errorDescription: String? {
        localizedDescription
    }

    init(_ error: Error?) {
        guard let error else {
            domain = "Douvo.ASR"
            code = 0
            localizedDescription = "unknown"
            metadata = [:]
            return
        }

        let nsError = error as NSError
        domain = nsError.domain
        code = nsError.code
        localizedDescription = nsError.localizedDescription
        metadata = nsError.userInfo[TranscriptionErrorMetadata.userInfoKey] as? [String: String] ?? [:]
    }

    init(
        domain: String,
        code: Int,
        localizedDescription: String,
        metadata: [String: String] = [:]
    ) {
        self.domain = domain
        self.code = code
        self.localizedDescription = localizedDescription
        self.metadata = metadata
    }
}

/// Weak reference wrapper for use in `Task.detached` closures that cannot capture actors directly.
private struct WeakRef<T: AnyObject>: @unchecked Sendable {
    weak var value: T?
    init(_ value: T) { self.value = value }
}

struct AudioMeterSample: Equatable, Sendable {
    let level: Float
    let bands: AudioBandLevels?
    let decibels: Float?
}

/// Throttles high-frequency (31–94Hz) audio meter updates directly on the caller's thread
/// without spawning unstructured `Task`s or hopping onto an actor.
final class AudioMeterThrottler: @unchecked Sendable {
    private let lock = NSLock()
    private let minInterval: TimeInterval
    private var lastDeliveredTime: TimeInterval = -1
    private let clock: @Sendable () -> TimeInterval

    init(
        minInterval: TimeInterval = 1.0 / 30.0,
        clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.minInterval = minInterval
        self.clock = clock
    }

    func shouldDeliver() -> Bool {
        let now = clock()
        lock.lock()
        defer { lock.unlock() }
        if lastDeliveredTime < 0 || (now - lastDeliveredTime) >= minInterval {
            lastDeliveredTime = now
            return true
        }
        return false
    }

    func reset() {
        lock.lock()
        lastDeliveredTime = -1
        lock.unlock()
    }
}

/// Coalesces fallback `.audioLevel` events so at most one `Task` is in flight to
/// `TranscriptionSession` at a time instead of spawning 31–94 unstructured tasks/sec.
private final class AudioLevelEventCoalescer: @unchecked Sendable {
    private let lock = NSLock()
    private var isDelivering = false
    private var pendingSample: AudioMeterSample?
    private let throttler: AudioMeterThrottler

    init(minInterval: TimeInterval = 1.0 / 30.0) {
        self.throttler = AudioMeterThrottler(minInterval: minInterval)
    }

    func push(_ sample: AudioMeterSample, deliver: @escaping @Sendable (AudioMeterSample) async -> Void) {
        guard throttler.shouldDeliver() else { return }
        lock.lock()
        if isDelivering {
            pendingSample = sample
            lock.unlock()
            return
        }
        isDelivering = true
        lock.unlock()

        Task { [weak self] in
            var current: AudioMeterSample? = sample
            while let next = current {
                await deliver(next)
                guard let self else { return }
                current = self.takeNextPendingSampleOrFinish()
            }
        }
    }

    private func takeNextPendingSampleOrFinish() -> AudioMeterSample? {
        lock.withLock {
            if let queued = pendingSample {
                pendingSample = nil
                return queued
            }
            isDelivering = false
            return nil
        }
    }
}

enum TranscriptionSessionEvent: Sendable {
    case audioStarted
    case audioStartFailed(TranscriptionSessionError)
    case audioLevel(Float, AudioBandLevels?, Float?)
    case recordingSaved(String)
    case asrOpened(String)
    case asrResult(ASRRecognitionResult)
    case asrFinished(String)
    case asrError(String, TranscriptionSessionError?)
    case asrAuthError(String, TranscriptionSessionError?)
}

actor TranscriptionSession {
    typealias EventHandler = @MainActor @Sendable (TranscriptionSessionEvent) -> Void
    typealias AudioMeterHandler = @Sendable (AudioMeterSample) -> Void

    private let selection: ASRProviderSelection
    private let webASRClient: DoubaoASRClient?
    private let bageshuoASRClient: BageshuoASRClient?
    private let androidASRClient: DoubaoAndroidASRClient?
    private let chatterflyASRClient: ChatterflyASRClient?
    private let localASRClient: LocalASRClient?
    private let audioCapture: AudioCaptureManager
    private let onEvent: EventHandler
    private let onAudioMeter: AudioMeterHandler?
    private var audioStartTask: Task<Void, Never>?

    init(
        selection: ASRProviderSelection,
        audioCapture: AudioCaptureManager = AudioCaptureManager(),
        onAudioMeter: AudioMeterHandler? = nil,
        onEvent: @escaping EventHandler
    ) {
        let webASRClient = selection.usesWebASR ? DoubaoASRClient() : nil
        let bageshuoASRClient = selection.usesBageshuoASR ? BageshuoASRClient() : nil
        let androidASRClient = selection.usesAndroidASR ? DoubaoAndroidASRClient() : nil
        let chatterflyASRClient = selection.usesChatterflyASR ? ChatterflyASRClient() : nil
        let localASRClient = selection.usesLocalASR ? LocalASRClient() : nil
        self.selection = selection
        self.webASRClient = webASRClient
        self.bageshuoASRClient = bageshuoASRClient
        self.androidASRClient = androidASRClient
        self.chatterflyASRClient = chatterflyASRClient
        self.localASRClient = localASRClient
        self.audioCapture = audioCapture
        self.onEvent = onEvent
        self.onAudioMeter = onAudioMeter

        let onResult: @Sendable (ASRRecognitionResult) -> Void = { [weak self] result in
            Task { await self?.emit(.asrResult(result)) }
        }

        webASRClient?.onOpen = { [weak self] in
            Task { await self?.emit(.asrOpened("web")) }
        }
        webASRClient?.onResult = onResult
        webASRClient?.onFinish = { [weak self] in
            Task { await self?.emit(.asrFinished("web")) }
        }
        webASRClient?.onError = { [weak self] error in
            let info = TranscriptionSessionError(error)
            Task { await self?.emit(.asrError("web", info)) }
        }
        webASRClient?.onAuthError = { [weak self] error in
            let info = TranscriptionSessionError(error)
            Task { await self?.emit(.asrAuthError("web", info)) }
        }

        bageshuoASRClient?.onOpen = { [weak self] in
            Task { await self?.emit(.asrOpened("bageshuo")) }
        }
        bageshuoASRClient?.onResult = onResult
        bageshuoASRClient?.onFinish = { [weak self] in
            Task { await self?.emit(.asrFinished("bageshuo")) }
        }
        bageshuoASRClient?.onError = { [weak self] error in
            let info = TranscriptionSessionError(error)
            Task { await self?.emit(.asrError("bageshuo", info)) }
        }
        bageshuoASRClient?.onAuthError = { [weak self] error in
            let info = TranscriptionSessionError(error)
            Task { await self?.emit(.asrAuthError("bageshuo", info)) }
        }

        androidASRClient?.onOpen = { [weak self] in
            Task { await self?.emit(.asrOpened("android")) }
        }
        androidASRClient?.onResult = onResult
        androidASRClient?.onFinish = { [weak self] in
            Task { await self?.emit(.asrFinished("android")) }
        }
        androidASRClient?.onError = { [weak self] error in
            let info = TranscriptionSessionError(error)
            Task { await self?.emit(.asrError("android", info)) }
        }
        androidASRClient?.onAuthError = { [weak self] error in
            let info = TranscriptionSessionError(error)
            Task { await self?.emit(.asrAuthError("android", info)) }
        }

        chatterflyASRClient?.onOpen = { [weak self] in
            Task {
                await self?.emit(.asrOpened("chatterfly"))
            }
        }
        chatterflyASRClient?.onResult = onResult
        chatterflyASRClient?.onFinish = { [weak self] in
            Task { await self?.emit(.asrFinished("chatterfly")) }
        }
        chatterflyASRClient?.onError = { [weak self] error in
            let info = TranscriptionSessionError(error)
            Task { await self?.emit(.asrError("chatterfly", info)) }
        }
        chatterflyASRClient?.onAuthError = { [weak self] error in
            let info = TranscriptionSessionError(error)
            Task { await self?.emit(.asrAuthError("chatterfly", info)) }
        }

        localASRClient?.onOpen = { [weak self] in
            Task { await self?.emit(.asrOpened("local")) }
        }
        localASRClient?.onResult = onResult
        localASRClient?.onFinish = { [weak self] in
            Task { await self?.emit(.asrFinished("local")) }
        }
        localASRClient?.onError = { [weak self] error in
            let info = TranscriptionSessionError(error)
            Task { await self?.emit(.asrError("local", info)) }
        }

        audioCapture.onWebPCMData = { [weak webASRClient] data in
            webASRClient?.sendAudio(data)
        }
        audioCapture.onBageshuoPCMData = { [weak bageshuoASRClient] data in
            bageshuoASRClient?.sendAudio(data)
        }
        audioCapture.onAndroidOpusData = { [weak androidASRClient, weak chatterflyASRClient] data in
            androidASRClient?.sendAudio(data)
            chatterflyASRClient?.sendAudio(data)
        }
        audioCapture.onLocalFloatSamples = { [weak localASRClient] samples in
            localASRClient?.sendAudio(samples)
        }

        if let onAudioMeter {
            let throttler = AudioMeterThrottler()
            audioCapture.onAudioMeter = { level, bands, decibels in
                guard throttler.shouldDeliver() else { return }
                onAudioMeter(AudioMeterSample(level: level, bands: bands, decibels: decibels))
            }
            chatterflyASRClient?.onLevel = { level in
                guard throttler.shouldDeliver() else { return }
                onAudioMeter(AudioMeterSample(level: level, bands: nil, decibels: nil))
            }
        } else {
            let coalescer = AudioLevelEventCoalescer()
            audioCapture.onAudioMeter = { [weak self] level, bands, decibels in
                let sample = AudioMeterSample(level: level, bands: bands, decibels: decibels)
                coalescer.push(sample) { [weak self] latest in
                    await self?.emit(.audioLevel(latest.level, latest.bands, latest.decibels))
                }
            }
            chatterflyASRClient?.onLevel = { [weak self] level in
                let sample = AudioMeterSample(level: level, bands: nil, decibels: nil)
                coalescer.push(sample) { [weak self] latest in
                    await self?.emit(.audioLevel(latest.level, latest.bands, latest.decibels))
                }
            }
        }
    }

    func start(
        webParams: DoubaoASRParams?,
        bageshuoParams: BageshuoASRParams?,
        androidContext: String = "",
        androidVocabulary: String = "",
        localVocabulary: String = "",
        activeAppBundleID: String = "",
        localContextText: String = ""
    ) async throws {
        audioStartTask?.cancel()
        audioStartTask = nil

        if selection.usesWebASR {
            guard webParams != nil, webASRClient != nil else {
                throw NSError(domain: "Douvo.ASR", code: 10, userInfo: [NSLocalizedDescriptionKey: "Web recognition parameters are missing"])
            }
        }

        if selection.usesBageshuoASR {
            guard bageshuoParams != nil, bageshuoASRClient != nil else {
                throw NSError(domain: "Douvo.BageshuoASR", code: 10, userInfo: [NSLocalizedDescriptionKey: "Bage Shuo recognition parameters are missing"])
            }
        }

        if selection.usesAndroidASR {
            guard androidASRClient != nil else {
                throw NSError(domain: "Douvo.ASR", code: 11, userInfo: [NSLocalizedDescriptionKey: "Android recognition client is unavailable"])
            }
        }

        if selection.usesChatterflyASR {
            guard chatterflyASRClient != nil else {
                throw NSError(domain: "Douvo.ChatterflyASR", code: 10, userInfo: [NSLocalizedDescriptionKey: "Chatterfly recognition client is unavailable"])
            }
        }

        if selection.usesLocalASR {
            guard localASRClient != nil else {
                throw NSError(domain: "Douvo.LocalASR", code: 10, userInfo: [NSLocalizedDescriptionKey: "Local recognition client is unavailable"])
            }
        }

        var captureMode = AudioCaptureManager.CaptureMode()
        if selection.usesWebASR { captureMode.insert(.webPCM) }
        if selection.usesBageshuoASR { captureMode.insert(.bageshuoPCM) }
        if selection.usesAndroidASR { captureMode.insert(.androidOpus) }
        if selection.usesChatterflyASR { captureMode.insert(.androidOpus) }
        if selection.usesLocalASR { captureMode.insert(.localFloat) }

        guard !captureMode.isEmpty else {
            throw NSError(domain: "Douvo.ASR", code: 12, userInfo: [NSLocalizedDescriptionKey: "No ASR provider connected"])
        }

        // Transition non-blocking providers into `.connecting` / pre-connect buffering
        // immediately so t=0 audio packets are queued cleanly while all network
        // handshakes, ticket fetches, credentials, and session gates resolve in parallel.
        if selection.usesWebASR, let webParams, let webASRClient {
            webASRClient.connect(params: webParams)
        }
        if selection.usesBageshuoASR, let bageshuoParams, let bageshuoASRClient {
            bageshuoASRClient.connect(params: bageshuoParams)
        }
        if selection.usesChatterflyASR, let chatterflyASRClient {
            chatterflyASRClient.connect()
        }
        if selection.usesLocalASR, let localASRClient {
            localASRClient.connect(
                vocabulary: localVocabulary,
                activeAppBundleID: activeAppBundleID,
                contextText: localContextText
            )
        }
        if selection.usesAndroidASR {
            androidASRClient?.prepareForConnect()
        }

        // Launch microphone capture IMMEDIATELY in parallel with ASR provider connections.
        let audioCapture = self.audioCapture
        let weakSelf = WeakRef(self)
        let webASRClient = self.webASRClient
        let bageshuoASRClient = self.bageshuoASRClient
        let androidASRClient = self.androidASRClient
        let chatterflyASRClient = self.chatterflyASRClient
        let localASRClient = self.localASRClient
        audioStartTask = Task.detached {
            do {
                try Task.checkCancellation()
                try audioCapture.startCapture(mode: captureMode)
                try Task.checkCancellation()
                await weakSelf.value?.emit(.audioStarted)
            } catch is CancellationError {
                _ = audioCapture.stopCapture()
            } catch {
                guard !Task.isCancelled else {
                    _ = audioCapture.stopCapture()
                    return
                }
                webASRClient?.disconnect()
                bageshuoASRClient?.disconnect()
                androidASRClient?.finishSessionThenDisconnect()
                chatterflyASRClient?.disconnect()
                localASRClient?.disconnect()
                await weakSelf.value?.emit(.audioStartFailed(TranscriptionSessionError(error)))
            }
        }

        // Run asynchronous provider setup concurrently with microphone startup.
        enum ProviderConnectOutcome: Sendable {
            case android(connected: Bool, error: TranscriptionSessionError?)
            case cancelled
        }

        var androidConnected = false
        var wasCancelled = false

        if selection.usesAndroidASR, let androidASRClient {
            await withTaskGroup(of: ProviderConnectOutcome.self) { group in
                group.addTask {
                    do {
                        let credentials = try await DoubaoAndroidCredentialStore.ensureCredentials()
                        let usePersonalLexicon = DoubaoAndroidPersonalLexiconSynchronizer.shared.prepareForRecording(
                            vocabulary: androidVocabulary,
                            credentials: credentials
                        )
                        try await androidASRClient.connect(
                            credentials: credentials,
                            context: androidContext,
                            usePersonalLexicon: usePersonalLexicon
                        )
                        return .android(connected: true, error: nil)
                    } catch is CancellationError {
                        return .cancelled
                    } catch {
                        if Task.isCancelled {
                            return .cancelled
                        }
                        return .android(connected: false, error: TranscriptionSessionError(error))
                    }
                }

                for await outcome in group {
                    switch outcome {
                    case .android(let connected, let error):
                        androidConnected = connected
                        if let error {
                            await emit(.asrError("android", error))
                        }
                    case .cancelled:
                        wasCancelled = true
                    }
                }
            }
        }

        if wasCancelled || Task.isCancelled {
            audioStartTask?.cancel()
            audioStartTask = nil
            _ = audioCapture.stopCapture()
            throw CancellationError()
        }

        if !selection.usesWebASR && !selection.usesBageshuoASR && !androidConnected && !selection.usesChatterflyASR && !selection.usesLocalASR {
            audioStartTask?.cancel()
            audioStartTask = nil
            _ = audioCapture.stopCapture()
            throw NSError(domain: "Douvo.ASR", code: 12, userInfo: [NSLocalizedDescriptionKey: "No ASR provider connected"])
        }
    }

    func stop() async -> URL? {
        audioStartTask?.cancel()
        audioStartTask = nil
        let webASRClient = self.webASRClient
        let bageshuoASRClient = self.bageshuoASRClient
        let androidASRClient = self.androidASRClient
        let chatterflyASRClient = self.chatterflyASRClient
        let localASRClient = self.localASRClient
        var finishNotified = false
        let recordingURL = audioCapture.stopCapture {
            finishNotified = true
            webASRClient?.finishSending()
            bageshuoASRClient?.finishSending()
            androidASRClient?.finishSending()
            chatterflyASRClient?.finishSending()
            localASRClient?.finishSending()
        }
        if !finishNotified {
            webASRClient?.finishSending()
            bageshuoASRClient?.finishSending()
            androidASRClient?.finishSending()
            chatterflyASRClient?.finishSending()
            localASRClient?.finishSending()
        }
        if let recordingURL {
            await emit(.recordingSaved(recordingURL.path))
        }
        return recordingURL
    }

    func cancel() {
        audioStartTask?.cancel()
        audioStartTask = nil
        _ = audioCapture.stopCapture()
        webASRClient?.disconnect()
        bageshuoASRClient?.disconnect()
        androidASRClient?.finishSessionThenDisconnect()
        chatterflyASRClient?.disconnect()
        localASRClient?.disconnect()
    }

    private func emit(_ event: TranscriptionSessionEvent) async {
        await onEvent(event)
    }
}
