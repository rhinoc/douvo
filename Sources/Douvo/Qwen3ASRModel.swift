import Foundation
import MLX
import MLXLLM
import MLXLMCommon
import MLXNN
import Tokenizers

// MARK: - Configuration

struct Qwen3AudioEncoderConfig: Codable, Sendable {
    let numMelBins: Int
    let encoderLayers: Int
    let encoderAttentionHeads: Int
    let encoderFfnDim: Int
    let dModel: Int
    let maxSourcePositions: Int
    let nWindow: Int
    let outputDim: Int
    let nWindowInfer: Int
    let downsampleHiddenSize: Int

    enum CodingKeys: String, CodingKey {
        case numMelBins = "num_mel_bins"
        case encoderLayers = "encoder_layers"
        case encoderAttentionHeads = "encoder_attention_heads"
        case encoderFfnDim = "encoder_ffn_dim"
        case dModel = "d_model"
        case maxSourcePositions = "max_source_positions"
        case nWindow = "n_window"
        case outputDim = "output_dim"
        case nWindowInfer = "n_window_infer"
        case downsampleHiddenSize = "downsample_hidden_size"
    }

    init(
        numMelBins: Int = 128,
        encoderLayers: Int = 24,
        encoderAttentionHeads: Int = 16,
        encoderFfnDim: Int = 4096,
        dModel: Int = 1024,
        maxSourcePositions: Int = 1500,
        nWindow: Int = 50,
        outputDim: Int = 2048,
        nWindowInfer: Int = 800,
        downsampleHiddenSize: Int = 480
    ) {
        self.numMelBins = numMelBins
        self.encoderLayers = encoderLayers
        self.encoderAttentionHeads = encoderAttentionHeads
        self.encoderFfnDim = encoderFfnDim
        self.dModel = dModel
        self.maxSourcePositions = maxSourcePositions
        self.nWindow = nWindow
        self.outputDim = outputDim
        self.nWindowInfer = nWindowInfer
        self.downsampleHiddenSize = downsampleHiddenSize
    }

    init(from decoder: Swift.Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        numMelBins = try container.decodeIfPresent(Int.self, forKey: .numMelBins) ?? 128
        encoderLayers = try container.decodeIfPresent(Int.self, forKey: .encoderLayers) ?? 24
        encoderAttentionHeads = try container.decodeIfPresent(Int.self, forKey: .encoderAttentionHeads) ?? 16
        encoderFfnDim = try container.decodeIfPresent(Int.self, forKey: .encoderFfnDim) ?? 4096
        dModel = try container.decodeIfPresent(Int.self, forKey: .dModel) ?? 1024
        maxSourcePositions = try container.decodeIfPresent(Int.self, forKey: .maxSourcePositions) ?? 1500
        nWindow = try container.decodeIfPresent(Int.self, forKey: .nWindow) ?? 50
        outputDim = try container.decodeIfPresent(Int.self, forKey: .outputDim) ?? 2048
        nWindowInfer = try container.decodeIfPresent(Int.self, forKey: .nWindowInfer) ?? 800
        downsampleHiddenSize = try container.decodeIfPresent(Int.self, forKey: .downsampleHiddenSize) ?? 480
    }
}

struct Qwen3TextConfig: Codable, Sendable {
    let vocabSize: Int
    let hiddenSize: Int
    let intermediateSize: Int
    let numHiddenLayers: Int
    let numAttentionHeads: Int
    let numKeyValueHeads: Int
    let headDim: Int
    let rmsNormEps: Float
    let ropeTheta: Float
    let tieWordEmbeddings: Bool

    enum CodingKeys: String, CodingKey {
        case vocabSize = "vocab_size"
        case hiddenSize = "hidden_size"
        case intermediateSize = "intermediate_size"
        case numHiddenLayers = "num_hidden_layers"
        case numAttentionHeads = "num_attention_heads"
        case numKeyValueHeads = "num_key_value_heads"
        case headDim = "head_dim"
        case rmsNormEps = "rms_norm_eps"
        case ropeTheta = "rope_theta"
        case tieWordEmbeddings = "tie_word_embeddings"
    }

    init(
        vocabSize: Int = 151936,
        hiddenSize: Int = 1024,
        intermediateSize: Int = 3072,
        numHiddenLayers: Int = 28,
        numAttentionHeads: Int = 16,
        numKeyValueHeads: Int = 8,
        headDim: Int = 128,
        rmsNormEps: Float = 1e-6,
        ropeTheta: Float = 1_000_000.0,
        tieWordEmbeddings: Bool = true
    ) {
        self.vocabSize = vocabSize
        self.hiddenSize = hiddenSize
        self.intermediateSize = intermediateSize
        self.numHiddenLayers = numHiddenLayers
        self.numAttentionHeads = numAttentionHeads
        self.numKeyValueHeads = numKeyValueHeads
        self.headDim = headDim
        self.rmsNormEps = rmsNormEps
        self.ropeTheta = ropeTheta
        self.tieWordEmbeddings = tieWordEmbeddings
    }

    init(from decoder: Swift.Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        vocabSize = try container.decodeIfPresent(Int.self, forKey: .vocabSize) ?? 151936
        hiddenSize = try container.decodeIfPresent(Int.self, forKey: .hiddenSize) ?? 1024
        intermediateSize = try container.decodeIfPresent(Int.self, forKey: .intermediateSize) ?? 3072
        numHiddenLayers = try container.decodeIfPresent(Int.self, forKey: .numHiddenLayers) ?? 28
        numAttentionHeads = try container.decodeIfPresent(Int.self, forKey: .numAttentionHeads) ?? 16
        numKeyValueHeads = try container.decodeIfPresent(Int.self, forKey: .numKeyValueHeads) ?? 8
        headDim = try container.decodeIfPresent(Int.self, forKey: .headDim) ?? 128
        rmsNormEps = try container.decodeIfPresent(Float.self, forKey: .rmsNormEps) ?? 1e-6
        ropeTheta = try container.decodeIfPresent(Float.self, forKey: .ropeTheta) ?? 1_000_000.0
        tieWordEmbeddings = try container.decodeIfPresent(Bool.self, forKey: .tieWordEmbeddings) ?? true
    }
}

struct Qwen3ASRQuantizationConfig: Codable, Sendable, Equatable {
    let groupSize: Int
    let bits: Int

    enum CodingKeys: String, CodingKey {
        case groupSize = "group_size"
        case bits
    }

    init(groupSize: Int = 64, bits: Int = 4) {
        self.groupSize = groupSize
        self.bits = bits
    }

    init(from decoder: Swift.Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        groupSize = try container.decodeIfPresent(Int.self, forKey: .groupSize) ?? 64
        bits = try container.decodeIfPresent(Int.self, forKey: .bits) ?? 4
    }
}

struct Qwen3ASRConfiguration: Codable, Sendable {
    let modelType: String
    let audioConfig: Qwen3AudioEncoderConfig
    let textConfig: Qwen3TextConfig
    let audioStartTokenID: Int
    let audioEndTokenID: Int
    let audioTokenID: Int
    let supportLanguages: [String]
    let quantization: Qwen3ASRQuantizationConfig?

    private struct ThinkerContainer: Codable {
        let audioConfig: Qwen3AudioEncoderConfig?
        let textConfig: Qwen3TextConfig?
        let audioStartTokenID: Int?
        let audioEndTokenID: Int?
        let audioTokenID: Int?

        enum CodingKeys: String, CodingKey {
            case audioConfig = "audio_config"
            case textConfig = "text_config"
            case audioStartTokenID = "audio_start_token_id"
            case audioEndTokenID = "audio_end_token_id"
            case audioTokenID = "audio_token_id"
        }
    }

    enum CodingKeys: String, CodingKey {
        case modelType = "model_type"
        case thinkerConfig = "thinker_config"
        case audioConfig = "audio_config"
        case textConfig = "text_config"
        case audioStartTokenID = "audio_start_token_id"
        case audioEndTokenID = "audio_end_token_id"
        case audioTokenID = "audio_token_id"
        case supportLanguages = "support_languages"
        case quantization
        case quantizationConfig = "quantization_config"
    }

    init(
        modelType: String = "qwen3_asr",
        audioConfig: Qwen3AudioEncoderConfig = Qwen3AudioEncoderConfig(),
        textConfig: Qwen3TextConfig = Qwen3TextConfig(),
        audioStartTokenID: Int = 151669,
        audioEndTokenID: Int = 151670,
        audioTokenID: Int = 151676,
        supportLanguages: [String] = ["Chinese", "English", "Cantonese"],
        quantization: Qwen3ASRQuantizationConfig? = nil
    ) {
        self.modelType = modelType
        self.audioConfig = audioConfig
        self.textConfig = textConfig
        self.audioStartTokenID = audioStartTokenID
        self.audioEndTokenID = audioEndTokenID
        self.audioTokenID = audioTokenID
        self.supportLanguages = supportLanguages
        self.quantization = quantization
    }

    init(from decoder: Swift.Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        modelType = try container.decodeIfPresent(String.self, forKey: .modelType) ?? "qwen3_asr"
        let thinker = try container.decodeIfPresent(ThinkerContainer.self, forKey: .thinkerConfig)
        let topAudioConfig = try container.decodeIfPresent(Qwen3AudioEncoderConfig.self, forKey: .audioConfig)
        audioConfig = thinker?.audioConfig ?? topAudioConfig ?? Qwen3AudioEncoderConfig()
        let topTextConfig = try container.decodeIfPresent(Qwen3TextConfig.self, forKey: .textConfig)
        textConfig = thinker?.textConfig ?? topTextConfig ?? Qwen3TextConfig()
        let topStartID = try container.decodeIfPresent(Int.self, forKey: .audioStartTokenID)
        audioStartTokenID = thinker?.audioStartTokenID ?? topStartID ?? 151669
        let topEndID = try container.decodeIfPresent(Int.self, forKey: .audioEndTokenID)
        audioEndTokenID = thinker?.audioEndTokenID ?? topEndID ?? 151670
        let topTokenID = try container.decodeIfPresent(Int.self, forKey: .audioTokenID)
        audioTokenID = thinker?.audioTokenID ?? topTokenID ?? 151676
        supportLanguages = try container.decodeIfPresent([String].self, forKey: .supportLanguages) ?? []
        let primaryQuant = try container.decodeIfPresent(Qwen3ASRQuantizationConfig.self, forKey: .quantization)
        let fallbackQuant = try container.decodeIfPresent(Qwen3ASRQuantizationConfig.self, forKey: .quantizationConfig)
        quantization = primaryQuant ?? fallbackQuant
    }

    func encode(to encoder: Swift.Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(modelType, forKey: .modelType)
        try container.encode(audioConfig, forKey: .audioConfig)
        try container.encode(textConfig, forKey: .textConfig)
        try container.encode(audioStartTokenID, forKey: .audioStartTokenID)
        try container.encode(audioEndTokenID, forKey: .audioEndTokenID)
        try container.encode(audioTokenID, forKey: .audioTokenID)
        try container.encode(supportLanguages, forKey: .supportLanguages)
        try container.encodeIfPresent(quantization, forKey: .quantization)
    }
}

// MARK: - Audio Frontend (Whisper-compatible Slaney Log-Mel Spectrogram)

final class Qwen3ASRAudioFrontend: @unchecked Sendable {
    static let sampleRate = 16_000
    static let nFft = 400
    static let hopLength = 160

    let nMels: Int
    private let window: MLXArray
    private let melFilterbank: MLXArray

    init(nMels: Int = 128) {
        self.nMels = nMels
        self.window = Self.makePeriodicHannWindow(size: Self.nFft)
        self.melFilterbank = Self.makeSlaneyMelFilters(
            sampleRate: Self.sampleRate,
            nFft: Self.nFft,
            nMels: nMels
        )
    }

    static func makePeriodicHannWindow(size: Int) -> MLXArray {
        let denom = Float(size)
        var values = [Float](repeating: 0, count: size)
        for n in 0..<size {
            values[n] = 0.5 * (1.0 - cos(2.0 * Float.pi * Float(n) / denom))
        }
        return MLXArray(values)
    }

    static func makeSlaneyMelFilters(
        sampleRate: Int = 16_000,
        nFft: Int = 400,
        nMels: Int = 128,
        fMin: Float = 0.0,
        fMax: Float? = nil
    ) -> MLXArray {
        let maxFrequency = fMax ?? Float(sampleRate) / 2.0
        let nFreqs = nFft / 2 + 1
        let fSp: Float = 200.0 / 3.0
        let minLogHz: Float = 1000.0
        let minLogMel = (minLogHz - fMin) / fSp
        let logStep = log(Float(6.4)) / 27.0

        func hzToMel(_ freq: Float) -> Float {
            if freq < minLogHz {
                return (freq - fMin) / fSp
            }
            return minLogMel + log(freq / minLogHz) / logStep
        }

        func melToHz(_ mel: Float) -> Float {
            if mel < minLogMel {
                return fMin + fSp * mel
            }
            return minLogHz * exp(logStep * (mel - minLogMel))
        }

        let mMin = hzToMel(fMin)
        let mMax = hzToMel(maxFrequency)
        var fPts = [Float](repeating: 0, count: nMels + 2)
        for i in 0..<(nMels + 2) {
            let mel = mMin + Float(i) * (mMax - mMin) / Float(nMels + 1)
            fPts[i] = melToHz(mel)
        }

        var allFreqs = [Float](repeating: 0, count: nFreqs)
        for i in 0..<nFreqs {
            allFreqs[i] = Float(i) * Float(sampleRate) / Float(nFft)
        }

        var flat = [Float](repeating: 0, count: nFreqs * nMels)
        for j in 0..<nMels {
            let low = fPts[j]
            let center = fPts[j + 1]
            let high = fPts[j + 2]
            let enorm = 2.0 / (high - low)
            for i in 0..<nFreqs {
                let freq = allFreqs[i]
                var weight: Float = 0
                if freq >= low && freq < center {
                    weight = (freq - low) / (center - low)
                } else if freq >= center && freq <= high {
                    weight = (high - freq) / (high - center)
                }
                if weight > 0 {
                    flat[i * nMels + j] = weight * enorm
                }
            }
        }
        return MLXArray(flat).reshaped([nFreqs, nMels])
    }

    private static func reverse1D(_ arr: MLXArray) -> MLXArray {
        let len = arr.dim(0)
        guard len > 1 else { return arr }
        let indices = (0..<len).map { Int32(len - 1 - $0) }
        return arr[MLXArray(indices)]
    }

    /// Applies a smooth soft-knee limiter above `threshold` (0.85) so transient microphone pops
    /// or keystrokes do not inflate `melSpec.max()` and darken normal speech under Whisper's
    /// `maxVal - 8.0` dynamic range clamp. Samples within `[-threshold, threshold]` are untouched.
    static func applySoftLimiter(_ samples: [Float], threshold: Float = 0.85) -> [Float] {
        guard !samples.isEmpty else { return samples }
        var needsLimiting = false
        for s in samples {
            if abs(s) > threshold {
                needsLimiting = true
                break
            }
        }
        guard needsLimiting else { return samples }

        let headroom = max(0.01, 1.0 - threshold)
        var out = [Float](repeating: 0, count: samples.count)
        for i in 0..<samples.count {
            let s = samples[i]
            let a = abs(s)
            if a <= threshold {
                out[i] = s
            } else {
                let limited = threshold + headroom * tanhf((a - threshold) / headroom)
                out[i] = s >= 0 ? limited : -limited
            }
        }
        return out
    }

    /// Computes Whisper-compatible Slaney log-mel spectrogram `[numFrames, nMels]` from 1D 16 kHz audio.
    func computeLogMelSpectrogram(_ rawAudio: MLXArray) -> MLXArray {
        let padding = Self.nFft / 2
        var audio = rawAudio.ndim > 1 ? rawAudio.mean(axis: -1) : rawAudio
        audio = audio.asType(.float32)

        // Ensure reflect padding always has enough samples.
        let minRequiredSamples = padding + 2
        if audio.dim(0) < minRequiredSamples {
            let padWidth = minRequiredSamples - audio.dim(0)
            audio = MLX.padded(audio, widths: [IntOrPair((0, padWidth))])
        }

        let audioLen = audio.dim(0)
        let prefix = Self.reverse1D(audio[1..<(padding + 1)])
        let suffix = Self.reverse1D(audio[(audioLen - padding - 1)..<(audioLen - 1)])
        let padded = MLX.concatenated([prefix, audio, suffix], axis: 0)

        let paddedLen = padded.dim(0)
        let numFrames = 1 + (paddedLen - Self.nFft) / Self.hopLength
        let frames = asStrided(padded, [numFrames, Self.nFft], strides: [Self.hopLength, 1], offset: 0)
        let windowed = frames * window
        let freqs = MLXFFT.rfft(windowed, axis: 1)

        // Match WhisperFeatureExtractor / mlx-audio: drop last centered frame.
        let kept = numFrames > 1 ? freqs[0..<(numFrames - 1)] : freqs
        let magnitudes = MLX.abs(kept).square()

        var melSpec = MLX.matmul(magnitudes, melFilterbank)
        melSpec = MLX.maximum(melSpec, MLXArray(Float(1e-10)))
        melSpec = MLX.log10(melSpec)
        let maxVal = melSpec.max()
        melSpec = MLX.maximum(melSpec, maxVal - MLXArray(Float(8.0)))
        melSpec = (melSpec + MLXArray(Float(4.0))) / MLXArray(Float(4.0))
        return melSpec
    }
}

// MARK: - Audio Encoder

private func qwen3FeatureLengthAfterConvStem(_ inputLength: Int) -> Int {
    (0..<3).reduce(inputLength) { length, _ in (length + 1) / 2 }
}

func qwen3ASRFeatureOutputLength(forFrameCount frameCount: Int) -> Int {
    guard frameCount > 0 else { return 0 }
    let fullChunks = frameCount / 100
    let remainder = frameCount % 100
    let remainderTokens = remainder > 0 ? qwen3FeatureLengthAfterConvStem(remainder) : 0
    return fullChunks * 13 + remainderTokens
}

private struct Qwen3ASRSinusoidalPE: @unchecked Sendable {
    let positionalEmbedding: MLXArray

    init(length: Int, channels: Int, maxTimescale: Float = 10_000.0) {
        precondition(channels % 2 == 0, "SinusoidalPE channels must be even")
        let half = channels / 2
        let logTimescaleIncrement = log(maxTimescale) / Float(half - 1)
        let invTimescales = MLX.exp(
            -logTimescaleIncrement * MLXArray(0..<half).asType(.float32)
        )
        let positions = MLXArray(0..<length).asType(.float32).reshaped(-1, 1)
        let scaledTime = positions * invTimescales.reshaped(1, -1)
        self.positionalEmbedding = MLX.concatenated(
            [MLX.sin(scaledTime), MLX.cos(scaledTime)],
            axis: 1
        )
    }

    func callAsFunction(_ seqLen: Int) -> MLXArray {
        positionalEmbedding[0..<seqLen]
    }
}

private final class Qwen3ASRAudioAttention: Module {
    let embedDim: Int
    let numHeads: Int
    let headDim: Int
    let scaling: Float

    @ModuleInfo(key: "q_proj") var qProj: Linear
    @ModuleInfo(key: "k_proj") var kProj: Linear
    @ModuleInfo(key: "v_proj") var vProj: Linear
    @ModuleInfo(key: "out_proj") var outProj: Linear

    init(_ config: Qwen3AudioEncoderConfig) {
        embedDim = config.dModel
        numHeads = config.encoderAttentionHeads
        headDim = embedDim / numHeads
        scaling = pow(Float(headDim), -0.5)

        _qProj.wrappedValue = Linear(embedDim, embedDim, bias: true)
        _kProj.wrappedValue = Linear(embedDim, embedDim, bias: true)
        _vProj.wrappedValue = Linear(embedDim, embedDim, bias: true)
        _outProj.wrappedValue = Linear(embedDim, embedDim, bias: true)
    }

    func callAsFunction(_ hiddenStates: MLXArray) -> MLXArray {
        let batch = hiddenStates.dim(0)
        let seqLen = hiddenStates.dim(1)

        let queries = qProj(hiddenStates)
            .reshaped(batch, seqLen, numHeads, headDim)
            .transposed(0, 2, 1, 3)
        let keys = kProj(hiddenStates)
            .reshaped(batch, seqLen, numHeads, headDim)
            .transposed(0, 2, 1, 3)
        let values = vProj(hiddenStates)
            .reshaped(batch, seqLen, numHeads, headDim)
            .transposed(0, 2, 1, 3)

        let attn = MLXFast.scaledDotProductAttention(
            queries: queries,
            keys: keys,
            values: values,
            scale: scaling,
            mask: .none
        )
        return outProj(attn.transposed(0, 2, 1, 3).reshaped(batch, seqLen, embedDim))
    }
}

private final class Qwen3ASRAudioEncoderLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttn: Qwen3ASRAudioAttention
    @ModuleInfo(key: "self_attn_layer_norm") var selfAttnLayerNorm: LayerNorm
    @ModuleInfo(key: "fc1") var fc1: Linear
    @ModuleInfo(key: "fc2") var fc2: Linear
    @ModuleInfo(key: "final_layer_norm") var finalLayerNorm: LayerNorm

    init(_ config: Qwen3AudioEncoderConfig) {
        let embedDim = config.dModel
        _selfAttn.wrappedValue = Qwen3ASRAudioAttention(config)
        _selfAttnLayerNorm.wrappedValue = LayerNorm(dimensions: embedDim)
        _fc1.wrappedValue = Linear(embedDim, config.encoderFfnDim)
        _fc2.wrappedValue = Linear(config.encoderFfnDim, embedDim)
        _finalLayerNorm.wrappedValue = LayerNorm(dimensions: embedDim)
    }

    func callAsFunction(_ hiddenStates: MLXArray) -> MLXArray {
        let attnOut = selfAttn(selfAttnLayerNorm(hiddenStates))
        let h = hiddenStates + attnOut
        let ffnOut = fc2(gelu(fc1(finalLayerNorm(h))))
        return h + ffnOut
    }
}

/// Caches post-projection Audio Encoder features for completed 8-second (`nWindowInfer = 800` frames)
/// encoder windows. Because Qwen3-ASR encoder attention is strictly intra-window (no cross-window
/// attention) and `ln_post/proj1/proj2` are pointwise per-token, completed leading windows can be
/// reused directly across live previews and finalization.
final class Qwen3ASRWindowFeatureCache: @unchecked Sendable {
    private struct Entry {
        let fingerprint: UInt64
        let features: MLXArray
    }

    private let lock = NSLock()
    private var entries: [Int: Entry] = [:]

    func features(forWindowIndex index: Int, fingerprint: UInt64) -> MLXArray? {
        lock.withLock {
            guard let entry = entries[index], entry.fingerprint == fingerprint else {
                return nil
            }
            return entry.features
        }
    }

    func store(_ features: MLXArray, forWindowIndex index: Int, fingerprint: UInt64) {
        lock.withLock {
            entries[index] = Entry(fingerprint: fingerprint, features: features)
        }
    }

    func clear() {
        lock.withLock {
            entries.removeAll()
        }
    }

    var cachedWindowCount: Int {
        lock.withLock { entries.count }
    }

    /// Fast deterministic fingerprint for a slice of 16 kHz audio corresponding to one 8-second window.
    static func fingerprint(for samples: ArraySlice<Float>) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        hash ^= UInt64(samples.count)
        hash &*= 1_099_511_628_211
        guard !samples.isEmpty else { return hash }
        let step = max(1, samples.count / 256)
        var idx = samples.startIndex
        while idx < samples.endIndex {
            // Quantize to 1e-4 to ignore trivial float rounding while catching any real waveform change.
            let quantized = Int32((samples[idx] * 10_000).rounded())
            hash ^= UInt64(bitPattern: Int64(quantized))
            hash &*= 1_099_511_628_211
            idx = samples.index(idx, offsetBy: step, limitedBy: samples.endIndex) ?? samples.endIndex
        }
        return hash
    }
}

private final class Qwen3ASRAudioEncoder: Module {
    let config: Qwen3AudioEncoderConfig
    let nWindow: Int
    let nWindowInfer: Int

    @ModuleInfo(key: "conv2d1") var conv2d1: Conv2d
    @ModuleInfo(key: "conv2d2") var conv2d2: Conv2d
    @ModuleInfo(key: "conv2d3") var conv2d3: Conv2d
    @ModuleInfo(key: "conv_out") var convOut: Linear
    @ModuleInfo(key: "layers") var layers: [Qwen3ASRAudioEncoderLayer]
    @ModuleInfo(key: "ln_post") var lnPost: LayerNorm
    @ModuleInfo(key: "proj1") var proj1: Linear
    @ModuleInfo(key: "proj2") var proj2: Linear

    let positionalEmbedding: Qwen3ASRSinusoidalPE

    init(_ config: Qwen3AudioEncoderConfig) {
        self.config = config
        let embedDim = config.dModel
        self.nWindow = config.nWindow
        self.nWindowInfer = config.nWindowInfer

        _conv2d1.wrappedValue = Conv2d(
            inputChannels: 1,
            outputChannels: config.downsampleHiddenSize,
            kernelSize: 3,
            stride: 2,
            padding: 1
        )
        _conv2d2.wrappedValue = Conv2d(
            inputChannels: config.downsampleHiddenSize,
            outputChannels: config.downsampleHiddenSize,
            kernelSize: 3,
            stride: 2,
            padding: 1
        )
        _conv2d3.wrappedValue = Conv2d(
            inputChannels: config.downsampleHiddenSize,
            outputChannels: config.downsampleHiddenSize,
            kernelSize: 3,
            stride: 2,
            padding: 1
        )

        let freqAfterConv = qwen3FeatureLengthAfterConvStem(config.numMelBins)
        _convOut.wrappedValue = Linear(
            config.downsampleHiddenSize * freqAfterConv,
            embedDim,
            bias: false
        )
        positionalEmbedding = Qwen3ASRSinusoidalPE(
            length: config.maxSourcePositions,
            channels: embedDim
        )
        _layers.wrappedValue = (0..<config.encoderLayers).map { _ in
            Qwen3ASRAudioEncoderLayer(config)
        }
        _lnPost.wrappedValue = LayerNorm(dimensions: embedDim)
        _proj1.wrappedValue = Linear(embedDim, embedDim)
        _proj2.wrappedValue = Linear(embedDim, config.outputDim)
    }

    func callAsFunction(_ inputFeatures: MLXArray) -> MLXArray {
        encode(inputFeatures, windowFingerprints: nil, windowCache: nil).features
    }

    /// Encodes `[1, nMels, nFrames]`, optionally reusing cached post-projection features for
    /// completed `nWindowInfer` (800-frame / 8-second) leading windows.
    func encode(
        _ inputFeatures: MLXArray,
        windowFingerprints: [UInt64]?,
        windowCache: Qwen3ASRWindowFeatureCache?
    ) -> (features: MLXArray, cacheHits: Int) {
        let feat = inputFeatures[0] // [nMels, nFrames]
        let featLen = feat.dim(1)
        let chunkSize = nWindow * 2 // 100 frames
        let windowFrames = max(chunkSize, (nWindowInfer / chunkSize) * chunkSize) // 800 frames

        let totalWindows = max(1, Int(ceil(Double(featLen) / Double(windowFrames))))
        var outputByWindow = [MLXArray?](repeating: nil, count: totalWindows)
        var uncachedWindows: [(index: Int, startFrame: Int, endFrame: Int, isFull: Bool, fingerprint: UInt64?)] = []
        var cacheHits = 0

        for winIdx in 0..<totalWindows {
            let startFrame = winIdx * windowFrames
            let endFrame = min(startFrame + windowFrames, featLen)
            let isFull = (endFrame - startFrame) == windowFrames
            let fp: UInt64? = (isFull && windowFingerprints != nil && winIdx < windowFingerprints!.count)
                ? windowFingerprints![winIdx]
                : nil

            if isFull, let fp, let cached = windowCache?.features(forWindowIndex: winIdx, fingerprint: fp) {
                outputByWindow[winIdx] = cached
                cacheHits += 1
            } else {
                uncachedWindows.append((winIdx, startFrame, endFrame, isFull, fp))
            }
        }

        if !uncachedWindows.isEmpty {
            // Encode uncached windows through Conv2d stem + intra-window Transformer + projection.
            var paddedChunks: [MLXArray] = []
            var chunkLengths: [Int] = []
            var chunkCountsPerWindow: [Int] = []

            for item in uncachedWindows {
                let winLen = item.endFrame - item.startFrame
                let numChunks = max(1, Int(ceil(Double(winLen) / Double(chunkSize))))
                chunkCountsPerWindow.append(numChunks)

                var pos = item.startFrame
                for j in 0..<numChunks {
                    let clen: Int
                    if j == numChunks - 1 {
                        let rem = winLen % chunkSize
                        clen = rem == 0 ? chunkSize : rem
                    } else {
                        clen = chunkSize
                    }
                    let chunk = feat[0..., pos..<(pos + clen)]
                    if clen < chunkSize {
                        paddedChunks.append(
                            MLX.padded(chunk, widths: [IntOrPair((0, 0)), IntOrPair((0, chunkSize - clen))])
                        )
                    } else {
                        paddedChunks.append(chunk)
                    }
                    chunkLengths.append(clen)
                    pos += clen
                }
            }

            let featureLensAfterCNN = chunkLengths.map(qwen3FeatureLengthAfterConvStem)
            let convBatchSize = 128
            var hiddenChunks: [MLXArray] = []
            hiddenChunks.reserveCapacity(paddedChunks.count)
            var chunkIdx = 0

            for batchStart in stride(from: 0, to: paddedChunks.count, by: convBatchSize) {
                let batchEnd = min(batchStart + convBatchSize, paddedChunks.count)
                let batchSlice = Array(paddedChunks[batchStart..<batchEnd])
                let batchLen = batchSlice.count

                var x = MLX.stacked(batchSlice, axis: 0).expandedDimensions(axis: -1)
                x = gelu(conv2d1(x))
                x = gelu(conv2d2(x))
                x = gelu(conv2d3(x))

                let f = x.dim(1)
                let t = x.dim(2)
                let c = x.dim(3)
                x = x.transposed(0, 2, 3, 1).reshaped(batchLen, t, c * f)
                x = convOut(x)
                x = x + positionalEmbedding(x.dim(1)).expandedDimensions(axis: 0)
                eval(x)

                for i in 0..<batchLen {
                    let validLen = featureLensAfterCNN[chunkIdx]
                    hiddenChunks.append(x[i, 0..<validLen])
                    chunkIdx += 1
                }
            }

            // Reassemble per-window sequences and batch by sequence length.
            var windowsByLen: [Int: [(uncachedPos: Int, data: MLXArray)]] = [:]
            var chunkOffset = 0
            for (uPos, chunkCount) in chunkCountsPerWindow.enumerated() {
                let slice = Array(hiddenChunks[chunkOffset..<(chunkOffset + chunkCount)])
                chunkOffset += chunkCount
                let winSeq = slice.count == 1 ? slice[0] : MLX.concatenated(slice, axis: 0)
                windowsByLen[winSeq.dim(0), default: []].append((uPos, winSeq))
            }

            let encoderBatchSize = 256
            for (_, group) in windowsByLen {
                for bStart in stride(from: 0, to: group.count, by: encoderBatchSize) {
                    let bEnd = min(bStart + encoderBatchSize, group.count)
                    let items = Array(group[bStart..<bEnd])
                    var batch = MLX.stacked(items.map(\.data), axis: 0)
                    for layer in layers {
                        batch = layer(batch)
                    }
                    batch = lnPost(batch)
                    batch = gelu(proj1(batch))
                    batch = proj2(batch)
                    eval(batch)

                    for (j, item) in items.enumerated() {
                        let winInfo = uncachedWindows[item.uncachedPos]
                        let projected = batch[j]
                        outputByWindow[winInfo.index] = projected
                        if winInfo.isFull, let fp = winInfo.fingerprint {
                            windowCache?.store(projected, forWindowIndex: winInfo.index, fingerprint: fp)
                        }
                    }
                }
            }
        }

        let ordered = outputByWindow.compactMap { $0 }
        let combined = ordered.count == 1 ? ordered[0] : MLX.concatenated(ordered, axis: 0)
        return (combined, cacheHits)
    }
}

// MARK: - Qwen3 Text Decoder

private final class Qwen3ASRTextAttention: Module {
    let numHeads: Int
    let numKvHeads: Int
    let headDim: Int
    let scale: Float

    @ModuleInfo(key: "q_proj") var qProj: Linear
    @ModuleInfo(key: "k_proj") var kProj: Linear
    @ModuleInfo(key: "v_proj") var vProj: Linear
    @ModuleInfo(key: "o_proj") var oProj: Linear
    @ModuleInfo(key: "q_norm") var qNorm: RMSNorm
    @ModuleInfo(key: "k_norm") var kNorm: RMSNorm

    let rope: RoPE

    init(_ config: Qwen3TextConfig) {
        numHeads = config.numAttentionHeads
        numKvHeads = config.numKeyValueHeads
        headDim = config.headDim
        scale = pow(Float(config.headDim), -0.5)

        _qProj.wrappedValue = Linear(config.hiddenSize, numHeads * headDim, bias: false)
        _kProj.wrappedValue = Linear(config.hiddenSize, numKvHeads * headDim, bias: false)
        _vProj.wrappedValue = Linear(config.hiddenSize, numKvHeads * headDim, bias: false)
        _oProj.wrappedValue = Linear(numHeads * headDim, config.hiddenSize, bias: false)
        _qNorm.wrappedValue = RMSNorm(dimensions: headDim, eps: config.rmsNormEps)
        _kNorm.wrappedValue = RMSNorm(dimensions: headDim, eps: config.rmsNormEps)
        rope = RoPE(dimensions: headDim, traditional: false, base: config.ropeTheta)
    }

    func callAsFunction(
        _ hiddenStates: MLXArray,
        mask: MLXFast.ScaledDotProductAttentionMaskMode,
        cache: KVCache?
    ) -> MLXArray {
        let batch = hiddenStates.dim(0)
        let seqLen = hiddenStates.dim(1)

        var queries = qNorm(qProj(hiddenStates).reshaped(batch, seqLen, numHeads, headDim))
            .transposed(0, 2, 1, 3)
        var keys = kNorm(kProj(hiddenStates).reshaped(batch, seqLen, numKvHeads, headDim))
            .transposed(0, 2, 1, 3)
        let values = vProj(hiddenStates)
            .reshaped(batch, seqLen, numKvHeads, headDim)
            .transposed(0, 2, 1, 3)

        if let cache {
            queries = rope(queries, offset: cache.offset)
            keys = rope(keys, offset: cache.offset)
        } else {
            queries = rope(queries)
            keys = rope(keys)
        }

        let output = attentionWithCacheUpdate(
            queries: queries,
            keys: keys,
            values: values,
            cache: cache,
            scale: scale,
            mask: mask
        ).transposed(0, 2, 1, 3).reshaped(batch, seqLen, -1)

        return oProj(output)
    }
}

private final class Qwen3ASRTextMLP: Module {
    @ModuleInfo(key: "gate_proj") var gateProj: Linear
    @ModuleInfo(key: "up_proj") var upProj: Linear
    @ModuleInfo(key: "down_proj") var downProj: Linear

    init(_ config: Qwen3TextConfig) {
        _gateProj.wrappedValue = Linear(config.hiddenSize, config.intermediateSize, bias: false)
        _upProj.wrappedValue = Linear(config.hiddenSize, config.intermediateSize, bias: false)
        _downProj.wrappedValue = Linear(config.intermediateSize, config.hiddenSize, bias: false)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        downProj(silu(gateProj(x)) * upProj(x))
    }
}

private final class Qwen3ASRTextDecoderLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttn: Qwen3ASRTextAttention
    @ModuleInfo(key: "mlp") var mlp: Qwen3ASRTextMLP
    @ModuleInfo(key: "input_layernorm") var inputLayernorm: RMSNorm
    @ModuleInfo(key: "post_attention_layernorm") var postAttentionLayernorm: RMSNorm

    init(_ config: Qwen3TextConfig) {
        _selfAttn.wrappedValue = Qwen3ASRTextAttention(config)
        _mlp.wrappedValue = Qwen3ASRTextMLP(config)
        _inputLayernorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        _postAttentionLayernorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
    }

    func callAsFunction(
        _ hiddenStates: MLXArray,
        mask: MLXFast.ScaledDotProductAttentionMaskMode,
        cache: KVCache?
    ) -> MLXArray {
        let h = hiddenStates + selfAttn(inputLayernorm(hiddenStates), mask: mask, cache: cache)
        return h + mlp(postAttentionLayernorm(h))
    }
}

private final class Qwen3ASRTextModel: Module {
    @ModuleInfo(key: "embed_tokens") var embedTokens: Embedding
    @ModuleInfo(key: "layers") var layers: [Qwen3ASRTextDecoderLayer]
    @ModuleInfo(key: "norm") var norm: RMSNorm

    init(_ config: Qwen3TextConfig) {
        _embedTokens.wrappedValue = Embedding(
            embeddingCount: config.vocabSize,
            dimensions: config.hiddenSize
        )
        _layers.wrappedValue = (0..<config.numHiddenLayers).map { _ in
            Qwen3ASRTextDecoderLayer(config)
        }
        _norm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
    }

    func callAsFunction(
        inputIds: MLXArray? = nil,
        inputsEmbeds: MLXArray? = nil,
        cache: [KVCache]? = nil
    ) -> MLXArray {
        forwardWithAux(
            inputIds: inputIds,
            inputsEmbeds: inputsEmbeds,
            cache: cache,
            auxLayerIDs: nil
        ).hidden
    }

    /// Runs the text decoder stack and optionally captures hidden states entering the specified
    /// `auxLayerIDs` (in the exact order listed in `auxLayerIDs`), as required by DFlash.
    func forwardWithAux(
        inputIds: MLXArray? = nil,
        inputsEmbeds: MLXArray? = nil,
        cache: [KVCache]? = nil,
        auxLayerIDs: [Int]? = nil
    ) -> (hidden: MLXArray, auxHiddenStates: [MLXArray]) {
        var h: MLXArray
        if let embeds = inputsEmbeds {
            h = embeds
        } else if let ids = inputIds {
            h = embedTokens(ids)
        } else {
            fatalError("Qwen3ASRTextModel requires inputIds or inputsEmbeds")
        }

        let mask = createAttentionMask(h: h, cache: cache?.first)
        guard let auxLayerIDs, !auxLayerIDs.isEmpty else {
            for (i, layer) in layers.enumerated() {
                h = layer(h, mask: mask, cache: cache?[i])
            }
            return (norm(h), [])
        }

        let auxSet = Set(auxLayerIDs)
        var capturedByLayer: [Int: MLXArray] = [:]
        capturedByLayer.reserveCapacity(auxSet.count)
        for (i, layer) in layers.enumerated() {
            if auxSet.contains(i) {
                capturedByLayer[i] = h
            }
            h = layer(h, mask: mask, cache: cache?[i])
        }
        let orderedAux = auxLayerIDs.compactMap { capturedByLayer[$0] }
        return (norm(h), orderedAux)
    }
}

// MARK: - Dictionary Echo Filter (Voxt-inspired hallucination guard)

enum Qwen3ASREchoFilter {
    private static let trailingSeparators = CharacterSet.whitespacesAndNewlines.union(
        CharacterSet(charactersIn: "，,。.!！?？;；:：、·-—/()（）[]【】\"'“”‘’")
    )

    /// Strips hallucinated trailing hotword echoes that LLM-based ASR models occasionally emit
    /// during trailing silence or low-energy pauses.
    ///
    /// Rules:
    /// - Only removes terms that appear in `hotwords`.
    /// - Preserves legitimate utterances where a single hotword naturally closes a spoken sentence
    ///   (e.g. "我们用 Douvo。") unless the entire transcript consists solely of hotwords on
    ///   very low-energy/short audio, OR two or more hotwords are chained at the end separated
    ///   only by punctuation/whitespace (e.g. "今天开会。Douvo，Qwen3-ASR。" or "今天开会。Douvo。Qwen3-ASR。").
    static func filter(
        text: String,
        hotwords: [String],
        hasWeakTrailingAudio: Bool = false
    ) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !hotwords.isEmpty else { return trimmed }

        let normalizedHotwords = hotwords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .sorted { $0.count > $1.count }
        guard !normalizedHotwords.isEmpty else { return trimmed }

        var remaining = trimmed
        var strippedTerms: [String] = []
        var boundaryBeforeFirstStrip = trimmed.endIndex

        while true {
            let withoutTrailingPunct = trimTrailing(remaining, in: trailingSeparators)
            guard !withoutTrailingPunct.isEmpty else { break }

            guard let matched = matchTrailingHotword(in: withoutTrailingPunct, hotwords: normalizedHotwords) else {
                break
            }

            let prefixBeforeMatch = String(withoutTrailingPunct[..<matched.range.lowerBound])
            let trimmedPrefix = trimTrailing(prefixBeforeMatch, in: .whitespacesAndNewlines)

            // Check that the hotword is cleanly bounded before it (start of string or punctuation/whitespace).
            if !trimmedPrefix.isEmpty, let lastScalar = trimmedPrefix.unicodeScalars.last {
                let separatedByPunctOrSpace = trailingSeparators.contains(lastScalar)
                    || prefixBeforeMatch.unicodeScalars.last.map({ CharacterSet.whitespacesAndNewlines.contains($0) }) == true
                if !separatedByPunctOrSpace {
                    break
                }
            }

            strippedTerms.append(matched.term)
            if strippedTerms.count == 1 {
                boundaryBeforeFirstStrip = matched.range.lowerBound
            }
            remaining = trimmedPrefix
        }

        guard !strippedTerms.isEmpty else { return trimmed }

        let cleanedPrefix = trimTrailing(remaining, in: .whitespacesAndNewlines)

        // Case 1: Entire transcript is just repeated/chained hotwords (>= 2 terms), or a single
        // echoed hotword on weak/silent audio.
        if cleanedPrefix.isEmpty {
            if strippedTerms.count >= 2 || hasWeakTrailingAudio {
                return ""
            }
            return trimmed
        }

        // Case 2: 2+ hotwords echoed at the tail separated by punctuation/spaces (classic Qwen3-ASR echo).
        if strippedTerms.count >= 2 {
            return cleanedPrefix
        }

        // Case 3: Single trailing hotword after sentence-ending punctuation when trailing audio is weak.
        if hasWeakTrailingAudio,
           let lastChar = cleanedPrefix.last,
           "。.!！?？\n".contains(lastChar),
           boundaryBeforeFirstStrip > trimmed.startIndex {
            return cleanedPrefix
        }

        return trimmed
    }

    private static func trimTrailing(_ string: String, in set: CharacterSet) -> String {
        var end = string.endIndex
        while end > string.startIndex {
            let prev = string.index(before: end)
            let scalars = string[prev].unicodeScalars
            if scalars.allSatisfy({ set.contains($0) }) {
                end = prev
            } else {
                break
            }
        }
        return String(string[..<end])
    }

    private static func matchTrailingHotword(
        in text: String,
        hotwords: [String]
    ) -> (term: String, range: Range<String.Index>)? {
        let lowerText = text.lowercased()
        for term in hotwords {
            let lowerTerm = term.lowercased()
            guard lowerText.hasSuffix(lowerTerm) else { continue }
            guard let range = text.range(of: term, options: [.backwards, .caseInsensitive]) else {
                continue
            }
            guard range.upperBound == text.endIndex else { continue }
            // Ensure Latin words don't match mid-word (e.g., "pre" matching end of "compare").
            if let firstScalar = term.unicodeScalars.first, firstScalar.isASCII,
               range.lowerBound > text.startIndex {
                let beforeIdx = text.index(before: range.lowerBound)
                if let prevScalar = text[beforeIdx].unicodeScalars.last,
                   CharacterSet.alphanumerics.contains(prevScalar) {
                    continue
                }
            }
            return (term, range)
        }
        return nil
    }
}

// MARK: - Qwen3ASRModel

struct Qwen3ASRTranscriptionOutput: Sendable, Equatable {
    let text: String
    let language: String?
    let promptTokens: Int
    let generationTokens: Int
    let durationMilliseconds: Int
    let usedTwoPass: Bool
    let recalledHotwords: [String]
    let cachedWindowHits: Int
    let speculativeVerifyRounds: Int
    let speculativeMeanAcceptedTokens: Double?
    let audioEncodeMilliseconds: Int
    let decodeMilliseconds: Int

    init(
        text: String,
        language: String?,
        promptTokens: Int,
        generationTokens: Int,
        durationMilliseconds: Int,
        usedTwoPass: Bool = false,
        recalledHotwords: [String] = [],
        cachedWindowHits: Int = 0,
        speculativeVerifyRounds: Int = 0,
        speculativeMeanAcceptedTokens: Double? = nil,
        audioEncodeMilliseconds: Int = 0,
        decodeMilliseconds: Int = 0
    ) {
        self.text = text
        self.language = language
        self.promptTokens = promptTokens
        self.generationTokens = generationTokens
        self.durationMilliseconds = durationMilliseconds
        self.usedTwoPass = usedTwoPass
        self.recalledHotwords = recalledHotwords
        self.cachedWindowHits = cachedWindowHits
        self.speculativeVerifyRounds = speculativeVerifyRounds
        self.speculativeMeanAcceptedTokens = speculativeMeanAcceptedTokens
        self.audioEncodeMilliseconds = audioEncodeMilliseconds
        self.decodeMilliseconds = decodeMilliseconds
    }
}

final class Qwen3ASRModel: Module, @unchecked Sendable {
    static let sampleRate = 16_000
    private static let eosTokenIDs: Set<Int> = [151645, 151643]

    private static let languageAliases: [String: String] = [
        "zh": "Chinese",
        "zh-cn": "Chinese",
        "chinese": "Chinese",
        "mandarin": "Chinese",
        "yue": "Cantonese",
        "cantonese": "Cantonese",
        "en": "English",
        "en-us": "English",
        "english": "English",
        "ja": "Japanese",
        "japanese": "Japanese",
        "ko": "Korean",
        "korean": "Korean",
        "de": "German",
        "fr": "French",
        "es": "Spanish",
        "ru": "Russian"
    ]

    let config: Qwen3ASRConfiguration
    private let frontend: Qwen3ASRAudioFrontend

    @ModuleInfo(key: "audio_tower") private var audioTower: Qwen3ASRAudioEncoder
    @ModuleInfo(key: "model") private var model: Qwen3ASRTextModel
    @ModuleInfo(key: "lm_head") private var lmHead: Linear?

    private var tokenizer: (any Tokenizers.Tokenizer)?
    private var dflashDraftModel: Qwen3ASRDFlashDraftModel?

    var hasDFlashDraftModel: Bool {
        dflashDraftModel != nil
    }

    func attachDFlashDraftModel(_ draftModel: Qwen3ASRDFlashDraftModel?) throws {
        if let draftModel {
            try draftModel.config.validateCompatibility(with: config.textConfig)
        }
        self.dflashDraftModel = draftModel
    }

    init(_ config: Qwen3ASRConfiguration) {
        self.config = config
        self.frontend = Qwen3ASRAudioFrontend(nMels: config.audioConfig.numMelBins)
        _audioTower.wrappedValue = Qwen3ASRAudioEncoder(config.audioConfig)
        _model.wrappedValue = Qwen3ASRTextModel(config.textConfig)
        if config.textConfig.tieWordEmbeddings {
            _lmHead.wrappedValue = nil
        } else {
            _lmHead.wrappedValue = Linear(
                config.textConfig.hiddenSize,
                config.textConfig.vocabSize,
                bias: false
            )
        }
    }

    // MARK: - Static Helpers

    static func recommendedMaxTokens(forAudioDurationSeconds duration: Double) -> Int {
        guard duration.isFinite, duration > 0 else { return 64 }
        // ~16 tokens/sec leaves ~3-4x headroom for fast Chinese/English speech while capping hallucinations.
        let estimated = Int(ceil(duration * 16.0)) + 48
        return max(48, min(1024, estimated))
    }

    static func buildSystemContext(
        hotwords: [String],
        previousTranscript: String = "",
        maxHotwords: Int = 80,
        maxCharacters: Int = 900
    ) -> String {
        var sections: [String] = []

        var keptWords: [String] = []
        var usedChars = 0
        for rawWord in hotwords {
            let word = rawWord.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !word.isEmpty else { continue }
            if keptWords.count >= maxHotwords { break }
            let extra = word.count + (keptWords.isEmpty ? 0 : 2)
            if usedChars + extra > maxCharacters { break }
            keptWords.append(word)
            usedChars += extra
        }

        if !keptWords.isEmpty {
            sections.append(keptWords.joined(separator: ", "))
        }

        let trimmedPrev = previousTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrev.isEmpty {
            let tail = trimmedPrev.count > 160
                ? String(trimmedPrev.suffix(160))
                : trimmedPrev
            sections.append(tail)
        }

        return sections.joined(separator: "\n")
    }

    static func buildPromptText(
        numAudioTokens: Int,
        context: String = "",
        language: String? = nil,
        supportLanguages: [String] = []
    ) -> String {
        let assistantPrefix: String
        if let langName = normalizeLanguageName(language, supported: supportLanguages) {
            assistantPrefix = "language \(langName)<asr_text>"
        } else {
            assistantPrefix = ""
        }

        return "<|im_start|>system\n\(context)<|im_end|>\n"
            + "<|im_start|>user\n<|audio_start|>"
            + String(repeating: "<|audio_pad|>", count: max(1, numAudioTokens))
            + "<|audio_end|><|im_end|>\n"
            + "<|im_start|>assistant\n"
            + assistantPrefix
    }

    static func normalizeLanguageName(_ language: String?, supported: [String] = []) -> String? {
        guard let raw = language?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else {
            return nil
        }
        let lower = raw.lowercased().replacingOccurrences(of: "_", with: "-")
        let supportedMap = Dictionary(uniqueKeysWithValues: supported.map { ($0.lowercased(), $0) })
        if let exact = supportedMap[lower] {
            return exact
        }
        if let alias = languageAliases[lower] {
            if supportedMap.isEmpty { return alias }
            return supportedMap[alias.lowercased()] ?? alias
        }
        return raw
    }

    static func parseGeneratedText(
        _ decodedText: String,
        forcedLanguage: String? = nil,
        supportLanguages: [String] = []
    ) -> (language: String?, text: String) {
        let trimmed = decodedText.trimmingCharacters(in: .whitespacesAndNewlines)
        if let forced = normalizeLanguageName(forcedLanguage, supported: supportLanguages) {
            return (forced, trimmed)
        }

        let prefix = "language "
        let marker = "<asr_text>"
        if trimmed.hasPrefix(prefix), let markerRange = trimmed.range(of: marker) {
            let langStart = trimmed.index(trimmed.startIndex, offsetBy: prefix.count)
            let rawLang = String(trimmed[langStart..<markerRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let transcript = String(trimmed[markerRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let normalizedLang = normalizeLanguageName(rawLang, supported: supportLanguages)
            return (normalizedLang, transcript)
        }

        // Handle rare cases where <asr_text> appears without leading "language ".
        if let markerRange = trimmed.range(of: marker) {
            let transcript = String(trimmed[markerRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return (nil, transcript)
        }

        return (nil, trimmed)
    }

    static func sanitizedWeightKey(_ key: String, skipLmHead: Bool = true) -> String? {
        var newKey = key
        if newKey.hasPrefix("thinker.") {
            newKey = String(newKey.dropFirst("thinker.".count))
        }
        if skipLmHead && newKey == "lm_head.weight" {
            return nil
        }
        return newKey
    }

    static func shouldTransposeConv2dWeight(
        sanitizedKey: String,
        hasThinkerPrefix: Bool,
        ndim: Int
    ) -> Bool {
        hasThinkerPrefix && sanitizedKey.contains("conv2d") && sanitizedKey.contains("weight") && ndim == 4
    }

    static func sanitize(weights: [String: MLXArray], skipLmHead: Bool = true) -> [String: MLXArray] {
        var sanitized: [String: MLXArray] = [:]
        sanitized.reserveCapacity(weights.count)
        let hasThinkerPrefix = weights.keys.contains { $0.hasPrefix("thinker.") }

        for (key, var value) in weights {
            guard let newKey = sanitizedWeightKey(key, skipLmHead: skipLmHead) else {
                continue
            }
            // PyTorch Conv2d weights are OIHW; MLX expects OHWI.
            if shouldTransposeConv2dWeight(sanitizedKey: newKey, hasThinkerPrefix: hasThinkerPrefix, ndim: value.ndim) {
                value = value.transposed(0, 2, 3, 1)
            }
            sanitized[newKey] = value
        }
        return sanitized
    }

    /// Generates `tokenizer.json` from `vocab.json` + `merges.txt` + `tokenizer_config.json`
    /// because upstream Qwen3-ASR checkpoints omit `tokenizer.json`.
    static func ensureTokenizerDirectory(for modelDir: URL) throws -> URL {
        let tokenizerJSONURL = modelDir.appendingPathComponent("tokenizer.json")
        if FileManager.default.fileExists(atPath: tokenizerJSONURL.path) {
            return modelDir
        }

        let vocabURL = modelDir.appendingPathComponent("vocab.json")
        let mergesURL = modelDir.appendingPathComponent("merges.txt")
        let tokenizerConfigURL = modelDir.appendingPathComponent("tokenizer_config.json")
        guard FileManager.default.fileExists(atPath: vocabURL.path),
              FileManager.default.fileExists(atPath: mergesURL.path) else {
            return modelDir
        }

        let tokenizerJSON = try buildTokenizerJSON(
            vocabURL: vocabURL,
            mergesURL: mergesURL,
            tokenizerConfigURL: tokenizerConfigURL
        )

        do {
            try tokenizerJSON.write(to: tokenizerJSONURL, atomically: true, encoding: .utf8)
            return modelDir
        } catch {
            // Fallback to a writable cache folder if modelDir is read-only.
            let fallbackDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("douvo-qwen3-asr-tokenizer", isDirectory: true)
                .appendingPathComponent(modelDir.lastPathComponent, isDirectory: true)
            try FileManager.default.createDirectory(at: fallbackDir, withIntermediateDirectories: true)
            try tokenizerJSON.write(
                to: fallbackDir.appendingPathComponent("tokenizer.json"),
                atomically: true,
                encoding: .utf8
            )
            if FileManager.default.fileExists(atPath: tokenizerConfigURL.path) {
                let targetConfig = fallbackDir.appendingPathComponent("tokenizer_config.json")
                try? FileManager.default.removeItem(at: targetConfig)
                try FileManager.default.copyItem(at: tokenizerConfigURL, to: targetConfig)
            }
            return fallbackDir
        }
    }

    static func buildTokenizerJSON(
        vocabURL: URL,
        mergesURL: URL,
        tokenizerConfigURL: URL
    ) throws -> String {
        let vocabData = try Data(contentsOf: vocabURL)
        let mergesText = try String(contentsOf: mergesURL, encoding: .utf8)
        let mergeLines = mergesText
            .components(separatedBy: .newlines)
            .filter { !$0.hasPrefix("#") && !$0.isEmpty }

        let mergesJSON = mergeLines.map { line -> String in
            let escaped = line
                .replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "\"", with: "\\\"")
            return "\"\(escaped)\""
        }.joined(separator: ",")

        var addedTokensJSON = "[]"
        if FileManager.default.fileExists(atPath: tokenizerConfigURL.path) {
            let configData = try Data(contentsOf: tokenizerConfigURL)
            if let configDict = try JSONSerialization.jsonObject(with: configData) as? [String: Any],
               let addedTokensDecoder = configDict["added_tokens_decoder"] as? [String: Any] {
                var tokens: [(Int, [String: Any])] = []
                for (idStr, value) in addedTokensDecoder {
                    if let id = Int(idStr), let tokenDict = value as? [String: Any] {
                        let entry: [String: Any] = [
                            "id": id,
                            "content": tokenDict["content"] ?? "",
                            "single_word": tokenDict["single_word"] ?? false,
                            "lstrip": tokenDict["lstrip"] ?? false,
                            "rstrip": tokenDict["rstrip"] ?? false,
                            "normalized": tokenDict["normalized"] ?? false,
                            "special": tokenDict["special"] ?? false
                        ]
                        tokens.append((id, entry))
                    }
                }
                tokens.sort { $0.0 < $1.0 }
                let tokenData = try JSONSerialization.data(withJSONObject: tokens.map(\.1))
                addedTokensJSON = String(data: tokenData, encoding: .utf8) ?? "[]"
            }
        }

        let preTokenizerPattern = "(?i:'s|'t|'re|'ve|'m|'ll|'d)|[^\\r\\n\\p{L}\\p{N}]?\\p{L}+|\\p{N}{1,3}| ?[^\\s\\p{L}\\p{N}]+[\\r\\n]*|\\s*[\\r\\n]+|\\s+(?!\\S)|\\s+"
        let escapedPattern = preTokenizerPattern
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        let vocabString = String(data: vocabData, encoding: .utf8) ?? "{}"

        return """
        {
          "version": "1.0",
          "truncation": null,
          "padding": null,
          "added_tokens": \(addedTokensJSON),
          "normalizer": {"type": "NFC"},
          "pre_tokenizer": {
            "type": "Sequence",
            "pretokenizers": [
              {
                "type": "Split",
                "pattern": {"Regex": "\(escapedPattern)"},
                "behavior": "Isolated",
                "invert": false
              },
              {
                "type": "ByteLevel",
                "add_prefix_space": false,
                "trim_offsets": true,
                "use_regex": false
              }
            ]
          },
          "post_processor": null,
          "decoder": {
            "type": "ByteLevel",
            "add_prefix_space": true,
            "trim_offsets": true,
            "use_regex": true
          },
          "model": {
            "type": "BPE",
            "dropout": null,
            "unk_token": null,
            "continuing_subword_prefix": "",
            "end_of_word_suffix": "",
            "fuse_unk": false,
            "byte_fallback": false,
            "vocab": \(vocabString),
            "merges": [\(mergesJSON)]
          }
        }
        """
    }

    // MARK: - Loading

    static func load(from modelDir: URL) async throws -> Qwen3ASRModel {
        let configURL = modelDir.appendingPathComponent("config.json")
        let configData = try Data(contentsOf: configURL)
        let config = try JSONDecoder().decode(Qwen3ASRConfiguration.self, from: configData)

        let model = Qwen3ASRModel(config)
        let tokenizerDir = try ensureTokenizerDirectory(for: modelDir)
        model.tokenizer = try await AutoTokenizer.from(modelFolder: tokenizerDir)

        let files = try FileManager.default.contentsOfDirectory(
            at: modelDir,
            includingPropertiesForKeys: nil
        )
        let safetensorFiles = files
            .filter { $0.pathExtension == "safetensors" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !safetensorFiles.isEmpty else {
            throw NSError(
                domain: "Douvo.LocalASR",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "No .safetensors weights found in \(modelDir.path)"]
            )
        }

        var weights: [String: MLXArray] = [:]
        for file in safetensorFiles {
            let loaded = try MLX.loadArrays(url: file)
            weights.merge(loaded) { _, new in new }
        }

        let sanitized = sanitize(weights: weights, skipLmHead: config.textConfig.tieWordEmbeddings)
        if let quant = config.quantization {
            quantize(model: model) { path, _ in
                if path.hasPrefix("audio_tower") {
                    return nil
                }
                if sanitized["\(path).scales"] != nil {
                    return (quant.groupSize, quant.bits, .affine)
                }
                return nil
            }
        }

        try model.update(parameters: ModuleParameters.unflattened(sanitized), verify: .all)
        eval(model)
        return model
    }

    // MARK: - Inference

    private func decodeStep(
        inputIds: MLXArray,
        inputEmbeddings: MLXArray? = nil,
        cache: [KVCache]
    ) -> MLXArray {
        let hidden = model(
            inputIds: inputEmbeddings == nil ? inputIds : nil,
            inputsEmbeds: inputEmbeddings,
            cache: cache
        )
        if let lmHead {
            return lmHead(hidden)
        }
        return model.embedTokens.asLinear(hidden)
    }

    private func decodeStepWithAux(
        inputIds: MLXArray,
        inputEmbeddings: MLXArray? = nil,
        cache: [KVCache],
        auxLayerIDs: [Int]
    ) -> (logits: MLXArray, auxHiddenStates: [MLXArray]) {
        let result = model.forwardWithAux(
            inputIds: inputEmbeddings == nil ? inputIds : nil,
            inputsEmbeds: inputEmbeddings,
            cache: cache,
            auxLayerIDs: auxLayerIDs
        )
        let logits: MLXArray
        if let lmHead {
            logits = lmHead(result.hidden)
        } else {
            logits = model.embedTokens.asLinear(result.hidden)
        }
        return (logits, result.auxHiddenStates)
    }

    private func mergeAudioFeatures(
        inputsEmbeds: MLXArray,
        audioFeatures: MLXArray,
        inputIds: MLXArray
    ) -> MLXArray {
        let batchSize = inputsEmbeds.dim(0)
        let seqLen = inputsEmbeds.dim(1)
        let hiddenDim = inputsEmbeds.dim(2)

        let idValues = inputIds.reshaped(-1).asArray(Int32.self)
        let audioToken = Int32(config.audioTokenID)
        guard let firstPos = idValues.firstIndex(of: audioToken) else {
            return inputsEmbeds
        }

        var tokenCount = 0
        var idx = firstPos
        while idx < idValues.count && idValues[idx] == audioToken {
            tokenCount += 1
            idx += 1
        }

        let replaceCount = min(tokenCount, audioFeatures.dim(0))
        guard replaceCount > 0 else { return inputsEmbeds }

        let flatEmbeds = inputsEmbeds.reshaped(-1, hiddenDim)
        let totalLen = flatEmbeds.dim(0)
        let endPos = firstPos + replaceCount

        var parts: [MLXArray] = []
        if firstPos > 0 {
            parts.append(flatEmbeds[0..<firstPos])
        }
        parts.append(audioFeatures[0..<replaceCount])
        if endPos < totalLen {
            parts.append(flatEmbeds[endPos..<totalLen])
        }
        return MLX.concatenated(parts, axis: 0).reshaped(batchSize, seqLen, hiddenDim)
    }

    /// Splits audio exceeding `maxChunkSeconds` (default 25s, safely under Qwen3-ASR's 30s
    /// `max_source_positions = 1500` envelope) at lowest-energy valleys within ±`searchExpandSeconds`.
    static func splitLongAudio(
        _ samples: [Float],
        maxChunkSeconds: Double = 25.0,
        searchExpandSeconds: Double = 4.0
    ) -> [[Float]] {
        let maxChunkSamples = max(sampleRate * 5, Int(maxChunkSeconds * Double(sampleRate)))
        guard samples.count > maxChunkSamples else {
            return samples.isEmpty ? [] : [samples]
        }

        let searchSamples = Int(searchExpandSeconds * Double(sampleRate))
        var chunks: [[Float]] = []
        var start = 0
        while start < samples.count {
            let targetEnd = min(start + maxChunkSamples, samples.count)
            if targetEnd >= samples.count {
                chunks.append(Array(samples[start..<samples.count]))
                break
            }
            let minCut = max(start + sampleRate * 2, targetEnd - searchSamples)
            let maxCut = min(samples.count, targetEnd + searchSamples)
            let cut = LocalASRAudioSegmenter.findLowEnergyCutIndex(
                in: samples,
                minCut: minCut,
                maxCut: maxCut,
                windowMs: 120
            )
            let safeCut = max(start + sampleRate, min(cut, samples.count))
            chunks.append(Array(samples[start..<safeCut]))
            start = safeCut
        }
        return chunks
    }

    func transcribe(
        samples: [Float],
        hotwords: [String] = [],
        previousTranscript: String = "",
        language: String? = nil,
        maxTokens: Int? = nil,
        repetitionPenalty: Float = 1.05,
        repetitionContextSize: Int = 32,
        hasWeakTrailingAudio: Bool = false,
        windowCache: Qwen3ASRWindowFeatureCache? = nil,
        coldTailRecall: (@Sendable (String) -> [String])? = nil,
        useSpeculativeDecoding: Bool = true,
        shouldCancel: (@Sendable () -> Bool)? = nil
    ) throws -> Qwen3ASRTranscriptionOutput {
        guard tokenizer != nil else {
            throw NSError(
                domain: "Douvo.LocalASR",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Qwen3-ASR tokenizer is not loaded"]
            )
        }
        guard !samples.isEmpty else {
            return Qwen3ASRTranscriptionOutput(
                text: "",
                language: nil,
                promptTokens: 0,
                generationTokens: 0,
                durationMilliseconds: 0
            )
        }

        let chunks = Self.splitLongAudio(samples)
        if chunks.count == 1 {
            return try transcribeSingleChunk(
                samples: chunks[0],
                hotwords: hotwords,
                previousTranscript: previousTranscript,
                language: language,
                maxTokens: maxTokens,
                repetitionPenalty: repetitionPenalty,
                repetitionContextSize: repetitionContextSize,
                hasWeakTrailingAudio: hasWeakTrailingAudio,
                windowCache: windowCache,
                coldTailRecall: coldTailRecall,
                useSpeculativeDecoding: useSpeculativeDecoding,
                shouldCancel: shouldCancel
            )
        }

        let startedAt = ProcessInfo.processInfo.systemUptime
        var runningPrefix = previousTranscript
        var chunkTexts: [String] = []
        var detectedLanguage: String? = language
        var totalPromptTokens = 0
        var totalGenTokens = 0
        var anyTwoPass = false
        var allRecalled: [String] = []
        var totalCacheHits = 0
        var totalVerifyRounds = 0
        var totalSpecTokens = 0
        var totalEncodeMs = 0
        var totalDecodeMs = 0

        for (idx, chunk) in chunks.enumerated() {
            if shouldCancel?() == true || Task.isCancelled {
                throw CancellationError()
            }
            let isLast = idx == chunks.count - 1
            let chunkOut = try transcribeSingleChunk(
                samples: chunk,
                hotwords: hotwords,
                previousTranscript: runningPrefix,
                language: language,
                maxTokens: maxTokens,
                repetitionPenalty: repetitionPenalty,
                repetitionContextSize: repetitionContextSize,
                hasWeakTrailingAudio: isLast ? hasWeakTrailingAudio : false,
                windowCache: nil,
                coldTailRecall: coldTailRecall,
                useSpeculativeDecoding: useSpeculativeDecoding,
                shouldCancel: shouldCancel
            )
            if !chunkOut.text.isEmpty {
                chunkTexts.append(chunkOut.text)
                runningPrefix = LocalASRAudioSegmenter.joinSegments([runningPrefix, chunkOut.text])
            }
            if detectedLanguage == nil {
                detectedLanguage = chunkOut.language
            }
            totalPromptTokens += chunkOut.promptTokens
            totalGenTokens += chunkOut.generationTokens
            anyTwoPass = anyTwoPass || chunkOut.usedTwoPass
            allRecalled.append(contentsOf: chunkOut.recalledHotwords)
            totalCacheHits += chunkOut.cachedWindowHits
            totalEncodeMs += chunkOut.audioEncodeMilliseconds
            totalDecodeMs += chunkOut.decodeMilliseconds
            if chunkOut.speculativeVerifyRounds > 0, let mean = chunkOut.speculativeMeanAcceptedTokens {
                totalVerifyRounds += chunkOut.speculativeVerifyRounds
                totalSpecTokens += Int((mean * Double(chunkOut.speculativeVerifyRounds)).rounded())
            }
        }

        let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
        let meanAccepted: Double? = totalVerifyRounds > 0
            ? Double(totalSpecTokens) / Double(totalVerifyRounds)
            : nil
        return Qwen3ASRTranscriptionOutput(
            text: LocalASRAudioSegmenter.joinSegments(chunkTexts),
            language: detectedLanguage,
            promptTokens: totalPromptTokens,
            generationTokens: totalGenTokens,
            durationMilliseconds: durationMs,
            usedTwoPass: anyTwoPass,
            recalledHotwords: Array(NSOrderedSet(array: allRecalled)) as? [String] ?? allRecalled,
            cachedWindowHits: totalCacheHits,
            speculativeVerifyRounds: totalVerifyRounds,
            speculativeMeanAcceptedTokens: meanAccepted,
            audioEncodeMilliseconds: totalEncodeMs,
            decodeMilliseconds: totalDecodeMs
        )
    }

    private func transcribeSingleChunk(
        samples: [Float],
        hotwords: [String],
        previousTranscript: String,
        language: String?,
        maxTokens: Int?,
        repetitionPenalty: Float,
        repetitionContextSize: Int,
        hasWeakTrailingAudio: Bool,
        windowCache: Qwen3ASRWindowFeatureCache?,
        coldTailRecall: (@Sendable (String) -> [String])?,
        useSpeculativeDecoding: Bool,
        shouldCancel: (@Sendable () -> Bool)?
    ) throws -> Qwen3ASRTranscriptionOutput {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let audioSeconds = Double(samples.count) / Double(Self.sampleRate)
        let effectiveMaxTokens = maxTokens ?? Self.recommendedMaxTokens(forAudioDurationSeconds: audioSeconds)

        // Apply soft limiter before Mel so mic pops/keystrokes don't darken speech under maxVal - 8.0.
        var conditionedSamples = Qwen3ASRAudioFrontend.applySoftLimiter(samples)
        let minSamples = Self.sampleRate / 2
        if conditionedSamples.count < minSamples {
            conditionedSamples.append(contentsOf: repeatElement(Float(0), count: minSamples - conditionedSamples.count))
        }

        // Compute per-8s-window audio fingerprints for Audio Encoder window feature caching.
        let chunkSizeFrames = config.audioConfig.nWindow * 2
        let windowFrames = max(chunkSizeFrames, (config.audioConfig.nWindowInfer / chunkSizeFrames) * chunkSizeFrames)
        let samplesPerWindow = windowFrames * Qwen3ASRAudioFrontend.hopLength // 800 * 160 = 128,000 samples (8.0s)
        var windowFingerprints: [UInt64]? = nil
        if windowCache != nil, conditionedSamples.count >= samplesPerWindow {
            let fullWindowCount = conditionedSamples.count / samplesPerWindow
            var fps: [UInt64] = []
            fps.reserveCapacity(fullWindowCount)
            for w in 0..<fullWindowCount {
                let s0 = w * samplesPerWindow
                let s1 = s0 + samplesPerWindow
                fps.append(Qwen3ASRWindowFeatureCache.fingerprint(for: conditionedSamples[s0..<s1]))
            }
            windowFingerprints = fps
        }

        let audioArray = MLXArray(conditionedSamples)
        let melSpec = frontend.computeLogMelSpectrogram(audioArray) // [numFrames, nMels]
        let numFrames = melSpec.dim(0)
        let inputFeatures = melSpec.transposed(1, 0).expandedDimensions(axis: 0) // [1, nMels, numFrames]
        let numAudioTokens = qwen3ASRFeatureOutputLength(forFrameCount: numFrames)

        if shouldCancel?() == true || Task.isCancelled {
            throw CancellationError()
        }

        // Encode audio ONCE (reusing any cached 8-second leading windows).
        let encodeStartedAt = ProcessInfo.processInfo.systemUptime
        let encoded = audioTower.encode(
            inputFeatures,
            windowFingerprints: windowFingerprints,
            windowCache: windowCache
        )
        let audioFeatures = encoded.features
        eval(audioFeatures)
        let encodeMs = Int((ProcessInfo.processInfo.systemUptime - encodeStartedAt) * 1_000)

        if shouldCancel?() == true || Task.isCancelled {
            throw CancellationError()
        }

        let activeDraft = useSpeculativeDecoding ? dflashDraftModel : nil

        // Pass 1 decode.
        let decodeStartedAt = ProcessInfo.processInfo.systemUptime
        let pass1 = try decodeFromAudioFeatures(
            audioFeatures: audioFeatures,
            numAudioTokens: numAudioTokens,
            hotwords: hotwords,
            previousTranscript: previousTranscript,
            language: language,
            maxTokens: effectiveMaxTokens,
            repetitionPenalty: repetitionPenalty,
            repetitionContextSize: repetitionContextSize,
            hasWeakTrailingAudio: hasWeakTrailingAudio,
            draftModel: activeDraft,
            seedDraftTokens: nil,
            shouldCancel: shouldCancel
        )
        let pass1DecodeMs = Int((ProcessInfo.processInfo.systemUptime - decodeStartedAt) * 1_000)

        // Optional Two-Pass: if full-vocabulary phonetic recall finds cold-tail targets NOT in Pass 1
        // hotwords, reuse the already-computed `audioFeatures` (skipping Mel + Audio Encoder) and
        // run a lightweight focused Text Decoder pass. Pass 1's tokens act as a zero-cost self-speculative
        // draft when DFlash is not active (almost all tokens outside the recalled hotwords match verbatim).
        if let coldTailRecall, !pass1.text.isEmpty {
            let recalled = coldTailRecall(pass1.text)
            if !recalled.isEmpty, shouldCancel?() != true, !Task.isCancelled {
                // Keep Pass 2 context ultra-focused & zero-distractor: only recalled cold-tail targets
                // plus any Pass-1 hotwords that actually appeared in Pass 1 output.
                var focusedHotwords: [String] = []
                var seen = Set<String>()
                for word in recalled {
                    let key = word.lowercased()
                    if seen.insert(key).inserted {
                        focusedHotwords.append(word)
                    }
                }
                let lowerPass1 = pass1.text.lowercased()
                for word in hotwords where focusedHotwords.count < 24 {
                    let key = word.lowercased()
                    if lowerPass1.contains(key), seen.insert(key).inserted {
                        focusedHotwords.append(word)
                    }
                }

                let pass2Start = ProcessInfo.processInfo.systemUptime
                let pass2 = try decodeFromAudioFeatures(
                    audioFeatures: audioFeatures,
                    numAudioTokens: numAudioTokens,
                    hotwords: focusedHotwords,
                    previousTranscript: previousTranscript,
                    language: language,
                    maxTokens: effectiveMaxTokens,
                    repetitionPenalty: repetitionPenalty,
                    repetitionContextSize: repetitionContextSize,
                    hasWeakTrailingAudio: hasWeakTrailingAudio,
                    draftModel: activeDraft,
                    seedDraftTokens: useSpeculativeDecoding ? pass1.generatedTokens : nil,
                    shouldCancel: shouldCancel
                )
                let pass2Ms = Int((ProcessInfo.processInfo.systemUptime - pass2Start) * 1_000)
                let totalDurationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
                AppLog.info("Local ASR two-pass cold-tail redecode recalled=\(recalled.count) pass2Ms=\(pass2Ms) totalMs=\(totalDurationMs) pass2VerifyRounds=\(pass2.verifyRounds)")

                let totalRounds = pass1.verifyRounds + pass2.verifyRounds
                let totalSpecCommitted = pass1.speculativeCommittedTokens + pass2.speculativeCommittedTokens
                let meanAccepted: Double? = totalRounds > 0
                    ? Double(totalSpecCommitted) / Double(totalRounds)
                    : nil

                let chosenText = pass2.text.isEmpty ? pass1.text : pass2.text
                return Qwen3ASRTranscriptionOutput(
                    text: chosenText,
                    language: pass2.language ?? pass1.language,
                    promptTokens: pass1.promptTokens + pass2.promptTokens,
                    generationTokens: pass1.generationTokens + pass2.generationTokens,
                    durationMilliseconds: totalDurationMs,
                    usedTwoPass: true,
                    recalledHotwords: recalled,
                    cachedWindowHits: encoded.cacheHits,
                    speculativeVerifyRounds: totalRounds,
                    speculativeMeanAcceptedTokens: meanAccepted,
                    audioEncodeMilliseconds: encodeMs,
                    decodeMilliseconds: pass1DecodeMs + pass2Ms
                )
            }
        }

        let durationMs = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1_000)
        let meanAccepted: Double? = pass1.verifyRounds > 0
            ? Double(pass1.speculativeCommittedTokens) / Double(pass1.verifyRounds)
            : nil
        return Qwen3ASRTranscriptionOutput(
            text: pass1.text,
            language: pass1.language,
            promptTokens: pass1.promptTokens,
            generationTokens: pass1.generationTokens,
            durationMilliseconds: durationMs,
            usedTwoPass: false,
            recalledHotwords: [],
            cachedWindowHits: encoded.cacheHits,
            speculativeVerifyRounds: pass1.verifyRounds,
            speculativeMeanAcceptedTokens: meanAccepted,
            audioEncodeMilliseconds: encodeMs,
            decodeMilliseconds: pass1DecodeMs
        )
    }

    private struct DecodePassResult {
        let text: String
        let language: String?
        let promptTokens: Int
        let generationTokens: Int
        let generatedTokens: [Int]
        let verifyRounds: Int
        let speculativeCommittedTokens: Int
    }

    /// Selects the greedy next token from a 1D `[vocabSize]` logits slice while applying
    /// `repetitionPenalty` identically to the standard autoregressive loop.
    ///
    /// Fast path: because `repetitionPenalty > 1.0` strictly decreases (never increases) the logits
    /// of recent tokens, if the unpenalized `argMax` is not in `recentTokens`, it is mathematically
    /// guaranteed to remain the penalized `argMax` without modifying the logits vector.
    private static func selectGreedyToken(
        logitsRow: MLXArray,
        unpenalizedArgMax: Int,
        recentTokens: ArraySlice<Int>,
        applyRepPenalty: Bool,
        penaltyArray: MLXArray
    ) -> Int {
        guard applyRepPenalty, !recentTokens.isEmpty else {
            return unpenalizedArgMax
        }
        if !recentTokens.contains(unpenalizedArgMax) {
            return unpenalizedArgMax
        }
        let uniqueRecent = Array(Set(recentTokens)).map { Int32($0) }
        let recentArr = MLXArray(uniqueRecent)
        let row = logitsRow.expandedDimensions(axis: 0) // [1, vocab]
        let recentLogits = row[0..., recentArr]
        let penalized = MLX.where(
            recentLogits .> 0,
            recentLogits / penaltyArray,
            recentLogits * penaltyArray
        )
        row[0..., recentArr] = penalized
        return row.argMax(axis: -1).item(Int.self)
    }

    private static func hasHitRepetitionBackstop(_ generatedTokens: [Int]) -> Bool {
        guard generatedTokens.count >= 24 else { return false }
        return Set(generatedTokens.suffix(24)).count <= 3
    }

    /// Aligns a cursor into Pass 1's token sequence and proposes up to `blockWidth` follow-up
    /// tokens for zero-cost self-speculative Pass-2 verification.
    static func proposeSelfSpeculativeTokens(
        anchorToken: Int,
        seedTokens: [Int],
        cursor: inout Int,
        maxLookahead: Int = 8,
        blockWidth: Int = 8
    ) -> [Int] {
        guard !seedTokens.isEmpty, cursor < seedTokens.count else { return [] }
        let searchEnd = min(seedTokens.count, cursor + maxLookahead)
        for idx in cursor..<searchEnd {
            if seedTokens[idx] == anchorToken {
                let draftStart = idx + 1
                cursor = draftStart
                guard draftStart < seedTokens.count else { return [] }
                let draftEnd = min(seedTokens.count, draftStart + blockWidth)
                return Array(seedTokens[draftStart..<draftEnd])
            }
        }
        return []
    }

    private func decodeFromAudioFeatures(
        audioFeatures: MLXArray,
        numAudioTokens: Int,
        hotwords: [String],
        previousTranscript: String,
        language: String?,
        maxTokens: Int,
        repetitionPenalty: Float,
        repetitionContextSize: Int,
        hasWeakTrailingAudio: Bool,
        draftModel: Qwen3ASRDFlashDraftModel?,
        seedDraftTokens: [Int]?,
        shouldCancel: (@Sendable () -> Bool)?
    ) throws -> DecodePassResult {
        guard let tokenizer else {
            throw NSError(
                domain: "Douvo.LocalASR",
                code: 3,
                userInfo: [NSLocalizedDescriptionKey: "Qwen3-ASR tokenizer is not loaded"]
            )
        }

        let systemContext = Self.buildSystemContext(
            hotwords: hotwords,
            previousTranscript: previousTranscript
        )
        let promptText = Self.buildPromptText(
            numAudioTokens: numAudioTokens,
            context: systemContext,
            language: language,
            supportLanguages: config.supportLanguages
        )
        let tokenIds = tokenizer.encode(text: promptText)
        let inputIds = MLXArray(tokenIds.map { Int32($0) }).expandedDimensions(axis: 0)
        let promptTokenCount = inputIds.dim(1)

        let textEmbeds = model.embedTokens(inputIds)
        let mergedEmbeds = mergeAudioFeatures(
            inputsEmbeds: textEmbeds,
            audioFeatures: audioFeatures.asType(textEmbeds.dtype),
            inputIds: inputIds
        )

        let cache: [KVCache] = (0..<config.textConfig.numHiddenLayers).map { _ in
            KVCacheSimple()
        }

        let generatedTokens: [Int]
        let verifyRounds: Int
        let speculativeCommittedTokens: Int

        if let draftModel {
            let spec = try decodeWithDFlash(
                inputIds: inputIds,
                mergedEmbeds: mergedEmbeds,
                cache: cache,
                draftModel: draftModel,
                maxTokens: maxTokens,
                repetitionPenalty: repetitionPenalty,
                repetitionContextSize: repetitionContextSize,
                shouldCancel: shouldCancel
            )
            generatedTokens = spec.tokens
            verifyRounds = spec.verifyRounds
            speculativeCommittedTokens = spec.committedTokens
        } else if let seedDraftTokens, seedDraftTokens.count >= 4 {
            let spec = try decodeWithSelfSpeculation(
                inputIds: inputIds,
                mergedEmbeds: mergedEmbeds,
                cache: cache,
                seedDraftTokens: seedDraftTokens,
                maxTokens: maxTokens,
                repetitionPenalty: repetitionPenalty,
                repetitionContextSize: repetitionContextSize,
                shouldCancel: shouldCancel
            )
            generatedTokens = spec.tokens
            verifyRounds = spec.verifyRounds
            speculativeCommittedTokens = spec.committedTokens
        } else {
            generatedTokens = try decodeStandardAutoregressive(
                inputIds: inputIds,
                mergedEmbeds: mergedEmbeds,
                cache: cache,
                maxTokens: maxTokens,
                repetitionPenalty: repetitionPenalty,
                repetitionContextSize: repetitionContextSize,
                shouldCancel: shouldCancel
            )
            verifyRounds = 0
            speculativeCommittedTokens = 0
        }

        let decoded = tokenizer.decode(tokens: generatedTokens)
        let parsed = Self.parseGeneratedText(
            decoded,
            forcedLanguage: language,
            supportLanguages: config.supportLanguages
        )
        let filteredText = Qwen3ASREchoFilter.filter(
            text: parsed.text,
            hotwords: hotwords,
            hasWeakTrailingAudio: hasWeakTrailingAudio
        )
        return DecodePassResult(
            text: filteredText,
            language: parsed.language,
            promptTokens: promptTokenCount,
            generationTokens: generatedTokens.count,
            generatedTokens: generatedTokens,
            verifyRounds: verifyRounds,
            speculativeCommittedTokens: speculativeCommittedTokens
        )
    }

    private func decodeStandardAutoregressive(
        inputIds: MLXArray,
        mergedEmbeds: MLXArray,
        cache: [KVCache],
        maxTokens: Int,
        repetitionPenalty: Float,
        repetitionContextSize: Int,
        shouldCancel: (@Sendable () -> Bool)?
    ) throws -> [Int] {
        let prefillStepSize = 1024
        let totalTokens = inputIds.dim(1)
        var processedTokens = 0
        while totalTokens - processedTokens > 1 {
            if shouldCancel?() == true || Task.isCancelled {
                throw CancellationError()
            }
            let remaining = (totalTokens - processedTokens) - 1
            let n = min(prefillStepSize, remaining)
            let chunkIds = inputIds[0..., processedTokens..<(processedTokens + n)]
            let chunkEmbeds = mergedEmbeds[0..., processedTokens..<(processedTokens + n), 0...]
            let chunkHidden = model(inputIds: nil, inputsEmbeds: chunkEmbeds, cache: cache)
            eval(chunkHidden)
            _ = chunkIds
            processedTokens += n
        }

        let lastIds = inputIds[0..., processedTokens..<totalTokens]
        let lastEmbeds = mergedEmbeds[0..., processedTokens..<totalTokens, 0...]
        let firstLogits = decodeStep(inputIds: lastIds, inputEmbeddings: lastEmbeds, cache: cache)
        var nextTokenArray = firstLogits[0..., -1, 0...].argMax(axis: -1)
        asyncEval(nextTokenArray)

        var generatedTokens: [Int] = []
        generatedTokens.reserveCapacity(min(maxTokens, 256))
        let applyRepPenalty = repetitionPenalty > 1.0001
        let penaltyArray = MLXArray(repetitionPenalty)

        for step in 0..<maxTokens {
            if shouldCancel?() == true || Task.isCancelled {
                throw CancellationError()
            }
            let tokenID = nextTokenArray.item(Int.self)
            if Self.eosTokenIDs.contains(tokenID) {
                break
            }
            generatedTokens.append(tokenID)

            // Hard repetition backstop (safety net even with repetition penalty).
            if Self.hasHitRepetitionBackstop(generatedTokens) {
                break
            }

            if step == maxTokens - 1 {
                break
            }

            let stepInput = MLXArray([Int32(tokenID)]).expandedDimensions(axis: 0)
            let stepLogits = decodeStep(inputIds: stepInput, cache: cache)
            let lastLogits = stepLogits[0..., -1, 0...]
            if applyRepPenalty && !generatedTokens.isEmpty {
                let recent = Array(generatedTokens.suffix(max(1, repetitionContextSize))).map { Int32($0) }
                let recentArr = MLXArray(recent)
                let recentLogits = lastLogits[0..., recentArr]
                let penalized = MLX.where(
                    recentLogits .> 0,
                    recentLogits / penaltyArray,
                    recentLogits * penaltyArray
                )
                lastLogits[0..., recentArr] = penalized
            }
            nextTokenArray = lastLogits.argMax(axis: -1)
            asyncEval(nextTokenArray)
        }
        return generatedTokens
    }

    /// Lossless DFlash block-diffusion speculative decoding loop.
    /// Every accepted token and bonus token is verified against the target Qwen3-ASR decoder
    /// (including `repetitionPenalty`), guaranteeing exact token parity with `decodeStandardAutoregressive`.
    private func decodeWithDFlash(
        inputIds: MLXArray,
        mergedEmbeds: MLXArray,
        cache: [KVCache],
        draftModel: Qwen3ASRDFlashDraftModel,
        maxTokens: Int,
        repetitionPenalty: Float,
        repetitionContextSize: Int,
        shouldCancel: (@Sendable () -> Bool)?
    ) throws -> (tokens: [Int], verifyRounds: Int, committedTokens: Int) {
        let auxLayerIDs = draftModel.config.auxLayerIDs
        let draftCaches = draftModel.makeCaches()

        // 1. Prefill target and inject prompt context K/V into draft caches.
        let prefillStepSize = 1024
        let totalTokens = inputIds.dim(1)
        var processedTokens = 0
        while totalTokens - processedTokens > 1 {
            if shouldCancel?() == true || Task.isCancelled {
                throw CancellationError()
            }
            let remaining = (totalTokens - processedTokens) - 1
            let n = min(prefillStepSize, remaining)
            let chunkEmbeds = mergedEmbeds[0..., processedTokens..<(processedTokens + n), 0...]
            let prefillOut = model.forwardWithAux(
                inputIds: nil,
                inputsEmbeds: chunkEmbeds,
                cache: cache,
                auxLayerIDs: auxLayerIDs
            )
            draftModel.appendContext(auxHiddenStates: prefillOut.auxHiddenStates, caches: draftCaches)
            eval(prefillOut.hidden)
            processedTokens += n
        }

        let lastIds = inputIds[0..., processedTokens..<totalTokens]
        let lastEmbeds = mergedEmbeds[0..., processedTokens..<totalTokens, 0...]
        let firstStep = decodeStepWithAux(
            inputIds: lastIds,
            inputEmbeddings: lastEmbeds,
            cache: cache,
            auxLayerIDs: auxLayerIDs
        )
        draftModel.appendContext(auxHiddenStates: firstStep.auxHiddenStates, caches: draftCaches)

        let firstToken = firstStep.logits[0..., -1, 0...].argMax(axis: -1).item(Int.self)
        if Self.eosTokenIDs.contains(firstToken) || maxTokens <= 0 {
            return ([], 0, 0)
        }

        var generatedTokens: [Int] = [firstToken]
        generatedTokens.reserveCapacity(min(maxTokens, 256))
        if generatedTokens.count >= maxTokens {
            return (generatedTokens, 0, 0)
        }

        let applyRepPenalty = repetitionPenalty > 1.0001
        let penaltyArray = MLXArray(repetitionPenalty)
        let repWindow = max(1, repetitionContextSize)

        var anchorToken = firstToken
        var verifyRounds = 0
        var totalSpecCommitted = 0

        // 2. Speculative draft -> parallel verify -> KV trim -> context inject loop.
        while generatedTokens.count < maxTokens {
            if shouldCancel?() == true || Task.isCancelled {
                throw CancellationError()
            }

            let proposed = draftModel.proposeTokens(
                anchorTokenID: anchorToken,
                caches: draftCaches,
                targetEmbedTokens: model.embedTokens,
                targetLMHead: lmHead
            )

            let remainingBudget = maxTokens - generatedTokens.count
            // Need at most `remainingBudget` draft tokens (actually `remainingBudget - 1` before bonus,
            // but keeping up to `remainingBudget` avoids edge cases if bonus is EOS).
            let draftTokens = proposed.count > remainingBudget
                ? Array(proposed.prefix(remainingBudget))
                : proposed

            var verifyTokenIDs = [Int32]()
            verifyTokenIDs.reserveCapacity(1 + draftTokens.count)
            verifyTokenIDs.append(Int32(anchorToken))
            for tok in draftTokens {
                verifyTokenIDs.append(Int32(tok))
            }

            let verifyInput = MLXArray(verifyTokenIDs).expandedDimensions(axis: 0) // [1, 1 + K]
            let verifyStep = decodeStepWithAux(
                inputIds: verifyInput,
                cache: cache,
                auxLayerIDs: auxLayerIDs
            )
            let logits2D = verifyStep.logits[0] // [1 + K, vocab]
            let rawArgMax = logits2D.argMax(axis: -1).asArray(Int32.self).map(Int.init)
            verifyRounds += 1

            var acceptedDraftCount = 0
            var bonusToken: Int?
            var stoppedEarly = false

            for j in 0..<draftTokens.count {
                let recent = generatedTokens.suffix(repWindow)
                let pred = Self.selectGreedyToken(
                    logitsRow: logits2D[j],
                    unpenalizedArgMax: rawArgMax[j],
                    recentTokens: recent,
                    applyRepPenalty: applyRepPenalty,
                    penaltyArray: penaltyArray
                )

                if pred == draftTokens[j] {
                    if Self.eosTokenIDs.contains(pred) {
                        stoppedEarly = true
                        break
                    }
                    generatedTokens.append(pred)
                    acceptedDraftCount += 1
                    if Self.hasHitRepetitionBackstop(generatedTokens) || generatedTokens.count >= maxTokens {
                        stoppedEarly = true
                        break
                    }
                } else {
                    bonusToken = pred
                    break
                }
            }

            if !stoppedEarly && bonusToken == nil {
                let bonusPos = draftTokens.count
                let recent = generatedTokens.suffix(repWindow)
                bonusToken = Self.selectGreedyToken(
                    logitsRow: logits2D[bonusPos],
                    unpenalizedArgMax: rawArgMax[bonusPos],
                    recentTokens: recent,
                    applyRepPenalty: applyRepPenalty,
                    penaltyArray: penaltyArray
                )
            }

            let committedThisRound = acceptedDraftCount + (bonusToken.map { !Self.eosTokenIDs.contains($0) } == true ? 1 : 0)
            totalSpecCommitted += max(1, committedThisRound)

            if stoppedEarly {
                break
            }

            guard let nextAnchor = bonusToken, !Self.eosTokenIDs.contains(nextAnchor) else {
                break
            }

            generatedTokens.append(nextAnchor)
            if Self.hasHitRepetitionBackstop(generatedTokens) || generatedTokens.count >= maxTokens {
                break
            }

            // Trim target KV cache for rejected draft positions.
            // `verifyTokenIDs` had `1 + draftTokens.count` tokens; `1 + acceptedDraftCount` are valid.
            let rejectedCount = draftTokens.count - acceptedDraftCount
            if rejectedCount > 0 {
                _ = trimPromptCache(cache, numTokens: rejectedCount)
            }

            // Inject newly confirmed target auxiliary hidden states into draft context KV caches.
            let committedInputCount = 1 + acceptedDraftCount
            let slicedAux = verifyStep.auxHiddenStates.map { aux in
                aux[0..., 0..<committedInputCount, 0...]
            }
            draftModel.appendContext(auxHiddenStates: slicedAux, caches: draftCaches)

            anchorToken = nextAnchor
        }

        return (generatedTokens, verifyRounds, totalSpecCommitted)
    }

    /// Zero-cost self-speculative decoder used for Two-Pass cold-tail hotword re-decoding when
    /// no external DFlash model is loaded. Reuses Pass 1's output tokens as draft proposals.
    private func decodeWithSelfSpeculation(
        inputIds: MLXArray,
        mergedEmbeds: MLXArray,
        cache: [KVCache],
        seedDraftTokens: [Int],
        maxTokens: Int,
        repetitionPenalty: Float,
        repetitionContextSize: Int,
        shouldCancel: (@Sendable () -> Bool)?
    ) throws -> (tokens: [Int], verifyRounds: Int, committedTokens: Int) {
        let prefillStepSize = 1024
        let totalTokens = inputIds.dim(1)
        var processedTokens = 0
        while totalTokens - processedTokens > 1 {
            if shouldCancel?() == true || Task.isCancelled {
                throw CancellationError()
            }
            let remaining = (totalTokens - processedTokens) - 1
            let n = min(prefillStepSize, remaining)
            let chunkEmbeds = mergedEmbeds[0..., processedTokens..<(processedTokens + n), 0...]
            let chunkHidden = model(inputIds: nil, inputsEmbeds: chunkEmbeds, cache: cache)
            eval(chunkHidden)
            processedTokens += n
        }

        let lastIds = inputIds[0..., processedTokens..<totalTokens]
        let lastEmbeds = mergedEmbeds[0..., processedTokens..<totalTokens, 0...]
        let firstLogits = decodeStep(inputIds: lastIds, inputEmbeddings: lastEmbeds, cache: cache)
        let firstToken = firstLogits[0..., -1, 0...].argMax(axis: -1).item(Int.self)
        if Self.eosTokenIDs.contains(firstToken) || maxTokens <= 0 {
            return ([], 0, 0)
        }

        var generatedTokens: [Int] = [firstToken]
        generatedTokens.reserveCapacity(min(maxTokens, 256))
        if generatedTokens.count >= maxTokens {
            return (generatedTokens, 0, 0)
        }

        let applyRepPenalty = repetitionPenalty > 1.0001
        let penaltyArray = MLXArray(repetitionPenalty)
        let repWindow = max(1, repetitionContextSize)

        var anchorToken = firstToken
        var seedCursor = 0
        var verifyRounds = 0
        var totalSpecCommitted = 0

        while generatedTokens.count < maxTokens {
            if shouldCancel?() == true || Task.isCancelled {
                throw CancellationError()
            }

            let remainingBudget = maxTokens - generatedTokens.count
            let proposed = Self.proposeSelfSpeculativeTokens(
                anchorToken: anchorToken,
                seedTokens: seedDraftTokens,
                cursor: &seedCursor,
                maxLookahead: 8,
                blockWidth: min(8, remainingBudget)
            )

            var verifyTokenIDs = [Int32]()
            verifyTokenIDs.reserveCapacity(1 + proposed.count)
            verifyTokenIDs.append(Int32(anchorToken))
            for tok in proposed {
                verifyTokenIDs.append(Int32(tok))
            }

            let verifyInput = MLXArray(verifyTokenIDs).expandedDimensions(axis: 0)
            let verifyLogits = decodeStep(inputIds: verifyInput, cache: cache)
            let logits2D = verifyLogits[0]
            let rawArgMax = logits2D.argMax(axis: -1).asArray(Int32.self).map(Int.init)
            if !proposed.isEmpty {
                verifyRounds += 1
            }

            var acceptedDraftCount = 0
            var bonusToken: Int?
            var stoppedEarly = false

            for j in 0..<proposed.count {
                let recent = generatedTokens.suffix(repWindow)
                let pred = Self.selectGreedyToken(
                    logitsRow: logits2D[j],
                    unpenalizedArgMax: rawArgMax[j],
                    recentTokens: recent,
                    applyRepPenalty: applyRepPenalty,
                    penaltyArray: penaltyArray
                )

                if pred == proposed[j] {
                    if Self.eosTokenIDs.contains(pred) {
                        stoppedEarly = true
                        break
                    }
                    generatedTokens.append(pred)
                    acceptedDraftCount += 1
                    if Self.hasHitRepetitionBackstop(generatedTokens) || generatedTokens.count >= maxTokens {
                        stoppedEarly = true
                        break
                    }
                } else {
                    bonusToken = pred
                    break
                }
            }

            if !stoppedEarly && bonusToken == nil {
                let bonusPos = proposed.count
                let recent = generatedTokens.suffix(repWindow)
                bonusToken = Self.selectGreedyToken(
                    logitsRow: logits2D[bonusPos],
                    unpenalizedArgMax: rawArgMax[bonusPos],
                    recentTokens: recent,
                    applyRepPenalty: applyRepPenalty,
                    penaltyArray: penaltyArray
                )
            }

            if !proposed.isEmpty {
                let committedThisRound = acceptedDraftCount + (bonusToken.map { !Self.eosTokenIDs.contains($0) } == true ? 1 : 0)
                totalSpecCommitted += max(1, committedThisRound)
                seedCursor = max(0, seedCursor + acceptedDraftCount)
            }

            if stoppedEarly {
                break
            }

            guard let nextAnchor = bonusToken, !Self.eosTokenIDs.contains(nextAnchor) else {
                break
            }

            generatedTokens.append(nextAnchor)
            if Self.hasHitRepetitionBackstop(generatedTokens) || generatedTokens.count >= maxTokens {
                break
            }

            let rejectedCount = proposed.count - acceptedDraftCount
            if rejectedCount > 0 {
                _ = trimPromptCache(cache, numTokens: rejectedCount)
            }
            anchorToken = nextAnchor
        }

        return (generatedTokens, verifyRounds, totalSpecCommitted)
    }
}
