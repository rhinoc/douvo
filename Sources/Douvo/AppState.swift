import Foundation

enum LoginStatus: Equatable {
    case checking
    case loggedIn
    case notLoggedIn
}

enum RecordingState {
    case idle
    case starting
    case recording
    case stopping
}

enum OverlayMode: Equatable {
    case dictation
    case selectionEditing
    case translation
}

struct AudioMeterLevelsBuffer: Equatable, Sendable {
    static let inlineCapacity = 32

    private var lane0: SIMD8<Float> = .zero
    private var lane1: SIMD8<Float> = .zero
    private var lane2: SIMD8<Float> = .zero
    private var lane3: SIMD8<Float> = .zero
    private var head: Int = 0
    private var overflow: [Float]?
    private(set) var count: Int

    var isEmpty: Bool {
        count == 0
    }

    var last: Float? {
        guard count > 0 else { return nil }
        return self[count - 1]
    }

    init(repeating value: Float = 0, count: Int) {
        let clampedCount = max(0, count)
        self.count = clampedCount
        if clampedCount > Self.inlineCapacity {
            self.overflow = Array(repeating: value, count: clampedCount)
        } else if value != 0 {
            let vector = SIMD8<Float>(repeating: value)
            self.lane0 = vector
            self.lane1 = vector
            self.lane2 = vector
            self.lane3 = vector
        }
    }

    init(levels: [Float]) {
        self.count = levels.count
        if levels.count > Self.inlineCapacity {
            self.overflow = levels
        } else {
            for (index, value) in levels.enumerated() {
                setRaw(index, to: value)
            }
        }
    }

    subscript(index: Int) -> Float {
        precondition(index >= 0 && index < count, "AudioMeterLevelsBuffer index out of bounds")
        if let overflow {
            return overflow[index]
        }
        let physical = (head + index) % count
        return getRaw(physical)
    }

    mutating func push(_ value: Float) {
        guard count > 0 else { return }
        if var overflow {
            for index in 0..<(overflow.count - 1) {
                overflow[index] = overflow[index + 1]
            }
            overflow[overflow.count - 1] = value
            self.overflow = overflow
            return
        }
        setRaw(head, to: value)
        head += 1
        if head >= count {
            head = 0
        }
    }

    func toArray() -> [Float] {
        if let overflow {
            return overflow
        }
        guard count > 0 else { return [] }
        var result: [Float] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            result.append(self[index])
        }
        return result
    }

    static func == (lhs: AudioMeterLevelsBuffer, rhs: AudioMeterLevelsBuffer) -> Bool {
        guard lhs.count == rhs.count else { return false }
        if let lOverflow = lhs.overflow, let rOverflow = rhs.overflow {
            return lOverflow == rOverflow
        }
        for index in 0..<lhs.count {
            if lhs[index] != rhs[index] {
                return false
            }
        }
        return true
    }

    private func getRaw(_ physical: Int) -> Float {
        switch physical >> 3 {
        case 0: return lane0[physical & 7]
        case 1: return lane1[physical & 7]
        case 2: return lane2[physical & 7]
        default: return lane3[physical & 7]
        }
    }

    private mutating func setRaw(_ physical: Int, to value: Float) {
        switch physical >> 3 {
        case 0: lane0[physical & 7] = value
        case 1: lane1[physical & 7] = value
        case 2: lane2[physical & 7] = value
        default: lane3[physical & 7] = value
        }
    }
}

struct AudioMeterSnapshot: Equatable, Sendable {
    var levelsBuffer: AudioMeterLevelsBuffer
    var bands: AudioBandLevels
    var noiseFloor: Float

    var levels: [Float] {
        levelsBuffer.toArray()
    }
}

@MainActor
final class AudioMeterState: ObservableObject {
    @Published private(set) var snapshot: AudioMeterSnapshot

    private var voiceEnvelope = AdaptiveVoiceEnvelope()
    private var lastAudioLevelTimestamp: CFAbsoluteTime?

    init(
        barCount: Int = OverlayAppearanceStore.size.waveformBarCount,
        noiseFloor: Float = Float(OverlayAppearanceStore.waveformNoiseFloor)
    ) {
        self.snapshot = AudioMeterSnapshot(
            levelsBuffer: AudioMeterLevelsBuffer(repeating: 0, count: barCount),
            bands: .zero,
            noiseFloor: noiseFloor
        )
    }

    var audioLevels: [Float] {
        get { snapshot.levels }
        set {
            var next = snapshot
            next.levelsBuffer = AudioMeterLevelsBuffer(levels: newValue)
            snapshot = next
        }
    }

    var audioBands: AudioBandLevels {
        get { snapshot.bands }
        set {
            var next = snapshot
            next.bands = newValue
            snapshot = next
        }
    }

    var noiseFloor: Float {
        snapshot.noiseFloor
    }

    func pushAudioLevel(_ level: Float, bands: AudioBandLevels? = nil, decibels: Float? = nil) {
        let now = CFAbsoluteTimeGetCurrent()
        let dt: Float
        if let lastTimestamp = lastAudioLevelTimestamp {
            dt = Float(max(0.008, min(0.15, now - lastTimestamp)))
        } else {
            dt = 1 / 31.25
        }
        lastAudioLevelTimestamp = now

        let noiseFloor = Float(OverlayAppearanceStore.waveformNoiseFloor)
        let inputDecibels = decibels ?? AudioLevelVisualizer.approximateDecibels(fromLevel: level)
        let voiceLevel = voiceEnvelope.step(decibels: inputDecibels, dt: dt, noiseFloorSetting: noiseFloor)

        let rawBands = (bands ?? AudioBandLevels.synthesized(from: level)).normalized(noiseFloor: noiseFloor)
        let maxRawBand = max(rawBands.low, max(rawBands.mid, rawBands.high))
        let targetBands: AudioBandLevels
        if voiceLevel <= 0.001 {
            targetBands = .zero
        } else if maxRawBand > 0.001 {
            let scale = min(2.4, voiceLevel / maxRawBand)
            targetBands = AudioBandLevels(
                low: min(1, rawBands.low * scale),
                mid: min(1, rawBands.mid * scale),
                high: min(1, rawBands.high * scale)
            )
        } else {
            targetBands = AudioBandLevels.synthesized(from: voiceLevel)
        }

        var nextSnapshot = snapshot
        nextSnapshot.noiseFloor = noiseFloor
        nextSnapshot.bands = AudioBandLevels(
            low: Self.smoothBand(current: nextSnapshot.bands.low, target: targetBands.low),
            mid: Self.smoothBand(current: nextSnapshot.bands.mid, target: targetBands.mid),
            high: Self.smoothBand(current: nextSnapshot.bands.high, target: targetBands.high)
        )

        let targetCount = OverlayAppearanceStore.size.waveformBarCount
        if nextSnapshot.levelsBuffer.count != targetCount {
            var resized = AudioMeterLevelsBuffer(repeating: 0, count: targetCount)
            if targetCount > 0 {
                resized.push(voiceLevel)
            }
            nextSnapshot.levelsBuffer = resized
        } else {
            let currentLevel = nextSnapshot.levelsBuffer.last ?? 0
            let coefficient: Float = voiceLevel > currentLevel ? 0.90 : 0.58
            let smoothedLevel = currentLevel + (voiceLevel - currentLevel) * coefficient
            nextSnapshot.levelsBuffer.push(smoothedLevel)
        }

        snapshot = nextSnapshot
    }

    func resetAudioLevels() {
        voiceEnvelope.reset()
        lastAudioLevelTimestamp = nil
        snapshot = AudioMeterSnapshot(
            levelsBuffer: AudioMeterLevelsBuffer(repeating: 0, count: OverlayAppearanceStore.size.waveformBarCount),
            bands: .zero,
            noiseFloor: Float(OverlayAppearanceStore.waveformNoiseFloor)
        )
    }

    private static func smoothBand(current: Float, target: Float) -> Float {
        let coefficient: Float = target > current ? 0.82 : 0.48
        return current + (target - current) * coefficient
    }
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var loginStatus: LoginStatus = .checking
    @Published var recordingState: RecordingState = .idle
    @Published var transcript: String = ""
    @Published var errorMessage: String?
    @Published var lastTranscript: String
    @Published var transcriptHistory: [String]
    @Published var overlayMode: OverlayMode = .dictation

    let audioMeter = AudioMeterState()

    var audioLevels: [Float] {
        get { audioMeter.audioLevels }
        set { audioMeter.audioLevels = newValue }
    }

    var audioBands: AudioBandLevels {
        get { audioMeter.audioBands }
        set { audioMeter.audioBands = newValue }
    }

    // Overlay button actions, wired up by TranscriptionManager.
    var onCancelTapped: (() -> Void)?
    var onSubmitTapped: (() -> Void)?

    var isRecordingLike: Bool {
        recordingState == .starting || recordingState == .recording || recordingState == .stopping
    }

    func pushAudioLevel(_ level: Float, bands: AudioBandLevels? = nil, decibels: Float? = nil) {
        audioMeter.pushAudioLevel(level, bands: bands, decibels: decibels)
    }

    func resetAudioLevels() {
        audioMeter.resetAudioLevels()
    }

    private init() {
        let history = TranscriptHistoryStore.load()
        transcriptHistory = history
        lastTranscript = history.last ?? ""
    }

    private init(transcriptHistory: [String]) {
        self.transcriptHistory = transcriptHistory
        self.lastTranscript = transcriptHistory.last ?? ""
    }

    static func makeIsolatedForTesting(transcriptHistory: [String] = []) -> AppState {
        AppState(transcriptHistory: transcriptHistory)
    }
}
