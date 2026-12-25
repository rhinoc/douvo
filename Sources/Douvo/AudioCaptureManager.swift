@preconcurrency import AVFoundation
import AudioToolbox
import Foundation

private final class ReusableAudioInputProvider: @unchecked Sendable {
    private var buffer: AVAudioPCMBuffer?
    private var didProvideInput = false

    func prepare(_ buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
        didProvideInput = false
    }

    func clear() {
        buffer = nil
        didProvideInput = false
    }

    func nextBuffer(_ outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        guard !didProvideInput, let buffer else {
            outStatus.pointee = .noDataNow
            return nil
        }

        didProvideInput = true
        outStatus.pointee = .haveData
        return buffer
    }
}

struct AudioInputConditioner {
    private static let highPassCoefficient: Float = 0.995

    private var previousInput: Float = 0
    private var previousOutput: Float = 0

    mutating func reset() {
        previousInput = 0
        previousOutput = 0
    }

    mutating func processInPlace(_ samples: inout [Float]) {
        samples.withUnsafeMutableBufferPointer { buffer in
            processInPlace(buffer)
        }
    }

    mutating func processInPlace(_ samples: UnsafeMutableBufferPointer<Float>) {
        for index in samples.indices {
            let rawSample = samples[index]
            let sample = rawSample.isFinite ? rawSample : 0
            let filtered = sample - previousInput + Self.highPassCoefficient * previousOutput
            previousInput = sample
            previousOutput = filtered
            samples[index] = max(-1, min(1, filtered))
        }
    }

    mutating func process(_ samples: [Float]) -> [Float] {
        var copy = samples
        processInPlace(&copy)
        return copy
    }

    mutating func process(_ samples: UnsafeBufferPointer<Float>) -> [Float] {
        var output = Array(samples)
        processInPlace(&output)
        return output
    }
}

struct AudioLevelVisualizer {
    private static let minimumDecibels: Float = -60
    private static let maximumDecibels: Float = -18
    private static let minimumRMS: Float = 0.000_001
    static let silenceDecibels: Float = -96

    static func decibels(fromRMS rms: Float) -> Float {
        guard rms.isFinite, rms > 0 else { return silenceDecibels }
        return max(silenceDecibels, 20 * log10f(max(rms, minimumRMS)))
    }

    static func approximateDecibels(fromLevel level: Float) -> Float {
        let clamped = max(0, min(1, level))
        guard clamped > 0.0001 else { return silenceDecibels }
        let normalized = pow(clamped, 1 / 0.68)
        return minimumDecibels + normalized * (maximumDecibels - minimumDecibels)
    }

    static func level(fromRMS rms: Float) -> Float {
        guard rms.isFinite, rms > 0 else { return 0 }

        let decibels = 20 * log10f(max(rms, minimumRMS))
        let normalized = (decibels - minimumDecibels) / (maximumDecibels - minimumDecibels)
        let clamped = max(0, min(1, normalized))
        return pow(clamped, 0.68)
    }

    static func normalizedVoiceLevel(from level: Float, noiseFloor: Float) -> Float {
        let clampedLevel = max(0, min(1, level))
        let clampedNoiseFloor = max(0, min(0.95, noiseFloor))
        guard clampedLevel > clampedNoiseFloor else { return 0 }

        let normalized = (clampedLevel - clampedNoiseFloor) / (1 - clampedNoiseFloor)
        return max(0, min(1, normalized))
    }
}

struct AdaptiveVoiceEnvelope: Sendable {
    private static let defaultInitialFloorDB: Float = -62
    private static let defaultInitialPeakSpanDB: Float = 22
    private static let minimumFloorDB: Float = -76
    private static let maximumFloorDB: Float = -24
    private static let minimumDynamicSpanDB: Float = 10
    private static let minimumPeakHeadroomDB: Float = 14
    private static let maximumPeakDB: Float = -6
    private static let digitalSilenceCutoffDB: Float = -74
    private static let defaultNoiseFloorSetting: Float = 0.2
    private static let steadyWindowCapacity = 16
    private static let steadySpreadThresholdDB: Float = 6.0

    private(set) var roomFloorDB: Float
    private(set) var speechPeakDB: Float
    private var recentDBWindow: [Float] = []
    private var recentDBWriteIndex = 0

    init(initialFloorDB: Float = AdaptiveVoiceEnvelope.defaultInitialFloorDB) {
        let clampedFloor = max(Self.minimumFloorDB, min(Self.maximumFloorDB, initialFloorDB))
        self.roomFloorDB = clampedFloor
        self.speechPeakDB = min(Self.maximumPeakDB, clampedFloor + Self.defaultInitialPeakSpanDB)
    }

    mutating func reset(initialFloorDB: Float = AdaptiveVoiceEnvelope.defaultInitialFloorDB) {
        let clampedFloor = max(Self.minimumFloorDB, min(Self.maximumFloorDB, initialFloorDB))
        roomFloorDB = clampedFloor
        speechPeakDB = min(Self.maximumPeakDB, clampedFloor + Self.defaultInitialPeakSpanDB)
        recentDBWindow.removeAll(keepingCapacity: true)
        recentDBWriteIndex = 0
    }

    mutating func step(
        decibels rawDecibels: Float,
        dt rawDT: Float,
        noiseFloorSetting: Float = AdaptiveVoiceEnvelope.defaultNoiseFloorSetting
    ) -> Float {
        let dt = max(0.004, min(0.25, rawDT.isFinite ? rawDT : (1 / 31.25)))
        let db = rawDecibels.isFinite ? rawDecibels : AudioLevelVisualizer.silenceDecibels

        guard db > Self.digitalSilenceCutoffDB else {
            roomFloorDB += (Self.minimumFloorDB - roomFloorDB) * (1 - exp(-dt / 0.35))
            recentDBWindow.removeAll(keepingCapacity: true)
            recentDBWriteIndex = 0
            return 0
        }

        if recentDBWindow.count < Self.steadyWindowCapacity {
            recentDBWindow.append(db)
        } else {
            recentDBWindow[recentDBWriteIndex] = db
            recentDBWriteIndex = (recentDBWriteIndex + 1) % Self.steadyWindowCapacity
        }

        let isSteadyAmbient: Bool
        let windowMinDB: Float
        if recentDBWindow.count == Self.steadyWindowCapacity,
           let minVal = recentDBWindow.min(),
           let maxVal = recentDBWindow.max()
        {
            windowMinDB = minVal
            isSteadyAmbient = (maxVal - minVal) < Self.steadySpreadThresholdDB
        } else {
            windowMinDB = db
            isSteadyAmbient = false
        }

        // Adapt quickly downward in quieter rooms, lock onto sustained steady ambient noise
        // (low dB variance over ~0.5s), and move very slowly during dynamic speech.
        if db < roomFloorDB {
            roomFloorDB += (db - roomFloorDB) * (1 - exp(-dt / 0.18))
        } else if db < roomFloorDB + 7.5 {
            roomFloorDB += (db - roomFloorDB) * (1 - exp(-dt / 0.55))
        } else if isSteadyAmbient, windowMinDB > roomFloorDB {
            roomFloorDB += (windowMinDB - roomFloorDB) * (1 - exp(-dt / 0.30))
        } else {
            roomFloorDB += (db - roomFloorDB) * (1 - exp(-dt / 12.0))
        }
        roomFloorDB = max(Self.minimumFloorDB, min(Self.maximumFloorDB, roomFloorDB))

        // Track active speaker peak so whispers and normal voices both occupy a crisp visible range.
        let targetPeak = max(db, roomFloorDB + Self.minimumPeakHeadroomDB)
        if targetPeak > speechPeakDB {
            speechPeakDB += (targetPeak - speechPeakDB) * (1 - exp(-dt / 0.10))
        } else {
            speechPeakDB += (targetPeak - speechPeakDB) * (1 - exp(-dt / 1.8))
        }
        speechPeakDB = max(roomFloorDB + Self.minimumPeakHeadroomDB, min(Self.maximumPeakDB, speechPeakDB))

        // Honor the user's "Ignore Noise" setting as a margin offset above the learned room floor.
        let clampedSetting = max(0.05, min(0.45, noiseFloorSetting.isFinite ? noiseFloorSetting : Self.defaultNoiseFloorSetting))
        let gateMarginDB = max(2.0, min(10.5, 4.5 + (clampedSetting - Self.defaultNoiseFloorSetting) * 18.0))
        let gateFloor = roomFloorDB + gateMarginDB
        let span = max(Self.minimumDynamicSpanDB, speechPeakDB - gateFloor)
        let rawNorm = max(0, min(1, (db - gateFloor) / span))
        guard rawNorm > 0 else { return 0 }

        // Keep high peak-to-valley contrast so syllables stay crisp rather than flat-topping.
        return pow(rawNorm, 0.92)
    }
}

struct AudioBandLevels: Equatable, Sendable {
    var low: Float
    var mid: Float
    var high: Float

    static let zero = AudioBandLevels(low: 0, mid: 0, high: 0)

    static func synthesized(from level: Float) -> AudioBandLevels {
        let clamped = max(0, min(1, level))
        return AudioBandLevels(
            low: clamped,
            mid: min(1, clamped * 0.85),
            high: min(1, clamped * 0.65)
        )
    }

    func normalized(noiseFloor: Float) -> AudioBandLevels {
        AudioBandLevels(
            low: AudioLevelVisualizer.normalizedVoiceLevel(from: low, noiseFloor: noiseFloor),
            mid: AudioLevelVisualizer.normalizedVoiceLevel(from: mid, noiseFloor: noiseFloor),
            high: AudioLevelVisualizer.normalizedVoiceLevel(from: high, noiseFloor: noiseFloor)
        )
    }
}

struct AudioBandAnalyzer {
    // 16 kHz 1-pole crossover coefficients: ~350 Hz (low/mid) and ~2200 Hz (mid/high).
    private static let lowPassAlpha: Float = 0.121
    private static let midPassAlpha: Float = 0.463

    private var lowState: Float = 0
    private var midState: Float = 0

    mutating func reset() {
        lowState = 0
        midState = 0
    }

    mutating func analyze(_ samples: [Float]) -> AudioBandLevels {
        samples.withUnsafeBufferPointer { buffer in
            analyzeWithRMS(buffer).bands
        }
    }

    mutating func analyzeWithRMS(_ samples: UnsafeBufferPointer<Float>) -> (rms: Float, bands: AudioBandLevels) {
        guard !samples.isEmpty else { return (0, .zero) }

        var fullSumSq: Float = 0
        var lowSumSq: Float = 0
        var midSumSq: Float = 0
        var highSumSq: Float = 0

        for sample in samples {
            let x = sample.isFinite ? sample : 0
            fullSumSq += x * x
            lowState += Self.lowPassAlpha * (x - lowState)
            midState += Self.midPassAlpha * (x - midState)

            let low = lowState
            let mid = midState - lowState
            let high = x - midState

            lowSumSq += low * low
            midSumSq += mid * mid
            highSumSq += high * high
        }

        let invCount = 1 / Float(samples.count)
        let rms = sqrtf(fullSumSq * invCount)
        let lowRMS = sqrtf(lowSumSq * invCount)
        let midRMS = sqrtf(midSumSq * invCount) * 1.25
        let highRMS = sqrtf(highSumSq * invCount) * 1.85

        return (
            rms,
            AudioBandLevels(
                low: AudioLevelVisualizer.level(fromRMS: lowRMS),
                mid: AudioLevelVisualizer.level(fromRMS: midRMS),
                high: AudioLevelVisualizer.level(fromRMS: highRMS)
            )
        )
    }
}

struct FloatSampleCursorBuffer {
    private static let compactThreshold = 4096

    private var storage: [Float] = []
    private var readIndex = 0

    var count: Int {
        storage.count - readIndex
    }

    var isEmpty: Bool {
        readIndex >= storage.count
    }

    mutating func append(_ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        storage.append(contentsOf: samples)
    }

    mutating func append(repeating value: Float, count: Int) {
        guard count > 0 else { return }
        storage.append(contentsOf: repeatElement(value, count: count))
    }

    mutating func consumeFrames(ofSize frameSize: Int, _ body: (UnsafeBufferPointer<Float>) -> Void) {
        guard frameSize > 0, count >= frameSize else { return }
        storage.withUnsafeBufferPointer { buffer in
            while storage.count - readIndex >= frameSize {
                let start = readIndex
                let end = start + frameSize
                readIndex = end
                body(UnsafeBufferPointer(rebasing: buffer[start..<end]))
            }
        }
        compactIfNeeded()
    }

    mutating func reset() {
        storage.removeAll(keepingCapacity: true)
        readIndex = 0
    }

    private mutating func compactIfNeeded() {
        if readIndex >= storage.count {
            storage.removeAll(keepingCapacity: true)
            readIndex = 0
        } else if readIndex >= Self.compactThreshold, readIndex * 2 >= storage.count {
            storage.removeSubrange(0..<readIndex)
            readIndex = 0
        }
    }
}

struct ByteCursorBuffer {
    private static let compactThreshold = 16_384

    private var storage = Data()
    private var readIndex = 0

    var count: Int {
        storage.count - readIndex
    }

    var isEmpty: Bool {
        readIndex >= storage.count
    }

    mutating func append(_ data: Data) {
        guard !data.isEmpty else { return }
        storage.append(data)
    }

    mutating func appendZeroBytes(_ count: Int) {
        guard count > 0 else { return }
        storage.append(Data(count: count))
    }

    mutating func popPacket(byteCount: Int) -> Data? {
        guard byteCount > 0, count >= byteCount else { return nil }
        let start = readIndex
        let end = start + byteCount
        let packet = storage.subdata(in: start..<end)
        readIndex = end
        compactIfNeeded()
        return packet
    }

    mutating func popRemainder(paddedTo byteCount: Int) -> Data? {
        guard !isEmpty else { return nil }
        let remaining = count
        if remaining < byteCount {
            storage.append(Data(count: byteCount - remaining))
        }
        let packet = storage.subdata(in: readIndex..<(readIndex + byteCount))
        readIndex += byteCount
        compactIfNeeded()
        return packet
    }

    mutating func reset() {
        storage.removeAll(keepingCapacity: true)
        readIndex = 0
    }

    private mutating func compactIfNeeded() {
        if readIndex >= storage.count {
            storage.removeAll(keepingCapacity: true)
            readIndex = 0
        } else if readIndex >= Self.compactThreshold, readIndex * 2 >= storage.count {
            storage.removeSubrange(0..<readIndex)
            readIndex = 0
        }
    }
}

final class AudioCaptureManager: @unchecked Sendable {
    struct CaptureMode: OptionSet, Sendable {
        let rawValue: Int

        static let webPCM = CaptureMode(rawValue: 1 << 0)
        static let bageshuoPCM = CaptureMode(rawValue: 1 << 1)
        static let androidOpus = CaptureMode(rawValue: 1 << 2)
        static let localFloat = CaptureMode(rawValue: 1 << 3)

        var usesWebPCM: Bool { contains(.webPCM) }
        var usesBageshuoPCM: Bool { contains(.bageshuoPCM) }
        var usesAndroidOpus: Bool { contains(.androidOpus) }
        var usesLocalFloat: Bool { contains(.localFloat) }
    }

    private enum CaptureState {
        case idle
        case starting(id: UUID, stopRequested: Bool)
        case capturing(id: UUID)
        case stopping(id: UUID)
    }

    private var audioEngine: AVAudioEngine?
    private var appliedInputDeviceID: AudioDeviceID?
    private var appliedDeviceGeneration: UInt64 = 0
    private var converter: AVAudioConverter?
    private var converterInputFormat: AVAudioFormat?
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var conversionOutputBuffer: AVAudioPCMBuffer?
    private let conversionInputProvider = ReusableAudioInputProvider()
    private var captureMode: CaptureMode = .webPCM
    private var opusEncoder: OpusPacketEncoder?
    private let stateLock = NSLock()
    private var captureState: CaptureState = .idle
    private var chunkCount = 0
    private var levelSampleCount = 0
    private var levelMin: Float = .greatestFiniteMagnitude
    private var levelMax: Float = 0
    private var levelLast: Float = 0
    private var levelSummarySamples: [String] = []
    private var webPCMChunkCount = 0
    private var webPCMByteCount = 0
    private var webPCMSummarySamples: [String] = []
    private var androidOpusPacketCount = 0
    private var androidOpusByteCount = 0
    private var androidOpusSummarySamples: [String] = []
    private var bageshuoPCMChunkCount = 0
    private var bageshuoPCMByteCount = 0
    private var bageshuoPCMSummarySamples: [String] = []

    // Align outbound packets to the doubao web client: 2048 samples @16kHz ≈ 128ms.
    private static let packetSampleCount = 2048
    private static let packetByteCount = packetSampleCount * 2
    // Bage Shuo's default realtime frame is 200ms of 16kHz mono S16LE audio.
    private static let bageshuoPacketSampleCount = 3200
    private static let bageshuoPacketByteCount = bageshuoPacketSampleCount * 2
    private static let levelBufferSampleCount: AVAudioFrameCount = 512
    private static let tailSilencePacketCount = 1
    private static let opusFrameSampleCount = 320
    static let androidOpusTailSilenceFrameCount = 5
    private static let maxSummarySamples = 12
    private var pcmAccumulator = ByteCursorBuffer()
    private var bageshuoPCMAccumulator = ByteCursorBuffer()
    private var opusSampleAccumulator = FloatSampleCursorBuffer()
    private var debugAudioRecorder: RecentAudioRecorder?
    private var inputConditioner = AudioInputConditioner()
    private var bandAnalyzer = AudioBandAnalyzer()

    var onAudioData: ((Data) -> Void)?
    var onWebPCMData: ((Data) -> Void)?
    var onBageshuoPCMData: ((Data) -> Void)?
    var onAndroidOpusData: ((Data) -> Void)?
    var onLocalFloatSamples: (([Float]) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onAudioMeter: ((Float, AudioBandLevels, Float) -> Void)?

    /// Pre-initializes `AVAudioEngine` and its CoreAudio `inputNode` graph in the background
    /// without calling `start()`, avoiding the 2s+ cold-start stall on the first recording
    /// (especially with USB microphones) while keeping the macOS microphone indicator off.
    func prewarmEngineIfAuthorized() {
        guard AVCaptureDevice.authorizationStatus(for: .audio) == .authorized else {
            return
        }
        let shouldPrewarm = withStateLock { () -> Bool in
            guard case .idle = captureState, audioEngine == nil else {
                return false
            }
            return true
        }
        guard shouldPrewarm else { return }

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self else { return }
            let t0 = CFAbsoluteTimeGetCurrent()
            let engine = AVAudioEngine()
            let inputNode = engine.inputNode
            let inputFormat = inputNode.inputFormat(forBus: 0)
            guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
                return
            }

            let installed = self.withStateLock { () -> Bool in
                guard case .idle = self.captureState, self.audioEngine == nil else {
                    return false
                }
                self.audioEngine = engine
                return true
            }
            if installed {
                let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - t0) * 1_000)
                AppLog.info("Audio engine prewarmed ms=\(elapsedMs) sampleRate=\(inputFormat.sampleRate) channels=\(inputFormat.channelCount)")
            }
        }
    }

    func startCapture(mode: CaptureMode = .webPCM) throws {
        let captureID = UUID()
        guard beginStartingCapture(id: captureID) else { return }

        let t0 = CFAbsoluteTimeGetCurrent()
        // Reuse the engine across recordings to avoid repeated hardware initialization.
        // Virtual audio devices (Feishu, Zoom) and USB mics can take 2-3+ seconds on a cold AVAudioEngine().
        var engine: AVAudioEngine
        var reusedEngine = false
        let existingEngine = withStateLock { audioEngine }
        if let existing = existingEngine {
            engine = existing
            reusedEngine = true
            AppLog.info("Audio reusing existing engine")
        } else {
            engine = AVAudioEngine()
            withStateLock { audioEngine = engine }
            AppLog.info("Audio created new engine")
        }
        let t1 = CFAbsoluteTimeGetCurrent()
        var inputNode = engine.inputNode
        let t2 = CFAbsoluteTimeGetCurrent()
        do {
            try applySelectedInputDevice(to: inputNode, reusedEngine: reusedEngine)
        } catch where reusedEngine {
            AppLog.info("Audio discarding reused engine after input device apply failed error=\(error.localizedDescription)")
            discardEngine()
            engine = AVAudioEngine()
            audioEngine = engine
            reusedEngine = false
            inputNode = engine.inputNode
            do {
                try applySelectedInputDevice(to: inputNode, reusedEngine: false)
            } catch {
                finishStartFailure(id: captureID, inputNode: nil)
                throw error
            }
        } catch {
            finishStartFailure(id: captureID, inputNode: nil)
            throw error
        }
        let t3 = CFAbsoluteTimeGetCurrent()
        var inputFormat = inputNode.inputFormat(forBus: 0)
        if reusedEngine && (inputFormat.sampleRate <= 0 || inputFormat.channelCount == 0) {
            AppLog.info("Audio discarding reused engine after invalid input format sampleRate=\(inputFormat.sampleRate) channels=\(inputFormat.channelCount)")
            discardEngine()
            engine = AVAudioEngine()
            audioEngine = engine
            reusedEngine = false
            inputNode = engine.inputNode
            do {
                try applySelectedInputDevice(to: inputNode, reusedEngine: false)
            } catch {
                finishStartFailure(id: captureID, inputNode: nil)
                throw error
            }
            inputFormat = inputNode.inputFormat(forBus: 0)
        }
        let t4 = CFAbsoluteTimeGetCurrent()
        AppLog.info("Audio input format sampleRate=\(inputFormat.sampleRate) channels=\(inputFormat.channelCount)")
        AppLog.info("Audio init timing engine=\(Int((t1-t0)*1000))ms inputNode=\(Int((t2-t1)*1000))ms applyDevice=\(Int((t3-t2)*1000))ms queryFormat=\(Int((t4-t3)*1000))ms")

        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            AppLog.error("Audio input unavailable sampleRate=\(inputFormat.sampleRate) channels=\(inputFormat.channelCount)")
            finishStartFailure(id: captureID, inputNode: nil)
            throw NSError(domain: "Douvo.Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "No audio input available"])
        }

        let t5 = CFAbsoluteTimeGetCurrent()
        if let existingConverter = converter,
           let existingInputFormat = converterInputFormat,
           Self.formatsMatch(existingInputFormat, inputFormat) {
            existingConverter.reset()
        } else {
            guard let newConverter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
                AppLog.error("Audio converter creation failed")
                finishStartFailure(id: captureID, inputNode: nil)
                throw NSError(domain: "Douvo.Audio", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create audio converter"])
            }
            converter = newConverter
            converterInputFormat = inputFormat
        }
        let t6 = CFAbsoluteTimeGetCurrent()
        captureMode = mode
        if mode.usesAndroidOpus {
            if let existingEncoder = opusEncoder {
                existingEncoder.reset()
            } else {
                do {
                    opusEncoder = try OpusPacketEncoder()
                } catch {
                    finishStartFailure(id: captureID, inputNode: nil)
                    throw error
                }
            }
        }
        resetCaptureMetrics()
        pcmAccumulator.reset()
        bageshuoPCMAccumulator.reset()
        opusSampleAccumulator.reset()
        inputConditioner.reset()
        bandAnalyzer.reset()
        debugAudioRecorder = RecentAudioRecorder.start()

        inputNode.installTap(onBus: 0, bufferSize: Self.levelBufferSampleCount, format: inputFormat) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        let t7 = CFAbsoluteTimeGetCurrent()

        engine.prepare()
        let t8 = CFAbsoluteTimeGetCurrent()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            _ = debugAudioRecorder?.finish()
            debugAudioRecorder = nil
            // Discard the engine on start failure so next attempt gets a fresh one.
            discardEngine()
            _ = finishStartFailure(id: captureID, inputNode: nil)
            throw error
        }
        let t9 = CFAbsoluteTimeGetCurrent()
        if finishStartingCapture(id: captureID) {
            AppLog.info("Audio engine started after stop was requested; stopping immediately")
            _ = stopCaptureAfterStartWasCancelled(id: captureID)
            throw CancellationError()
        }
        AppLog.info("Audio engine started")
        AppLog.info("Audio init timing engine=\(Int((t1-t0)*1000))ms inputNode=\(Int((t2-t1)*1000))ms applyDevice=\(Int((t3-t2)*1000))ms queryFormat=\(Int((t4-t3)*1000))ms converter=\(Int((t6-t5)*1000))ms installTap=\(Int((t7-t6)*1000))ms prepare=\(Int((t8-t7)*1000))ms start=\(Int((t9-t8)*1000))ms total=\(Int((t9-t0)*1000))ms")
    }

    func stopCapture(beforeFinalizingRecording: (() -> Void)? = nil) -> URL? {
        guard let captureID = beginStoppingCapture() else { return nil }
        let recordingURL = stopCurrentCapture(
            drainAndFlush: true,
            logSummary: true,
            beforeFinalizingRecording: beforeFinalizingRecording
        )
        finishStoppingCapture(id: captureID)
        return recordingURL
    }

    private func beginStartingCapture(id: UUID) -> Bool {
        withStateLock {
            switch captureState {
            case .idle:
                captureState = .starting(id: id, stopRequested: false)
                return true
            case .starting, .capturing, .stopping:
                return false
            }
        }
    }

    private func finishStartingCapture(id: UUID) -> Bool {
        withStateLock {
            switch captureState {
            case .starting(let currentID, let stopRequested) where currentID == id:
                if stopRequested {
                    captureState = .stopping(id: id)
                    return true
                }
                captureState = .capturing(id: id)
                return false
            case .idle, .starting, .capturing, .stopping:
                return true
            }
        }
    }

    private func discardEngine() {
        withStateLock {
            audioEngine = nil
        }
        appliedInputDeviceID = nil
        appliedDeviceGeneration = 0
        converter = nil
        converterInputFormat = nil
    }

    private static func formatsMatch(_ lhs: AVAudioFormat, _ rhs: AVAudioFormat) -> Bool {
        lhs.sampleRate == rhs.sampleRate
            && lhs.channelCount == rhs.channelCount
            && lhs.commonFormat == rhs.commonFormat
            && lhs.isInterleaved == rhs.isInterleaved
    }

    @discardableResult
    private func finishStartFailure(id: UUID, inputNode: AVAudioInputNode?) -> Bool {
        inputNode?.removeTap(onBus: 0)
        pcmAccumulator.reset()
        bageshuoPCMAccumulator.reset()
        opusSampleAccumulator.reset()
        _ = debugAudioRecorder?.finish()
        debugAudioRecorder = nil
        resetCaptureMetrics()

        return withStateLock {
            switch captureState {
            case .starting(let currentID, let stopRequested) where currentID == id:
                captureState = .idle
                return stopRequested
            case .stopping(let currentID) where currentID == id:
                captureState = .idle
                return true
            case .idle, .starting, .capturing, .stopping:
                return false
            }
        }
    }

    private func beginStoppingCapture() -> UUID? {
        withStateLock {
            switch captureState {
            case .idle:
                return nil
            case .starting(let id, _):
                captureState = .starting(id: id, stopRequested: true)
                return nil
            case .capturing(let id):
                captureState = .stopping(id: id)
                return id
            case .stopping:
                return nil
            }
        }
    }

    private func finishStoppingCapture(id: UUID) {
        withStateLock {
            if case .stopping(let currentID) = captureState, currentID == id {
                captureState = .idle
            }
        }
    }

    private func stopCaptureAfterStartWasCancelled(id: UUID) -> URL? {
        let recordingURL = stopCurrentCapture(drainAndFlush: false, logSummary: false)
        finishStoppingCapture(id: id)
        return recordingURL
    }

    private func stopCurrentCapture(
        drainAndFlush: Bool,
        logSummary: Bool,
        beforeFinalizingRecording: (() -> Void)? = nil
    ) -> URL? {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        // Keep the engine, converter, and Opus encoder alive for reuse across recordings.
        if drainAndFlush {
            drainConverterTail()
            flushTailAudio()
        } else {
            pcmAccumulator.reset()
            bageshuoPCMAccumulator.reset()
            opusSampleAccumulator.reset()
        }
        // Signal ASR clients to finish immediately before writing debug audio to disk.
        beforeFinalizingRecording?()
        let recordingURL = debugAudioRecorder?.finish()
        debugAudioRecorder = nil
        if logSummary {
            logCaptureSummary(recordingURL: recordingURL)
        } else {
            resetCaptureMetrics()
        }
        return drainAndFlush ? recordingURL : nil
    }

    private var isCaptureActive: Bool {
        withStateLock {
            if case .capturing = captureState {
                return true
            }
            return false
        }
    }

    private func withStateLock<T>(_ body: () -> T) -> T {
        stateLock.lock()
        defer { stateLock.unlock() }
        return body()
    }

    private func applySelectedInputDevice(to inputNode: AVAudioInputNode, reusedEngine: Bool) throws {
        guard let audioUnit = inputNode.audioUnit else {
            AppLog.error("Audio input node audioUnit unavailable; cannot set device")
            throw NSError(domain: "Douvo.Audio", code: 5, userInfo: [NSLocalizedDescriptionKey: "Audio input unit is unavailable"])
        }
        let generation = AudioDeviceManager.cacheGeneration
        let desiredDeviceID: AudioDeviceID
        let label: String
        let isSystemDefault: Bool

        if let uid = AudioDeviceStore.selectedUID() {
            if let deviceID = AudioDeviceManager.deviceID(forUID: uid) {
                desiredDeviceID = deviceID
                label = "uid=\(uid)"
                isSystemDefault = false
            } else {
                guard let defaultDevice = AudioDeviceManager.defaultInputDevice() else {
                    AppLog.info("Selected input device not available and no system default found uid=\(uid)")
                    return
                }
                AppLog.info("Selected input device not available; falling back to system default uid=\(uid) device=\(defaultDevice.name)")
                desiredDeviceID = defaultDevice.id
                label = "fallback default"
                isSystemDefault = true
            }
        } else {
            guard let defaultDevice = AudioDeviceManager.defaultInputDevice() else {
                AppLog.info("Audio input using system default device device=unknown")
                return
            }
            AppLog.info("Audio input using system default device device=\(defaultDevice.name)")
            desiredDeviceID = defaultDevice.id
            label = "system default"
            isSystemDefault = true
        }

        if reusedEngine,
           appliedInputDeviceID == desiredDeviceID,
           appliedDeviceGeneration == generation {
            return
        }

        if !reusedEngine && isSystemDefault {
            appliedInputDeviceID = desiredDeviceID
            appliedDeviceGeneration = generation
            return
        }

        try setInputDevice(desiredDeviceID, label: label, audioUnit: audioUnit)
        appliedInputDeviceID = desiredDeviceID
        appliedDeviceGeneration = generation
    }

    private func setInputDevice(_ deviceID: AudioDeviceID, label: String, audioUnit: AudioUnit) throws {
        var device = deviceID
        let status = AudioUnitSetProperty(
            audioUnit,
            kAudioOutputUnitProperty_CurrentDevice,
            kAudioUnitScope_Global,
            0,
            &device,
            UInt32(MemoryLayout<AudioDeviceID>.size)
        )
        if status == noErr {
            AppLog.info("Audio input device set \(label) deviceID=\(deviceID)")
        } else {
            AppLog.error("Audio set input device failed status=\(status) \(label)")
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Could not set audio input device (\(status))"]
            )
        }
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard isCaptureActive, let converter, hasAudioConsumer else { return }

        let ratio = 16_000.0 / converter.inputFormat.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio))
        guard capacity > 0 else { return }

        let output: AVAudioPCMBuffer
        if let existing = conversionOutputBuffer, existing.frameCapacity >= capacity {
            existing.frameLength = 0
            output = existing
        } else {
            guard let allocated = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else {
                return
            }
            conversionOutputBuffer = allocated
            output = allocated
        }

        let inputProvider = conversionInputProvider
        inputProvider.prepare(buffer)
        defer { inputProvider.clear() }
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            inputProvider.nextBuffer(outStatus)
        }

        guard status != .error, error == nil, output.frameLength > 0 else {
            if let error {
                AppLog.error("Audio conversion failed error=\(error.localizedDescription)")
            }
            return
        }

        processConvertedBuffer(output)
    }

    private func drainConverterTail() {
        guard let converter, hasAudioConsumer else { return }

        let drainCapacity = AVAudioFrameCount(Self.packetSampleCount)
        let output: AVAudioPCMBuffer
        if let existing = conversionOutputBuffer, existing.frameCapacity >= drainCapacity {
            output = existing
        } else if let allocated = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: drainCapacity) {
            conversionOutputBuffer = allocated
            output = allocated
        } else {
            return
        }

        var drainedFrames = 0
        for _ in 0..<8 {
            output.frameLength = 0

            var error: NSError?
            let status = converter.convert(to: output, error: &error) { _, outStatus in
                outStatus.pointee = .endOfStream
                return nil
            }

            if let error {
                AppLog.error("Audio converter drain failed error=\(error.localizedDescription)")
                return
            }
            guard status != .error else { return }

            if output.frameLength > 0 {
                drainedFrames += Int(output.frameLength)
                processConvertedBuffer(output)
            }

            if status == .endOfStream || output.frameLength == 0 {
                break
            }
        }

        if drainedFrames > 0 {
            AppLog.info("Audio converter drained frames=\(drainedFrames)")
        }
    }

    private func processConvertedBuffer(_ output: AVAudioPCMBuffer) {
        let floats = output.floatChannelData![0]
        let count = Int(output.frameLength)
        let mutableSamples = UnsafeMutableBufferPointer(start: floats, count: count)
        inputConditioner.processInPlace(mutableSamples)
        let samples = UnsafeBufferPointer(mutableSamples)

        if (onLevel != nil || onAudioMeter != nil), count > 0 {
            let rms: Float
            let bands: AudioBandLevels
            if onAudioMeter != nil {
                let analysis = bandAnalyzer.analyzeWithRMS(samples)
                rms = analysis.rms
                bands = analysis.bands
            } else {
                var sumSquares: Float = 0
                for sample in samples {
                    sumSquares += sample * sample
                }
                rms = sqrtf(sumSquares / Float(count))
                bands = .zero
            }
            let decibels = AudioLevelVisualizer.decibels(fromRMS: rms)
            let level = AudioLevelVisualizer.level(fromRMS: rms)
            levelSampleCount += 1
            levelMin = min(levelMin, level)
            levelMax = max(levelMax, level)
            levelLast = level
            if Self.shouldSampleProgress(levelSampleCount) {
                Self.appendSummarySample("\(levelSampleCount):\(Self.format(level))", to: &levelSummarySamples)
            }
            onLevel?(level)
            onAudioMeter?(level, bands, decibels)
        }

        if captureMode.usesLocalFloat, count > 0 {
            onLocalFloatSamples?(Array(samples))
        }

        let needsPCM16 = captureMode.usesWebPCM || captureMode.usesBageshuoPCM || debugAudioRecorder != nil
        if needsPCM16 {
            let pcm = pcm16Data(from: samples)
            debugAudioRecorder?.append(pcm)

            if captureMode.usesWebPCM {
                pcmAccumulator.append(pcm)
                while let packet = pcmAccumulator.popPacket(byteCount: Self.packetByteCount) {
                    chunkCount += 1
                    recordWebPCMPacket(bytes: packet.count)
                    emitWebPCMPacket(packet)
                }
            }
            if captureMode.usesBageshuoPCM {
                bageshuoPCMAccumulator.append(pcm)
                while let packet = bageshuoPCMAccumulator.popPacket(byteCount: Self.bageshuoPacketByteCount) {
                    chunkCount += 1
                    recordBageshuoPCMPacket(bytes: packet.count)
                    emitBageshuoPCMPacket(packet)
                }
            }
        }

        if captureMode.usesAndroidOpus {
            opusSampleAccumulator.append(samples)
            emitAvailableOpusPackets()
        }
    }

    private func pcm16Data(from samples: UnsafeBufferPointer<Float>) -> Data {
        var pcm = Data(count: samples.count * 2)
        pcm.withUnsafeMutableBytes { raw in
            let int16 = raw.bindMemory(to: Int16.self)
            for index in samples.indices {
                let sample = samples[index]
                let scaled = sample < 0 ? sample * 32768.0 : sample * 32767.0
                int16[index] = Int16(max(-32768, min(32767, scaled)))
            }
        }
        return pcm
    }

    private func flushTailAudio() {
        guard hasAudioConsumer else {
            pcmAccumulator.reset()
            bageshuoPCMAccumulator.reset()
            opusSampleAccumulator.reset()
            return
        }

        if captureMode.usesWebPCM {
            flushWebTailAudio()
        }
        if captureMode.usesBageshuoPCM {
            flushBageshuoTailAudio()
        }
        if captureMode.usesAndroidOpus {
            flushAndroidOpusTailAudio()
        }
    }

    private func flushWebTailAudio() {
        let flushedRemainderBytes = pcmAccumulator.count
        while let packet = pcmAccumulator.popRemainder(paddedTo: Self.packetByteCount) {
            emitWebPCMPacket(packet)
        }

        let silencePacket = Data(count: Self.packetByteCount)
        for _ in 0..<Self.tailSilencePacketCount {
            emitWebPCMPacket(silencePacket)
        }
        AppLog.info("Audio tail flushed remainderBytes=\(flushedRemainderBytes) silencePackets=\(Self.tailSilencePacketCount)")
    }

    private func flushBageshuoTailAudio() {
        let flushedRemainderBytes = bageshuoPCMAccumulator.count
        while let packet = bageshuoPCMAccumulator.popRemainder(paddedTo: Self.bageshuoPacketByteCount) {
            recordBageshuoPCMPacket(bytes: packet.count)
            emitBageshuoPCMPacket(packet)
        }

        let silencePacket = Data(count: Self.bageshuoPacketByteCount)
        for _ in 0..<Self.tailSilencePacketCount {
            recordBageshuoPCMPacket(bytes: silencePacket.count)
            emitBageshuoPCMPacket(silencePacket)
        }
        AppLog.info("Bage Shuo audio tail flushed remainderBytes=\(flushedRemainderBytes) silencePackets=\(Self.tailSilencePacketCount)")
    }

    private func flushAndroidOpusTailAudio() {
        let remainderSampleCount = opusSampleAccumulator.count
        if remainderSampleCount > 0 {
            let mod = remainderSampleCount % Self.opusFrameSampleCount
            if mod != 0 {
                opusSampleAccumulator.append(repeating: 0, count: Self.opusFrameSampleCount - mod)
            }
        } else {
            opusSampleAccumulator.append(repeating: 0, count: Self.opusFrameSampleCount)
        }
        opusSampleAccumulator.append(
            repeating: 0,
            count: Self.opusFrameSampleCount * Self.androidOpusTailSilenceFrameCount
        )
        emitAvailableOpusPackets()
        AppLog.info("Android Opus tail flushed remainderSamples=\(remainderSampleCount) silenceFrames=\(Self.androidOpusTailSilenceFrameCount)")
    }

    private func emitAvailableOpusPackets() {
        guard let opusEncoder else { return }
        opusSampleAccumulator.consumeFrames(ofSize: Self.opusFrameSampleCount) { frame in
            do {
                let packet = try opusEncoder.encode(frame)
                chunkCount += 1
                recordAndroidOpusPacket(bytes: packet.count)
                emitAndroidOpusPacket(packet)
            } catch {
                AppLog.error("Android Opus encode failed error=\(error.localizedDescription)")
            }
        }
    }

    private func recordWebPCMPacket(bytes: Int) {
        webPCMChunkCount += 1
        webPCMByteCount += bytes
        if Self.shouldSampleProgress(webPCMChunkCount) {
            Self.appendSummarySample("\(webPCMChunkCount):\(bytes)", to: &webPCMSummarySamples)
        }
    }

    private func recordAndroidOpusPacket(bytes: Int) {
        androidOpusPacketCount += 1
        androidOpusByteCount += bytes
        if Self.shouldSampleProgress(androidOpusPacketCount) {
            Self.appendSummarySample("\(androidOpusPacketCount):\(bytes)", to: &androidOpusSummarySamples)
        }
    }

    private func recordBageshuoPCMPacket(bytes: Int) {
        bageshuoPCMChunkCount += 1
        bageshuoPCMByteCount += bytes
        if Self.shouldSampleProgress(bageshuoPCMChunkCount) {
            Self.appendSummarySample("\(bageshuoPCMChunkCount):\(bytes)", to: &bageshuoPCMSummarySamples)
        }
    }

    private func logCaptureSummary(recordingURL: URL?) {
        let levelRange = levelSampleCount > 0
            ? "\(Self.format(levelMin))...\(Self.format(levelMax)) last=\(Self.format(levelLast))"
            : "none"
        AppLog.info(
            "Audio capture summary mode=\(captureMode.logName) totalPackets=\(chunkCount) levelSamples=\(levelSampleCount) levelRange=\(levelRange) levelSamplesPreview=\(Self.formatSamples(levelSummarySamples)) webPackets=\(webPCMChunkCount) webBytes=\(webPCMByteCount) webPacketSamples=\(Self.formatSamples(webPCMSummarySamples)) bageshuoPackets=\(bageshuoPCMChunkCount) bageshuoBytes=\(bageshuoPCMByteCount) bageshuoPacketSamples=\(Self.formatSamples(bageshuoPCMSummarySamples)) androidPackets=\(androidOpusPacketCount) androidBytes=\(androidOpusByteCount) androidPacketSamples=\(Self.formatSamples(androidOpusSummarySamples)) recordingSaved=\(recordingURL != nil)"
        )
    }

    private func resetCaptureMetrics() {
        chunkCount = 0
        levelSampleCount = 0
        levelMin = .greatestFiniteMagnitude
        levelMax = 0
        levelLast = 0
        levelSummarySamples.removeAll(keepingCapacity: true)
        webPCMChunkCount = 0
        webPCMByteCount = 0
        webPCMSummarySamples.removeAll(keepingCapacity: true)
        androidOpusPacketCount = 0
        androidOpusByteCount = 0
        androidOpusSummarySamples.removeAll(keepingCapacity: true)
        bageshuoPCMChunkCount = 0
        bageshuoPCMByteCount = 0
        bageshuoPCMSummarySamples.removeAll(keepingCapacity: true)
    }

    private static func shouldSampleProgress(_ count: Int) -> Bool {
        count == 1 || count % 50 == 0
    }

    private static func appendSummarySample(_ sample: String, to samples: inout [String]) {
        if samples.count < Self.maxSummarySamples {
            samples.append(sample)
        } else {
            samples[Self.maxSummarySamples - 1] = "...\(sample)"
        }
    }

    private static func formatSamples(_ samples: [String]) -> String {
        "[\(samples.joined(separator: ","))]"
    }

    private static func format(_ value: Float) -> String {
        String(format: "%.3f", Double(value))
    }

    private func emitWebPCMPacket(_ data: Data) {
        onWebPCMData?(data)
        onAudioData?(data)
    }

    private func emitBageshuoPCMPacket(_ data: Data) {
        onBageshuoPCMData?(data)
    }

    private func emitAndroidOpusPacket(_ data: Data) {
        onAndroidOpusData?(data)
        onAudioData?(data)
    }

    private var hasAudioConsumer: Bool {
        onAudioData != nil || onWebPCMData != nil || onBageshuoPCMData != nil || onAndroidOpusData != nil || onLocalFloatSamples != nil
    }
}

struct DemoASRAudioPackets: Sendable {
    let webPCM: [Data]
    let bageshuoPCM: [Data]
    let androidOpus: [Data]
    let localFloatSamples: [Float]
    let sampleCount: Int
}

enum DemoASRAudioPipeline {
    private static let webPacketSampleCount = 2048
    private static let bageshuoPacketSampleCount = 3200
    private static let androidOpusFrameSampleCount = 320
    private static let webTailSilencePacketCount = 1
    private static let androidOpusTailSilenceFrameCount = AudioCaptureManager.androidOpusTailSilenceFrameCount

    static func packets(from fileURL: URL, selection: ASRProviderSelection) throws -> DemoASRAudioPackets {
        let samples = try samples16kMonoFloat(from: fileURL)
        var webPackets: [Data] = []
        var bageshuoPackets: [Data] = []
        var androidPackets: [Data] = []

        if selection.usesWebASR {
            webPackets = webPCMPackets(from: samples)
        }
        if selection.usesBageshuoASR {
            bageshuoPackets = bageshuoPCMPackets(from: samples)
        }
        if selection.usesAndroidASR || selection.usesChatterflyASR {
            androidPackets = try androidOpusPackets(from: samples)
        }

        return DemoASRAudioPackets(
            webPCM: webPackets,
            bageshuoPCM: bageshuoPackets,
            androidOpus: androidPackets,
            localFloatSamples: selection.usesLocalASR ? samples : [],
            sampleCount: samples.count
        )
    }

    private static func samples16kMonoFloat(from fileURL: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: fileURL)
        let inputFormat = file.processingFormat
        guard let inputBuffer = AVAudioPCMBuffer(
            pcmFormat: inputFormat,
            frameCapacity: AVAudioFrameCount(file.length)
        ) else {
            throw NSError(domain: "Douvo.AudioDemo", code: 1, userInfo: [NSLocalizedDescriptionKey: "Could not allocate demo audio input buffer"])
        }
        try file.read(into: inputBuffer)

        let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            throw NSError(domain: "Douvo.AudioDemo", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create demo audio converter"])
        }

        let ratio = targetFormat.sampleRate / inputFormat.sampleRate
        let outputCapacity = AVAudioFrameCount(max(1, ceil(Double(inputBuffer.frameLength) * ratio) + 256))
        guard let outputBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outputCapacity) else {
            throw NSError(domain: "Douvo.AudioDemo", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not allocate demo audio output buffer"])
        }

        let provider = ReusableAudioInputProvider()
        provider.prepare(inputBuffer)
        defer { provider.clear() }
        var error: NSError?
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            provider.nextBuffer(outStatus)
        }

        if let error {
            throw error
        }
        guard status != .error, outputBuffer.frameLength > 0 else {
            throw NSError(domain: "Douvo.AudioDemo", code: 4, userInfo: [NSLocalizedDescriptionKey: "Demo audio conversion produced no samples"])
        }

        let floats = outputBuffer.floatChannelData![0]
        let count = Int(outputBuffer.frameLength)
        var conditioner = AudioInputConditioner()
        return conditioner.process(UnsafeBufferPointer(start: floats, count: count))
    }

    private static func webPCMPackets(from samples: [Float]) -> [Data] {
        var pcm = pcm16Data(from: samples)
        let packetByteCount = webPacketSampleCount * 2
        var packets: [Data] = []

        if !pcm.isEmpty, pcm.count % packetByteCount != 0 {
            pcm.append(Data(count: packetByteCount - (pcm.count % packetByteCount)))
        }

        var index = 0
        while index < pcm.count {
            let end = min(index + packetByteCount, pcm.count)
            packets.append(pcm.subdata(in: index..<end))
            index = end
        }

        let silence = Data(count: packetByteCount)
        for _ in 0..<webTailSilencePacketCount {
            packets.append(silence)
        }
        return packets
    }

    private static func bageshuoPCMPackets(from samples: [Float]) -> [Data] {
        var pcm = pcm16Data(from: samples)
        let packetByteCount = bageshuoPacketSampleCount * 2
        var packets: [Data] = []

        if !pcm.isEmpty, pcm.count % packetByteCount != 0 {
            pcm.append(Data(count: packetByteCount - (pcm.count % packetByteCount)))
        }

        var index = 0
        while index < pcm.count {
            let end = min(index + packetByteCount, pcm.count)
            packets.append(pcm.subdata(in: index..<end))
            index = end
        }

        let silence = Data(count: packetByteCount)
        for _ in 0..<webTailSilencePacketCount {
            packets.append(silence)
        }
        return packets
    }

    private static func androidOpusPackets(from samples: [Float]) throws -> [Data] {
        var input = samples
        if input.count % androidOpusFrameSampleCount != 0 {
            input.append(contentsOf: repeatElement(0, count: androidOpusFrameSampleCount - (input.count % androidOpusFrameSampleCount)))
        }
        input.append(
            contentsOf: repeatElement(0, count: androidOpusFrameSampleCount * androidOpusTailSilenceFrameCount)
        )

        let encoder = try OpusPacketEncoder()
        var packets: [Data] = []
        packets.reserveCapacity(input.count / androidOpusFrameSampleCount)
        try input.withUnsafeBufferPointer { buffer in
            var index = 0
            while index < buffer.count {
                let end = min(index + androidOpusFrameSampleCount, buffer.count)
                packets.append(try encoder.encode(UnsafeBufferPointer(rebasing: buffer[index..<end])))
                index = end
            }
        }
        return packets
    }

    private static func pcm16Data(from samples: [Float]) -> Data {
        var pcm = Data(count: samples.count * 2)
        pcm.withUnsafeMutableBytes { raw in
            let int16 = raw.bindMemory(to: Int16.self)
            for (index, sample) in samples.enumerated() {
                let scaled = sample < 0 ? sample * 32768.0 : sample * 32767.0
                int16[index] = Int16(max(-32768, min(32767, scaled)))
            }
        }
        return pcm
    }
}

private extension AudioCaptureManager.CaptureMode {
    var logName: String {
        var routes: [String] = []
        if usesWebPCM { routes.append("web_pcm") }
        if usesBageshuoPCM { routes.append("bageshuo_pcm") }
        if usesAndroidOpus { routes.append("android_opus") }
        return routes.joined(separator: "+")
    }
}

final class OpusPacketEncoder {
    static let frameSampleCount = 320

    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter
    private let inputBuffer: AVAudioPCMBuffer
    private let outputBuffer: AVAudioCompressedBuffer
    private let inputProvider = ReusableAudioInputProvider()

    init() throws {
        inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        var outputDescription = AudioStreamBasicDescription(
            mSampleRate: 16_000,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: UInt32(Self.frameSampleCount),
            mBytesPerFrame: 0,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        guard let outputFormat = AVAudioFormat(streamDescription: &outputDescription),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat),
              let inputBuffer = AVAudioPCMBuffer(
                  pcmFormat: inputFormat,
                  frameCapacity: AVAudioFrameCount(Self.frameSampleCount)
              ) else {
            throw NSError(domain: "Douvo.Audio", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not create Opus encoder"])
        }
        self.outputFormat = outputFormat
        self.converter = converter
        self.inputBuffer = inputBuffer
        self.outputBuffer = AVAudioCompressedBuffer(
            format: outputFormat,
            packetCapacity: 1,
            maximumPacketSize: max(1, converter.maximumOutputPacketSize)
        )
    }

    func reset() {
        converter.reset()
    }

    func encode(_ samples: [Float]) throws -> Data {
        try samples.withUnsafeBufferPointer { buffer in
            try encode(buffer)
        }
    }

    func encode(_ samples: UnsafeBufferPointer<Float>) throws -> Data {
        let count = samples.count
        let input: AVAudioPCMBuffer
        if count <= Int(inputBuffer.frameCapacity) {
            input = inputBuffer
        } else {
            guard let fallback = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(count)) else {
                throw NSError(domain: "Douvo.Audio", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not create Opus input buffer"])
            }
            input = fallback
        }

        input.frameLength = AVAudioFrameCount(count)
        if count > 0, let destination = input.floatChannelData?[0], let source = samples.baseAddress {
            destination.update(from: source, count: count)
        }

        outputBuffer.byteLength = 0
        outputBuffer.packetCount = 0
        let provider = inputProvider
        provider.prepare(input)
        defer { provider.clear() }
        var error: NSError?
        let status = converter.convert(to: outputBuffer, error: &error) { _, outStatus in
            provider.nextBuffer(outStatus)
        }

        if let error {
            throw error
        }
        guard status != .error, outputBuffer.byteLength > 0 else {
            throw NSError(domain: "Douvo.Audio", code: 5, userInfo: [NSLocalizedDescriptionKey: "Opus encoder produced no packet"])
        }
        return Data(bytes: outputBuffer.data, count: Int(outputBuffer.byteLength))
    }
}
