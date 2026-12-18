@preconcurrency import AVFoundation
import AudioToolbox
import Foundation

private final class SingleBufferAudioInputProvider: @unchecked Sendable {
    private let lock = NSLock()
    private let buffer: AVAudioPCMBuffer
    private var didProvideInput = false

    init(buffer: AVAudioPCMBuffer) {
        self.buffer = buffer
    }

    func nextBuffer(_ outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
        lock.lock()
        defer { lock.unlock() }

        guard !didProvideInput else {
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

    mutating func process(_ samples: [Float]) -> [Float] {
        samples.withUnsafeBufferPointer { buffer in
            process(buffer)
        }
    }

    mutating func process(_ samples: UnsafeBufferPointer<Float>) -> [Float] {
        var output: [Float] = []
        output.reserveCapacity(samples.count)

        for rawSample in samples {
            let sample = rawSample.isFinite ? rawSample : 0
            let filtered = sample - previousInput + Self.highPassCoefficient * previousOutput
            previousInput = sample
            previousOutput = filtered
            output.append(max(-1, min(1, filtered)))
        }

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
        guard !samples.isEmpty else { return .zero }

        var lowSumSq: Float = 0
        var midSumSq: Float = 0
        var highSumSq: Float = 0

        for sample in samples {
            let x = sample.isFinite ? sample : 0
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
        let lowRMS = sqrtf(lowSumSq * invCount)
        let midRMS = sqrtf(midSumSq * invCount) * 1.25
        let highRMS = sqrtf(highSumSq * invCount) * 1.85

        return AudioBandLevels(
            low: AudioLevelVisualizer.level(fromRMS: lowRMS),
            mid: AudioLevelVisualizer.level(fromRMS: midRMS),
            high: AudioLevelVisualizer.level(fromRMS: highRMS)
        )
    }
}

final class AudioCaptureManager: @unchecked Sendable {
    struct CaptureMode: OptionSet, Sendable {
        let rawValue: Int

        static let webPCM = CaptureMode(rawValue: 1 << 0)
        static let bageshuoPCM = CaptureMode(rawValue: 1 << 1)
        static let androidOpus = CaptureMode(rawValue: 1 << 2)

        var usesWebPCM: Bool { contains(.webPCM) }
        var usesBageshuoPCM: Bool { contains(.bageshuoPCM) }
        var usesAndroidOpus: Bool { contains(.androidOpus) }
    }

    private enum CaptureState {
        case idle
        case starting(id: UUID, stopRequested: Bool)
        case capturing(id: UUID)
        case stopping(id: UUID)
    }

    private var audioEngine: AVAudioEngine?
    private var converter: AVAudioConverter?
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
    private static let tailSilencePacketCount = 2
    private static let opusFrameSampleCount = 320
    static let androidOpusTailSilenceFrameCount = 10
    private static let maxSummarySamples = 12
    private var pcmAccumulator = Data()
    private var bageshuoPCMAccumulator = Data()
    private var opusSampleAccumulator: [Float] = []
    private var debugAudioRecorder: RecentAudioRecorder?
    private var inputConditioner = AudioInputConditioner()
    private var bandAnalyzer = AudioBandAnalyzer()

    var onAudioData: ((Data) -> Void)?
    var onWebPCMData: ((Data) -> Void)?
    var onBageshuoPCMData: ((Data) -> Void)?
    var onAndroidOpusData: ((Data) -> Void)?
    var onLevel: ((Float) -> Void)?
    var onAudioMeter: ((Float, AudioBandLevels, Float) -> Void)?

    func startCapture(mode: CaptureMode = .webPCM) throws {
        let captureID = UUID()
        guard beginStartingCapture(id: captureID) else { return }

        let t0 = CFAbsoluteTimeGetCurrent()
        // Reuse the engine across recordings to avoid repeated hardware initialization.
        // Virtual audio devices (Feishu, Zoom) can take 3+ seconds on each new AVAudioEngine().
        var engine: AVAudioEngine
        var reusedEngine = false
        if let existing = audioEngine {
            engine = existing
            reusedEngine = true
            AppLog.info("Audio reusing existing engine")
        } else {
            engine = AVAudioEngine()
            audioEngine = engine
            AppLog.info("Audio created new engine")
        }
        let t1 = CFAbsoluteTimeGetCurrent()
        var inputNode = engine.inputNode
        let t2 = CFAbsoluteTimeGetCurrent()
        do {
            try applySelectedInputDevice(to: inputNode, resetDefaultDevice: reusedEngine)
        } catch where reusedEngine {
            AppLog.info("Audio discarding reused engine after input device apply failed error=\(error.localizedDescription)")
            audioEngine = nil
            engine = AVAudioEngine()
            audioEngine = engine
            inputNode = engine.inputNode
            do {
                try applySelectedInputDevice(to: inputNode, resetDefaultDevice: false)
            } catch {
                finishStartFailure(id: captureID, inputNode: nil)
                throw error
            }
        } catch {
            finishStartFailure(id: captureID, inputNode: nil)
            throw error
        }
        let t3 = CFAbsoluteTimeGetCurrent()
        let inputFormat = inputNode.inputFormat(forBus: 0)
        let t4 = CFAbsoluteTimeGetCurrent()
        AppLog.info("Audio input format sampleRate=\(inputFormat.sampleRate) channels=\(inputFormat.channelCount)")
        AppLog.info("Audio init timing engine=\(Int((t1-t0)*1000))ms inputNode=\(Int((t2-t1)*1000))ms applyDevice=\(Int((t3-t2)*1000))ms queryFormat=\(Int((t4-t3)*1000))ms")

        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            AppLog.error("Audio input unavailable sampleRate=\(inputFormat.sampleRate) channels=\(inputFormat.channelCount)")
            finishStartFailure(id: captureID, inputNode: nil)
            throw NSError(domain: "Douvo.Audio", code: 1, userInfo: [NSLocalizedDescriptionKey: "No audio input available"])
        }

        let t5 = CFAbsoluteTimeGetCurrent()
        let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        guard let converter = AVAudioConverter(from: inputFormat, to: targetFormat) else {
            AppLog.error("Audio converter creation failed")
            finishStartFailure(id: captureID, inputNode: nil)
            throw NSError(domain: "Douvo.Audio", code: 2, userInfo: [NSLocalizedDescriptionKey: "Could not create audio converter"])
        }
        let t6 = CFAbsoluteTimeGetCurrent()
        self.converter = converter
        captureMode = mode
        do {
            opusEncoder = mode.usesAndroidOpus ? try OpusPacketEncoder() : nil
        } catch {
            finishStartFailure(id: captureID, inputNode: nil)
            throw error
        }
        resetCaptureMetrics()
        pcmAccumulator.removeAll(keepingCapacity: true)
        bageshuoPCMAccumulator.removeAll(keepingCapacity: true)
        opusSampleAccumulator.removeAll(keepingCapacity: true)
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
            opusEncoder = nil
            _ = debugAudioRecorder?.finish()
            debugAudioRecorder = nil
            // Discard the engine on start failure so next attempt gets a fresh one.
            audioEngine = nil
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

    @discardableResult
    private func finishStartFailure(id: UUID, inputNode: AVAudioInputNode?) -> Bool {
        inputNode?.removeTap(onBus: 0)
        converter = nil
        opusEncoder = nil
        pcmAccumulator.removeAll(keepingCapacity: true)
        bageshuoPCMAccumulator.removeAll(keepingCapacity: true)
        opusSampleAccumulator.removeAll(keepingCapacity: true)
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
        // Keep the engine alive for reuse; only discard on start failure.
        if drainAndFlush {
            drainConverterTail()
        }
        converter = nil

        if drainAndFlush {
            flushTailAudio()
        } else {
            pcmAccumulator.removeAll(keepingCapacity: true)
            bageshuoPCMAccumulator.removeAll(keepingCapacity: true)
            opusSampleAccumulator.removeAll(keepingCapacity: true)
        }
        opusEncoder = nil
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

    private func applySelectedInputDevice(to inputNode: AVAudioInputNode, resetDefaultDevice: Bool) throws {
        guard let audioUnit = inputNode.audioUnit else {
            AppLog.error("Audio input node audioUnit unavailable; cannot set device")
            throw NSError(domain: "Douvo.Audio", code: 5, userInfo: [NSLocalizedDescriptionKey: "Audio input unit is unavailable"])
        }
        guard let uid = AudioDeviceStore.selectedUID() else {
            guard let defaultDevice = Self.currentDefaultInputDevice() else {
                AppLog.info("Audio input using system default device device=unknown")
                return
            }
            AppLog.info("Audio input using system default device device=\(defaultDevice.name)")
            guard resetDefaultDevice else { return }
            try setInputDevice(defaultDevice.id, label: "system default", audioUnit: audioUnit)
            return
        }
        guard let deviceID = AudioDeviceManager.deviceID(forUID: uid) else {
            guard let defaultDevice = Self.currentDefaultInputDevice() else {
                AppLog.info("Selected input device not available and no system default found uid=\(uid)")
                return
            }
            AppLog.info("Selected input device not available; falling back to system default uid=\(uid) device=\(defaultDevice.name)")
            if resetDefaultDevice {
                try setInputDevice(defaultDevice.id, label: "fallback default", audioUnit: audioUnit)
            }
            return
        }
        try setInputDevice(deviceID, label: "uid=\(uid)", audioUnit: audioUnit)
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
        guard capacity > 0,
              let output = AVAudioPCMBuffer(pcmFormat: converter.outputFormat, frameCapacity: capacity) else { return }

        let inputProvider = SingleBufferAudioInputProvider(buffer: buffer)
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

        var drainedFrames = 0
        for _ in 0..<8 {
            guard let output = AVAudioPCMBuffer(
                pcmFormat: converter.outputFormat,
                frameCapacity: AVAudioFrameCount(Self.packetSampleCount)
            ) else {
                return
            }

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
        let conditionedSamples = inputConditioner.process(UnsafeBufferPointer(start: floats, count: count))
        let pcm = pcm16Data(from: conditionedSamples)

        if (onLevel != nil || onAudioMeter != nil), count > 0 {
            var sumSquares: Float = 0
            for sample in conditionedSamples {
                sumSquares += sample * sample
            }
            let rms = sqrtf(sumSquares / Float(count))
            let decibels = AudioLevelVisualizer.decibels(fromRMS: rms)
            let level = AudioLevelVisualizer.level(fromRMS: rms)
            let bands = bandAnalyzer.analyze(conditionedSamples)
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

        debugAudioRecorder?.append(pcm)

        if captureMode.usesWebPCM {
            pcmAccumulator.append(pcm)
            while pcmAccumulator.count >= Self.packetByteCount {
                let packet = pcmAccumulator.prefix(Self.packetByteCount)
                pcmAccumulator.removeFirst(Self.packetByteCount)
                chunkCount += 1
                recordWebPCMPacket(bytes: packet.count)
                emitWebPCMPacket(Data(packet))
            }
        }
        if captureMode.usesBageshuoPCM {
            bageshuoPCMAccumulator.append(pcm)
            while bageshuoPCMAccumulator.count >= Self.bageshuoPacketByteCount {
                let packet = bageshuoPCMAccumulator.prefix(Self.bageshuoPacketByteCount)
                bageshuoPCMAccumulator.removeFirst(Self.bageshuoPacketByteCount)
                chunkCount += 1
                recordBageshuoPCMPacket(bytes: packet.count)
                emitBageshuoPCMPacket(Data(packet))
            }
        }
        if captureMode.usesAndroidOpus {
            opusSampleAccumulator.append(contentsOf: conditionedSamples)
            emitAvailableOpusPackets()
        }
    }

    private func pcm16Data(from samples: [Float]) -> Data {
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

    private func flushTailAudio() {
        guard hasAudioConsumer else {
            pcmAccumulator.removeAll(keepingCapacity: true)
            bageshuoPCMAccumulator.removeAll(keepingCapacity: true)
            opusSampleAccumulator.removeAll(keepingCapacity: true)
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
        var flushedRemainderBytes = 0
        if !pcmAccumulator.isEmpty {
            flushedRemainderBytes = pcmAccumulator.count
            if pcmAccumulator.count < Self.packetByteCount {
                pcmAccumulator.append(Data(count: Self.packetByteCount - pcmAccumulator.count))
            }
            while !pcmAccumulator.isEmpty {
                let packet = pcmAccumulator.prefix(Self.packetByteCount)
                pcmAccumulator.removeFirst(min(Self.packetByteCount, pcmAccumulator.count))
                emitWebPCMPacket(Data(packet))
            }
        }

        let silencePacket = Data(count: Self.packetByteCount)
        for _ in 0..<Self.tailSilencePacketCount {
            emitWebPCMPacket(silencePacket)
        }
        AppLog.info("Audio tail flushed remainderBytes=\(flushedRemainderBytes) silencePackets=\(Self.tailSilencePacketCount)")
    }

    private func flushBageshuoTailAudio() {
        var flushedRemainderBytes = 0
        if !bageshuoPCMAccumulator.isEmpty {
            flushedRemainderBytes = bageshuoPCMAccumulator.count
            if bageshuoPCMAccumulator.count < Self.bageshuoPacketByteCount {
                bageshuoPCMAccumulator.append(
                    Data(count: Self.bageshuoPacketByteCount - bageshuoPCMAccumulator.count)
                )
            }
            while !bageshuoPCMAccumulator.isEmpty {
                let packet = bageshuoPCMAccumulator.prefix(Self.bageshuoPacketByteCount)
                bageshuoPCMAccumulator.removeFirst(min(Self.bageshuoPacketByteCount, bageshuoPCMAccumulator.count))
                recordBageshuoPCMPacket(bytes: packet.count)
                emitBageshuoPCMPacket(Data(packet))
            }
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
        if opusSampleAccumulator.count < Self.opusFrameSampleCount {
            opusSampleAccumulator.append(contentsOf: repeatElement(0, count: Self.opusFrameSampleCount - opusSampleAccumulator.count))
        }
        opusSampleAccumulator.append(
            contentsOf: repeatElement(0, count: Self.opusFrameSampleCount * Self.androidOpusTailSilenceFrameCount)
        )
        emitAvailableOpusPackets()
        AppLog.info("Android Opus tail flushed remainderSamples=\(remainderSampleCount) silenceFrames=\(Self.androidOpusTailSilenceFrameCount)")
    }

    private func emitAvailableOpusPackets() {
        guard let opusEncoder else { return }
        while opusSampleAccumulator.count >= Self.opusFrameSampleCount {
            let samples = Array(opusSampleAccumulator.prefix(Self.opusFrameSampleCount))
            opusSampleAccumulator.removeFirst(Self.opusFrameSampleCount)
            do {
                let packet = try opusEncoder.encode(samples)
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
        onAudioData != nil || onWebPCMData != nil || onBageshuoPCMData != nil || onAndroidOpusData != nil
    }

    private static func currentDefaultInputDevice() -> (id: AudioDeviceID, name: String)? {
        var deviceID: AudioDeviceID = 0
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultInputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != 0 else {
            return nil
        }
        var name: CFString?
        var nameSize = UInt32(MemoryLayout<CFString?>.size)
        var nameAddress = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyDeviceNameCFString,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = withUnsafeMutablePointer(to: &name) { pointer -> OSStatus in
            AudioObjectGetPropertyData(deviceID, &nameAddress, 0, nil, &nameSize, pointer)
        }
        guard status == noErr, let name else {
            return (deviceID, "device_\(deviceID)")
        }
        return (deviceID, name as String)
    }
}

struct DemoASRAudioPackets: Sendable {
    let webPCM: [Data]
    let bageshuoPCM: [Data]
    let androidOpus: [Data]
    let sampleCount: Int
}

enum DemoASRAudioPipeline {
    private static let webPacketSampleCount = 2048
    private static let bageshuoPacketSampleCount = 3200
    private static let androidOpusFrameSampleCount = 320
    private static let webTailSilencePacketCount = 2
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

        let provider = SingleBufferAudioInputProvider(buffer: inputBuffer)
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
        var index = 0
        while index < input.count {
            let end = min(index + androidOpusFrameSampleCount, input.count)
            packets.append(try encoder.encode(Array(input[index..<end])))
            index = end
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

private final class OpusPacketEncoder {
    private final class SingleBufferInputProvider: @unchecked Sendable {
        private let buffer: AVAudioPCMBuffer
        private var didProvideInput = false

        init(buffer: AVAudioPCMBuffer) {
            self.buffer = buffer
        }

        func nextBuffer(_ outStatus: UnsafeMutablePointer<AVAudioConverterInputStatus>) -> AVAudioBuffer? {
            guard !didProvideInput else {
                outStatus.pointee = .noDataNow
                return nil
            }
            didProvideInput = true
            outStatus.pointee = .haveData
            return buffer
        }
    }

    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter

    init() throws {
        inputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        var outputDescription = AudioStreamBasicDescription(
            mSampleRate: 16_000,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            mFramesPerPacket: 320,
            mBytesPerFrame: 0,
            mChannelsPerFrame: 1,
            mBitsPerChannel: 0,
            mReserved: 0
        )
        guard let outputFormat = AVAudioFormat(streamDescription: &outputDescription),
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw NSError(domain: "Douvo.Audio", code: 3, userInfo: [NSLocalizedDescriptionKey: "Could not create Opus encoder"])
        }
        self.outputFormat = outputFormat
        self.converter = converter
    }

    func encode(_ samples: [Float]) throws -> Data {
        guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw NSError(domain: "Douvo.Audio", code: 4, userInfo: [NSLocalizedDescriptionKey: "Could not create Opus input buffer"])
        }
        input.frameLength = AVAudioFrameCount(samples.count)
        for index in samples.indices {
            input.floatChannelData![0][index] = samples[index]
        }

        let output = AVAudioCompressedBuffer(
            format: outputFormat,
            packetCapacity: 1,
            maximumPacketSize: max(1, converter.maximumOutputPacketSize)
        )
        let provider = SingleBufferInputProvider(buffer: input)
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            provider.nextBuffer(outStatus)
        }

        if let error {
            throw error
        }
        guard status != .error, output.byteLength > 0 else {
            throw NSError(domain: "Douvo.Audio", code: 5, userInfo: [NSLocalizedDescriptionKey: "Opus encoder produced no packet"])
        }
        return Data(bytes: output.data, count: Int(output.byteLength))
    }
}
