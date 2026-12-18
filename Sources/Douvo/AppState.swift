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
    @Published var audioLevels: [Float] = Array(repeating: 0, count: OverlayAppearanceStore.size.waveformBarCount)
    @Published var audioBands: AudioBandLevels = .zero

    private var voiceEnvelope = AdaptiveVoiceEnvelope()
    private var lastAudioLevelTimestamp: CFAbsoluteTime?

    // Overlay button actions, wired up by TranscriptionManager.
    var onCancelTapped: (() -> Void)?
    var onSubmitTapped: (() -> Void)?

    var isRecordingLike: Bool {
        recordingState == .starting || recordingState == .recording || recordingState == .stopping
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
        audioBands = AudioBandLevels(
            low: Self.smoothBand(current: audioBands.low, target: targetBands.low),
            mid: Self.smoothBand(current: audioBands.mid, target: targetBands.mid),
            high: Self.smoothBand(current: audioBands.high, target: targetBands.high)
        )
        let targetCount = OverlayAppearanceStore.size.waveformBarCount
        guard audioLevels.count == targetCount else {
            audioLevels = Array(repeating: 0, count: max(0, targetCount - 1)) + [voiceLevel]
            return
        }

        var nextLevels = Array(audioLevels.dropFirst())
        let currentLevel = audioLevels.last ?? 0
        let coefficient: Float = voiceLevel > currentLevel ? 0.90 : 0.58
        let smoothedLevel = currentLevel + (voiceLevel - currentLevel) * coefficient
        nextLevels.append(smoothedLevel)
        audioLevels = nextLevels
    }

    func resetAudioLevels() {
        audioLevels = Array(repeating: 0, count: OverlayAppearanceStore.size.waveformBarCount)
        audioBands = .zero
        voiceEnvelope.reset()
        lastAudioLevelTimestamp = nil
    }

    private static func smoothBand(current: Float, target: Float) -> Float {
        let coefficient: Float = target > current ? 0.82 : 0.48
        return current + (target - current) * coefficient
    }

    private init() {
        let history = TranscriptHistoryStore.load()
        transcriptHistory = history
        lastTranscript = history.last ?? ""
    }

    private static func normalizedVoiceLevel(from level: Float) -> Float {
        let noiseFloor = Float(OverlayAppearanceStore.waveformNoiseFloor)
        return AudioLevelVisualizer.normalizedVoiceLevel(from: level, noiseFloor: noiseFloor)
    }

}
