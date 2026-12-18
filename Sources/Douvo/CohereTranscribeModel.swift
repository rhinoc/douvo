import Accelerate
import Foundation
import MLX
import MLXLMCommon
import MLXNN
import Tokenizers

// MARK: - Cohere Transcribe 2.0 Configuration

struct CohereASRv2EncoderConfig: Decodable, Sendable {
    let hiddenSize: Int
    let numHiddenLayers: Int
    let numAttentionHeads: Int
    let numKeyValueHeads: Int
    let headDim: Int
    let intermediateSize: Int
    let rmsNormEps: Float
    let ropeTheta: Float
    let attentionBias: Bool
    let attentionOutputBias: Bool
    let mlpBias: Bool
    let convolutionBias: Bool
    let convKernelSize: Int
    let subsamplingFactor: Int
    let subsamplingConvChannels: Int
    let subsamplingConvKernelSize: Int
    let subsamplingConvStride: Int
    let numMelBins: Int
    let feedForwardResidualScale: Float

    enum CodingKeys: String, CodingKey {
        case hiddenSize = "hidden_size"
        case numHiddenLayers = "num_hidden_layers"
        case numAttentionHeads = "num_attention_heads"
        case numKeyValueHeads = "num_key_value_heads"
        case headDim = "head_dim"
        case intermediateSize = "intermediate_size"
        case rmsNormEps = "rms_norm_eps"
        case ropeParameters = "rope_parameters"
        case attentionBias = "attention_bias"
        case attentionOutputBias = "attention_output_bias"
        case mlpBias = "mlp_bias"
        case convolutionBias = "convolution_bias"
        case convKernelSize = "conv_kernel_size"
        case subsamplingFactor = "subsampling_factor"
        case subsamplingConvChannels = "subsampling_conv_channels"
        case subsamplingConvKernelSize = "subsampling_conv_kernel_size"
        case subsamplingConvStride = "subsampling_conv_stride"
        case numMelBins = "num_mel_bins"
        case feedForwardResidualScale = "feed_forward_residual_scale"
    }

    private struct RopeParams: Decodable {
        let ropeTheta: Float?
        enum CodingKeys: String, CodingKey { case ropeTheta = "rope_theta" }
    }

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        hiddenSize = try c.decodeIfPresent(Int.self, forKey: .hiddenSize) ?? 768
        numHiddenLayers = try c.decodeIfPresent(Int.self, forKey: .numHiddenLayers) ?? 24
        numAttentionHeads = try c.decodeIfPresent(Int.self, forKey: .numAttentionHeads) ?? 8
        numKeyValueHeads = try c.decodeIfPresent(Int.self, forKey: .numKeyValueHeads) ?? numAttentionHeads
        headDim = try c.decodeIfPresent(Int.self, forKey: .headDim) ?? (hiddenSize / numAttentionHeads)
        intermediateSize = try c.decodeIfPresent(Int.self, forKey: .intermediateSize) ?? 2304
        rmsNormEps = try c.decodeIfPresent(Float.self, forKey: .rmsNormEps) ?? 2.44140625e-10
        let rope = try c.decodeIfPresent(RopeParams.self, forKey: .ropeParameters)
        ropeTheta = rope?.ropeTheta ?? 10000.0
        attentionBias = try c.decodeIfPresent(Bool.self, forKey: .attentionBias) ?? false
        attentionOutputBias = try c.decodeIfPresent(Bool.self, forKey: .attentionOutputBias) ?? true
        mlpBias = try c.decodeIfPresent(Bool.self, forKey: .mlpBias) ?? true
        convolutionBias = try c.decodeIfPresent(Bool.self, forKey: .convolutionBias) ?? true
        convKernelSize = try c.decodeIfPresent(Int.self, forKey: .convKernelSize) ?? 9
        subsamplingFactor = try c.decodeIfPresent(Int.self, forKey: .subsamplingFactor) ?? 8
        subsamplingConvChannels = try c.decodeIfPresent(Int.self, forKey: .subsamplingConvChannels) ?? 256
        subsamplingConvKernelSize = try c.decodeIfPresent(Int.self, forKey: .subsamplingConvKernelSize) ?? 3
        subsamplingConvStride = try c.decodeIfPresent(Int.self, forKey: .subsamplingConvStride) ?? 2
        numMelBins = try c.decodeIfPresent(Int.self, forKey: .numMelBins) ?? 128
        feedForwardResidualScale = try c.decodeIfPresent(Float.self, forKey: .feedForwardResidualScale) ?? 0.5
    }
}

struct CohereASRv2DecoderConfig: Decodable, Sendable {
    let vocabSize: Int
    let hiddenSize: Int
    let numHiddenLayers: Int
    let numAttentionHeads: Int
    let numKeyValueHeads: Int
    let headDim: Int
    let intermediateSize: Int
    let rmsNormEps: Float
    let ropeTheta: Float
    let attentionBias: Bool
    let mlpBias: Bool
    let padTokenID: Int
    let bosTokenID: Int
    let eosTokenID: Int
    let encoderHiddenSize: Int

    enum CodingKeys: String, CodingKey {
        case vocabSize = "vocab_size"
        case hiddenSize = "hidden_size"
        case numHiddenLayers = "num_hidden_layers"
        case numAttentionHeads = "num_attention_heads"
        case numKeyValueHeads = "num_key_value_heads"
        case headDim = "head_dim"
        case intermediateSize = "intermediate_size"
        case rmsNormEps = "rms_norm_eps"
        case ropeParameters = "rope_parameters"
        case attentionBias = "attention_bias"
        case mlpBias = "mlp_bias"
        case padTokenID = "pad_token_id"
        case bosTokenID = "bos_token_id"
        case eosTokenID = "eos_token_id"
        case encoderHiddenSize = "encoder_hidden_size"
    }

    private struct RopeParams: Decodable {
        let ropeTheta: Float?
        enum CodingKeys: String, CodingKey { case ropeTheta = "rope_theta" }
    }

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vocabSize = try c.decodeIfPresent(Int.self, forKey: .vocabSize) ?? 16384
        hiddenSize = try c.decodeIfPresent(Int.self, forKey: .hiddenSize) ?? 1024
        numHiddenLayers = try c.decodeIfPresent(Int.self, forKey: .numHiddenLayers) ?? 4
        numAttentionHeads = try c.decodeIfPresent(Int.self, forKey: .numAttentionHeads) ?? 8
        numKeyValueHeads = try c.decodeIfPresent(Int.self, forKey: .numKeyValueHeads) ?? 4
        headDim = try c.decodeIfPresent(Int.self, forKey: .headDim) ?? (hiddenSize / numAttentionHeads)
        intermediateSize = try c.decodeIfPresent(Int.self, forKey: .intermediateSize) ?? 3072
        rmsNormEps = try c.decodeIfPresent(Float.self, forKey: .rmsNormEps) ?? 2.44140625e-10
        let rope = try c.decodeIfPresent(RopeParams.self, forKey: .ropeParameters)
        ropeTheta = rope?.ropeTheta ?? 10000.0
        attentionBias = try c.decodeIfPresent(Bool.self, forKey: .attentionBias) ?? false
        mlpBias = try c.decodeIfPresent(Bool.self, forKey: .mlpBias) ?? false
        padTokenID = try c.decodeIfPresent(Int.self, forKey: .padTokenID) ?? 2
        bosTokenID = try c.decodeIfPresent(Int.self, forKey: .bosTokenID) ?? 4
        eosTokenID = try c.decodeIfPresent(Int.self, forKey: .eosTokenID) ?? 3
        encoderHiddenSize = try c.decodeIfPresent(Int.self, forKey: .encoderHiddenSize) ?? 768
    }
}

struct CohereASRv2Config: Decodable, Sendable {
    let encoderConfig: CohereASRv2EncoderConfig
    let decoderConfig: CohereASRv2DecoderConfig
    let decoderStartTokenID: Int
    let eosTokenID: Int
    let padTokenID: Int
    let quantization: Qwen3ASRQuantizationConfig?

    enum CodingKeys: String, CodingKey {
        case encoderConfig = "encoder_config"
        case decoderConfig = "decoder_config"
        case decoderStartTokenID = "decoder_start_token_id"
        case eosTokenID = "eos_token_id"
        case padTokenID = "pad_token_id"
        case quantization
        case quantizationConfig = "quantization_config"
    }

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        encoderConfig = try c.decode(CohereASRv2EncoderConfig.self, forKey: .encoderConfig)
        decoderConfig = try c.decode(CohereASRv2DecoderConfig.self, forKey: .decoderConfig)
        decoderStartTokenID = try c.decodeIfPresent(Int.self, forKey: .decoderStartTokenID) ?? 13764
        eosTokenID = try c.decodeIfPresent(Int.self, forKey: .eosTokenID) ?? 3
        padTokenID = try c.decodeIfPresent(Int.self, forKey: .padTokenID) ?? 2
        if let q = try c.decodeIfPresent(Qwen3ASRQuantizationConfig.self, forKey: .quantization) {
            quantization = q
        } else {
            quantization = try c.decodeIfPresent(Qwen3ASRQuantizationConfig.self, forKey: .quantizationConfig)
        }
    }
}

// MARK: - Cohere Transcribe 2.0 Audio Frontend (128-mel, n_fft=512, win=400, hop=160, preemph=0.97)

enum CohereTranscribeAudioFrontend {
    static let sampleRate = 16_000
    static let nFFT = 512
    static let winLength = 400
    static let hopLength = 160
    static let preemphasis: Float = 0.97
    static let logZeroGuard: Float = Float(pow(2.0, -24.0))
    static let normEpsilon: Float = 1e-5
    static let maxClipSeconds: Double = 30.0

    private final class MelFilterCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Int: [Float]] = [:]

        func get(_ bins: Int) -> [Float]? {
            lock.withLock { storage[bins] }
        }

        func set(_ bank: [Float], for bins: Int) {
            lock.withLock { storage[bins] = bank }
        }
    }

    private static let melFilterCache = MelFilterCache()

    /// Computes CohereAsrFeatureExtractor log-Mel spectrogram with per-feature mean/std normalization.
    /// Returns `[1, T, numMelBins]` Float32 MLXArray.
    static func computeNormalizedLogMel(samples: [Float], numMelBins: Int = 128) -> MLXArray {
        guard !samples.isEmpty else {
            return MLXArray.zeros([1, 1, numMelBins], type: Float.self)
        }

        let limited = Qwen3ASRAudioFrontend.applySoftLimiter(samples)
        let n = limited.count

        // Pre-emphasis filter: y[0] = x[0], y[t] = x[t] - 0.97 * x[t - 1]
        var preemphasized = [Float](repeating: 0, count: n)
        preemphasized[0] = limited[0]
        if n > 1 {
            for i in 1..<n {
                preemphasized[i] = limited[i] - preemphasis * limited[i - 1]
            }
        }

        // Center zero-padding (pad_mode="constant", n_fft // 2 on each side)
        let halfFFT = nFFT / 2
        var padded = [Float](repeating: 0, count: n + nFFT)
        for i in 0..<n {
            padded[halfFFT + i] = preemphasized[i]
        }

        // Match CohereAsrFeatureExtractor features_lengths = (N + n_fft - n_fft) // hop_length
        let numFrames = max(1, n / hopLength)

        // Symmetric Hann window of winLength=400 centered inside nFFT=512
        var window = [Float](repeating: 0, count: nFFT)
        let winOffset = (nFFT - winLength) / 2
        for i in 0..<winLength {
            window[winOffset + i] = 0.5 * (1.0 - cosf(2.0 * Float.pi * Float(i) / Float(winLength - 1)))
        }

        // Radix-2 FFT (512 = 2^9) via Accelerate vDSP
        let log2n = vDSP_Length(9)
        let fftSetup = vDSP_create_fftsetup(log2n, FFTRadix(kFFTRadix2))!
        defer { vDSP_destroy_fftsetup(fftSetup) }

        let numFreqBins = nFFT / 2 + 1 // 257
        var powerSpec = [Float](repeating: 0, count: numFrames * numFreqBins)
        var frameBuf = [Float](repeating: 0, count: nFFT)
        var realPart = [Float](repeating: 0, count: nFFT / 2)
        var imagPart = [Float](repeating: 0, count: nFFT / 2)

        for frame in 0..<numFrames {
            let start = frame * hopLength
            for i in 0..<nFFT {
                frameBuf[i] = padded[start + i] * window[i]
            }

            realPart.withUnsafeMutableBufferPointer { rBuf in
                imagPart.withUnsafeMutableBufferPointer { iBuf in
                    var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                    frameBuf.withUnsafeBytes { rawBytes in
                        let complexPtr = rawBytes.bindMemory(to: DSPComplex.self)
                        vDSP_ctoz(complexPtr.baseAddress!, 2, &split, 1, vDSP_Length(nFFT / 2))
                    }
                    vDSP_fft_zrip(fftSetup, &split, 1, log2n, FFTDirection(FFT_FORWARD))

                    // vDSP_fft_zrip scales output by 2x; divide power by 4 to match torch.stft power.
                    let rowBase = frame * numFreqBins
                    let dc = split.realp[0] * 0.5
                    let nyquist = split.imagp[0] * 0.5
                    powerSpec[rowBase] = dc * dc
                    powerSpec[rowBase + numFreqBins - 1] = nyquist * nyquist
                    for k in 1..<(nFFT / 2) {
                        let re = split.realp[k] * 0.5
                        let im = split.imagp[k] * 0.5
                        powerSpec[rowBase + k] = re * re + im * im
                    }
                }
            }
        }

        // Mel filter bank: [numFreqBins, numMelBins] so [numFrames, numFreqBins] @ [numFreqBins, numMelBins] -> [numFrames, numMelBins]
        let melBank = slaneyMelFilterBank(numMelBins: numMelBins)
        var melOut = [Float](repeating: 0, count: numFrames * numMelBins)
        vDSP_mmul(
            powerSpec, 1,
            melBank, 1,
            &melOut, 1,
            vDSP_Length(numFrames),
            vDSP_Length(numMelBins),
            vDSP_Length(numFreqBins)
        )

        // Natural log with LOG_ZERO_GUARD_VALUE = 2^-24
        for i in 0..<melOut.count {
            melOut[i] = logf(max(melOut[i], 0) + logZeroGuard)
        }

        // Per-feature mean/std normalization across time (ddof=1 matching CohereAsrFeatureExtractor)
        if numFrames > 1 {
            let invT = 1.0 / Float(numFrames)
            let invTm1 = 1.0 / Float(numFrames - 1)
            for f in 0..<numMelBins {
                var sum: Float = 0
                for t in 0..<numFrames {
                    sum += melOut[t * numMelBins + f]
                }
                let meanVal = sum * invT
                var sqSum: Float = 0
                for t in 0..<numFrames {
                    let diff = melOut[t * numMelBins + f] - meanVal
                    sqSum += diff * diff
                }
                let stdVal = sqrtf(sqSum * invTm1)
                let invStd = 1.0 / (stdVal + normEpsilon)
                for t in 0..<numFrames {
                    let idx = t * numMelBins + f
                    melOut[idx] = (melOut[idx] - meanVal) * invStd
                }
            }
        }

        return MLXArray(melOut, [1, numFrames, numMelBins])
    }

    private static func slaneyMelFilterBank(numMelBins: Int) -> [Float] {
        if let cached = melFilterCache.get(numMelBins) {
            return cached
        }

        let numFreqBins = nFFT / 2 + 1
        let fMin: Double = 0.0
        let fMax: Double = Double(sampleRate) / 2.0

        func hzToMel(_ freq: Double) -> Double {
            let fSp = 200.0 / 3.0
            let minLogHz = 1000.0
            let minLogMel = minLogHz / fSp
            let logStep = log(6.4) / 27.0
            return freq >= minLogHz ? minLogMel + log(freq / minLogHz) / logStep : freq / fSp
        }

        func melToHz(_ mel: Double) -> Double {
            let fSp = 200.0 / 3.0
            let minLogHz = 1000.0
            let minLogMel = minLogHz / fSp
            let logStep = log(6.4) / 27.0
            return mel >= minLogMel ? minLogHz * exp(logStep * (mel - minLogMel)) : mel * fSp
        }

        let melMin = hzToMel(fMin)
        let melMax = hzToMel(fMax)
        var melPoints = [Double](repeating: 0, count: numMelBins + 2)
        for i in 0..<(numMelBins + 2) {
            melPoints[i] = melToHz(melMin + (melMax - melMin) * Double(i) / Double(numMelBins + 1))
        }

        var fftFreqs = [Double](repeating: 0, count: numFreqBins)
        for i in 0..<numFreqBins {
            fftFreqs[i] = fMax * Double(i) / Double(numFreqBins - 1)
        }

        // Layout: [numFreqBins, numMelBins] row-major
        var bank = [Float](repeating: 0, count: numFreqBins * numMelBins)
        for m in 0..<numMelBins {
            let left = melPoints[m]
            let center = melPoints[m + 1]
            let right = melPoints[m + 2]
            let enorm = 2.0 / max(right - left, 1e-12)
            for k in 0..<numFreqBins {
                let f = fftFreqs[k]
                let lower = (f - left) / max(center - left, 1e-12)
                let upper = (right - f) / max(right - center, 1e-12)
                let weight = max(0.0, min(lower, upper)) * enorm
                bank[k * numMelBins + m] = Float(weight)
            }
        }

        melFilterCache.set(bank, for: numMelBins)
        return bank
    }
}

// MARK: - Cohere Transcribe 2.0 Neural Modules

private final class CohereSiLUActivation: Module, UnaryLayer {
    func callAsFunction(_ x: MLXArray) -> MLXArray {
        silu(x)
    }
}

private final class CohereSubsamplingConv2D: Module {
    let layers: [Module]
    @ModuleInfo(key: "linear") var linear: Linear

    init(config: CohereASRv2EncoderConfig) {
        let ch = config.subsamplingConvChannels
        let k = config.subsamplingConvKernelSize
        let s = config.subsamplingConvStride
        let p = (k - 1) / 2
        let numStages = max(1, Int(log2(Double(config.subsamplingFactor))))

        var builtLayers: [Module] = [
            Conv2d(inputChannels: 1, outputChannels: ch, kernelSize: IntOrPair(k), stride: IntOrPair(s), padding: IntOrPair(p), bias: true),
            CohereSiLUActivation()
        ]
        for _ in 0..<(numStages - 1) {
            builtLayers.append(
                Conv2d(inputChannels: ch, outputChannels: ch, kernelSize: IntOrPair(k), stride: IntOrPair(s), padding: IntOrPair(p), groups: ch, bias: true)
            )
            builtLayers.append(
                Conv2d(inputChannels: ch, outputChannels: ch, kernelSize: 1, stride: 1, padding: 0, bias: true)
            )
            builtLayers.append(CohereSiLUActivation())
        }
        self.layers = builtLayers

        let outFreq = config.numMelBins / (1 << numStages)
        self._linear.wrappedValue = Linear(ch * outFreq, config.hiddenSize, bias: true)
        super.init()
    }

    func callAsFunction(_ mel: MLXArray) -> MLXArray {
        // mel: [B, T, F] -> NHWC [B, T, F, 1]
        var x = mel.expandedDimensions(axis: -1)
        for layer in layers {
            if let unary = layer as? UnaryLayer {
                x = unary(x)
            }
        }
        // NHWC [B, T', F', C] -> match PyTorch [B, C, T', F'].transpose(1, 2).reshape(B, T', C*F')
        let b = x.dim(0)
        let tOut = x.dim(1)
        x = x.transposed(0, 1, 3, 2).reshaped([b, tOut, -1])
        return linear(x)
    }
}

private final class CohereEncoderFeedForward: Module {
    @ModuleInfo(key: "gate_proj") var gateProj: Linear
    @ModuleInfo(key: "up_proj") var upProj: Linear
    @ModuleInfo(key: "down_proj") var downProj: Linear

    init(config: CohereASRv2EncoderConfig) {
        self._gateProj.wrappedValue = Linear(config.hiddenSize, config.intermediateSize, bias: config.mlpBias)
        self._upProj.wrappedValue = Linear(config.hiddenSize, config.intermediateSize, bias: config.mlpBias)
        self._downProj.wrappedValue = Linear(config.intermediateSize, config.hiddenSize, bias: config.mlpBias)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        downProj(silu(gateProj(x)) * upProj(x))
    }
}

private final class CohereEncoderAttention: Module {
    let numHeads: Int
    let numKVHeads: Int
    let headDim: Int
    let scale: Float

    @ModuleInfo(key: "q_proj") var qProj: Linear
    @ModuleInfo(key: "k_proj") var kProj: Linear
    @ModuleInfo(key: "v_proj") var vProj: Linear
    @ModuleInfo(key: "o_proj") var oProj: Linear
    @ModuleInfo(key: "q_norm") var qNorm: RMSNorm
    @ModuleInfo(key: "k_norm") var kNorm: RMSNorm
    let rope: RoPE

    init(config: CohereASRv2EncoderConfig) {
        self.numHeads = config.numAttentionHeads
        self.numKVHeads = config.numKeyValueHeads
        self.headDim = config.headDim
        self.scale = pow(Float(config.headDim), -0.5)

        self._qProj.wrappedValue = Linear(config.hiddenSize, numHeads * headDim, bias: config.attentionBias)
        self._kProj.wrappedValue = Linear(config.hiddenSize, numKVHeads * headDim, bias: config.attentionBias)
        self._vProj.wrappedValue = Linear(config.hiddenSize, numKVHeads * headDim, bias: config.attentionBias)
        self._oProj.wrappedValue = Linear(numHeads * headDim, config.hiddenSize, bias: config.attentionOutputBias)
        self._qNorm.wrappedValue = RMSNorm(dimensions: headDim, eps: config.rmsNormEps)
        self._kNorm.wrappedValue = RMSNorm(dimensions: headDim, eps: config.rmsNormEps)
        self.rope = RoPE(dimensions: headDim, traditional: false, base: config.ropeTheta)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let (b, l, _) = (x.dim(0), x.dim(1), x.dim(2))
        var queries = qNorm(qProj(x).reshaped([b, l, numHeads, headDim])).transposed(0, 2, 1, 3)
        var keys = kNorm(kProj(x).reshaped([b, l, numKVHeads, headDim])).transposed(0, 2, 1, 3)
        let values = vProj(x).reshaped([b, l, numKVHeads, headDim]).transposed(0, 2, 1, 3)

        queries = rope(queries)
        keys = rope(keys)

        let out = MLXFast.scaledDotProductAttention(
            queries: queries,
            keys: keys,
            values: values,
            scale: scale,
            mask: .none
        )
        return oProj(out.transposed(0, 2, 1, 3).reshaped([b, l, numHeads * headDim]))
    }
}

private final class CohereEncoderConvModule: Module {
    @ModuleInfo(key: "pointwise_conv1") var pointwiseConv1: Conv1d
    @ModuleInfo(key: "depthwise_conv") var depthwiseConv: Conv1d
    @ModuleInfo(key: "norm") var norm: BatchNorm
    @ModuleInfo(key: "pointwise_conv2") var pointwiseConv2: Conv1d

    init(config: CohereASRv2EncoderConfig) {
        let ch = config.hiddenSize
        let pad = (config.convKernelSize - 1) / 2
        self._pointwiseConv1.wrappedValue = Conv1d(
            inputChannels: ch, outputChannels: 2 * ch, kernelSize: 1, stride: 1, padding: 0, bias: config.convolutionBias
        )
        self._depthwiseConv.wrappedValue = Conv1d(
            inputChannels: ch, outputChannels: ch, kernelSize: config.convKernelSize, stride: 1, padding: pad, groups: ch, bias: config.convolutionBias
        )
        self._norm.wrappedValue = BatchNorm(featureCount: ch)
        self._pointwiseConv2.wrappedValue = Conv1d(
            inputChannels: ch, outputChannels: ch, kernelSize: 1, stride: 1, padding: 0, bias: config.convolutionBias
        )
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        // MLX Conv1d operates directly on [B, T, C] (NLC)
        var h = pointwiseConv1(x)
        let parts = h.split(parts: 2, axis: -1)
        h = parts[0] * sigmoid(parts[1])
        h = depthwiseConv(h)
        h = norm(h)
        h = silu(h)
        return pointwiseConv2(h)
    }
}

private final class CohereEncoderBlock: Module {
    let ffScale: Float
    @ModuleInfo(key: "feed_forward1") var feedForward1: CohereEncoderFeedForward
    @ModuleInfo(key: "self_attn") var selfAttn: CohereEncoderAttention
    @ModuleInfo(key: "conv") var conv: CohereEncoderConvModule
    @ModuleInfo(key: "feed_forward2") var feedForward2: CohereEncoderFeedForward
    @ModuleInfo(key: "norm_feed_forward1") var normFF1: RMSNorm
    @ModuleInfo(key: "norm_self_att") var normSelfAtt: RMSNorm
    @ModuleInfo(key: "norm_conv") var normConv: RMSNorm
    @ModuleInfo(key: "norm_feed_forward2") var normFF2: RMSNorm

    init(config: CohereASRv2EncoderConfig) {
        self.ffScale = config.feedForwardResidualScale
        self._feedForward1.wrappedValue = CohereEncoderFeedForward(config: config)
        self._selfAttn.wrappedValue = CohereEncoderAttention(config: config)
        self._conv.wrappedValue = CohereEncoderConvModule(config: config)
        self._feedForward2.wrappedValue = CohereEncoderFeedForward(config: config)
        self._normFF1.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        self._normSelfAtt.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        self._normConv.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        self._normFF2.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        var h = x + ffScale * feedForward1(normFF1(x))
        h = h + selfAttn(normSelfAtt(h))
        h = h + conv(normConv(h))
        h = h + ffScale * feedForward2(normFF2(h))
        return h
    }
}

private final class CohereEncoder: Module {
    @ModuleInfo(key: "subsampler") var subsampler: CohereSubsamplingConv2D
    @ModuleInfo(key: "layers") var layers: [CohereEncoderBlock]
    @ModuleInfo(key: "out_norm") var outNorm: RMSNorm

    init(config: CohereASRv2EncoderConfig) {
        self._subsampler.wrappedValue = CohereSubsamplingConv2D(config: config)
        self._layers.wrappedValue = (0..<config.numHiddenLayers).map { _ in CohereEncoderBlock(config: config) }
        self._outNorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        super.init()
    }

    func callAsFunction(_ mel: MLXArray) -> MLXArray {
        var h = subsampler(mel)
        for layer in layers {
            h = layer(h)
        }
        return outNorm(h)
    }
}

private final class CohereDecoderSelfAttention: Module {
    let numHeads: Int
    let numKVHeads: Int
    let headDim: Int
    let scale: Float

    @ModuleInfo(key: "q_proj") var qProj: Linear
    @ModuleInfo(key: "k_proj") var kProj: Linear
    @ModuleInfo(key: "v_proj") var vProj: Linear
    @ModuleInfo(key: "o_proj") var oProj: Linear
    @ModuleInfo(key: "q_norm") var qNorm: RMSNorm
    @ModuleInfo(key: "k_norm") var kNorm: RMSNorm
    let rope: RoPE

    init(config: CohereASRv2DecoderConfig) {
        self.numHeads = config.numAttentionHeads
        self.numKVHeads = config.numKeyValueHeads
        self.headDim = config.headDim
        self.scale = pow(Float(config.headDim), -0.5)

        self._qProj.wrappedValue = Linear(config.hiddenSize, numHeads * headDim, bias: config.attentionBias)
        self._kProj.wrappedValue = Linear(config.hiddenSize, numKVHeads * headDim, bias: config.attentionBias)
        self._vProj.wrappedValue = Linear(config.hiddenSize, numKVHeads * headDim, bias: config.attentionBias)
        self._oProj.wrappedValue = Linear(numHeads * headDim, config.hiddenSize, bias: config.attentionBias)
        self._qNorm.wrappedValue = RMSNorm(dimensions: headDim, eps: config.rmsNormEps)
        self._kNorm.wrappedValue = RMSNorm(dimensions: headDim, eps: config.rmsNormEps)
        self.rope = RoPE(dimensions: headDim, traditional: false, base: config.ropeTheta)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, cache: KVCacheSimple) -> MLXArray {
        let (b, l, _) = (x.dim(0), x.dim(1), x.dim(2))
        var queries = qNorm(qProj(x).reshaped([b, l, numHeads, headDim])).transposed(0, 2, 1, 3)
        var keys = kNorm(kProj(x).reshaped([b, l, numKVHeads, headDim])).transposed(0, 2, 1, 3)
        var values = vProj(x).reshaped([b, l, numKVHeads, headDim]).transposed(0, 2, 1, 3)

        let offset = cache.offset
        queries = rope(queries, offset: offset)
        keys = rope(keys, offset: offset)
        (keys, values) = cache.update(keys: keys, values: values)

        let maskMode: MLXFast.ScaledDotProductAttentionMaskMode = (l > 1) ? .causal : .none
        let out = MLXFast.scaledDotProductAttention(
            queries: queries,
            keys: keys,
            values: values,
            scale: scale,
            mask: maskMode
        )
        return oProj(out.transposed(0, 2, 1, 3).reshaped([b, l, numHeads * headDim]))
    }
}

private final class CohereCrossAttentionCache {
    var keys: MLXArray?
    var values: MLXArray?
}

private final class CohereDecoderCrossAttention: Module {
    let numHeads: Int
    let headDim: Int
    let scale: Float

    @ModuleInfo(key: "q_proj") var qProj: Linear
    @ModuleInfo(key: "k_proj") var kProj: Linear
    @ModuleInfo(key: "v_proj") var vProj: Linear
    @ModuleInfo(key: "o_proj") var oProj: Linear
    @ModuleInfo(key: "q_norm") var qNorm: RMSNorm
    @ModuleInfo(key: "k_norm") var kNorm: RMSNorm

    init(config: CohereASRv2DecoderConfig) {
        self.numHeads = config.numAttentionHeads
        self.headDim = config.headDim
        self.scale = pow(Float(config.headDim), -0.5)

        self._qProj.wrappedValue = Linear(config.hiddenSize, numHeads * headDim, bias: config.attentionBias)
        self._kProj.wrappedValue = Linear(config.hiddenSize, numHeads * headDim, bias: config.attentionBias)
        self._vProj.wrappedValue = Linear(config.hiddenSize, numHeads * headDim, bias: config.attentionBias)
        self._oProj.wrappedValue = Linear(numHeads * headDim, config.hiddenSize, bias: config.attentionBias)
        self._qNorm.wrappedValue = RMSNorm(dimensions: headDim, eps: config.rmsNormEps)
        self._kNorm.wrappedValue = RMSNorm(dimensions: headDim, eps: config.rmsNormEps)
        super.init()
    }

    func callAsFunction(
        _ x: MLXArray,
        encoderStates: MLXArray,
        crossCache: CohereCrossAttentionCache
    ) -> MLXArray {
        let (b, tgtLen, _) = (x.dim(0), x.dim(1), x.dim(2))
        let queries = qNorm(qProj(x).reshaped([b, tgtLen, numHeads, headDim])).transposed(0, 2, 1, 3)

        let keys: MLXArray
        let values: MLXArray
        if let cachedK = crossCache.keys, let cachedV = crossCache.values {
            keys = cachedK
            values = cachedV
        } else {
            let srcLen = encoderStates.dim(1)
            keys = kNorm(kProj(encoderStates).reshaped([b, srcLen, numHeads, headDim])).transposed(0, 2, 1, 3)
            values = vProj(encoderStates).reshaped([b, srcLen, numHeads, headDim]).transposed(0, 2, 1, 3)
            crossCache.keys = keys
            crossCache.values = values
        }

        let out = MLXFast.scaledDotProductAttention(
            queries: queries,
            keys: keys,
            values: values,
            scale: scale,
            mask: .none
        )
        return oProj(out.transposed(0, 2, 1, 3).reshaped([b, tgtLen, numHeads * headDim]))
    }
}

private final class CohereDecoderMLP: Module {
    @ModuleInfo(key: "gate_proj") var gateProj: Linear
    @ModuleInfo(key: "up_proj") var upProj: Linear
    @ModuleInfo(key: "down_proj") var downProj: Linear

    init(config: CohereASRv2DecoderConfig) {
        self._gateProj.wrappedValue = Linear(config.hiddenSize, config.intermediateSize, bias: config.mlpBias)
        self._upProj.wrappedValue = Linear(config.hiddenSize, config.intermediateSize, bias: config.mlpBias)
        self._downProj.wrappedValue = Linear(config.intermediateSize, config.hiddenSize, bias: config.mlpBias)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        downProj(silu(gateProj(x)) * upProj(x))
    }
}

private final class CohereDecoderLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttn: CohereDecoderSelfAttention
    @ModuleInfo(key: "encoder_attn") var encoderAttn: CohereDecoderCrossAttention
    @ModuleInfo(key: "mlp") var mlp: CohereDecoderMLP
    @ModuleInfo(key: "input_layernorm") var inputLayernorm: RMSNorm
    @ModuleInfo(key: "post_attention_layernorm") var postAttentionLayernorm: RMSNorm
    @ModuleInfo(key: "final_layernorm") var finalLayernorm: RMSNorm

    init(config: CohereASRv2DecoderConfig) {
        self._selfAttn.wrappedValue = CohereDecoderSelfAttention(config: config)
        self._encoderAttn.wrappedValue = CohereDecoderCrossAttention(config: config)
        self._mlp.wrappedValue = CohereDecoderMLP(config: config)
        self._inputLayernorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        self._postAttentionLayernorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        self._finalLayernorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        super.init()
    }

    func callAsFunction(
        _ x: MLXArray,
        encoderStates: MLXArray,
        selfCache: KVCacheSimple,
        crossCache: CohereCrossAttentionCache
    ) -> MLXArray {
        var h = x + selfAttn(inputLayernorm(x), cache: selfCache)
        h = h + encoderAttn(postAttentionLayernorm(h), encoderStates: encoderStates, crossCache: crossCache)
        h = h + mlp(finalLayernorm(h))
        return h
    }
}

private final class CohereDecoder: Module {
    @ModuleInfo(key: "embed_tokens") var embedTokens: Embedding
    @ModuleInfo(key: "proj") var proj: Linear
    @ModuleInfo(key: "layers") var layers: [CohereDecoderLayer]
    @ModuleInfo(key: "norm") var norm: RMSNorm

    init(config: CohereASRv2DecoderConfig) {
        self._embedTokens.wrappedValue = Embedding(embeddingCount: config.vocabSize, dimensions: config.hiddenSize)
        self._proj.wrappedValue = Linear(config.encoderHiddenSize, config.hiddenSize, bias: false)
        self._layers.wrappedValue = (0..<config.numHiddenLayers).map { _ in CohereDecoderLayer(config: config) }
        self._norm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        super.init()
    }

    func projectEncoder(_ encoderStates: MLXArray) -> MLXArray {
        proj(encoderStates)
    }

    func callAsFunction(
        inputIDs: MLXArray,
        projectedEncoderStates: MLXArray,
        selfCaches: [KVCacheSimple],
        crossCaches: [CohereCrossAttentionCache]
    ) -> MLXArray {
        var h = embedTokens(inputIDs)
        for (idx, layer) in layers.enumerated() {
            h = layer(
                h,
                encoderStates: projectedEncoderStates,
                selfCache: selfCaches[idx],
                crossCache: crossCaches[idx]
            )
        }
        h = norm(h)
        return embedTokens.asLinear(h)
    }
}

private final class CohereASRv2Root: Module {
    @ModuleInfo(key: "encoder") var encoder: CohereEncoder
    @ModuleInfo(key: "decoder") var decoder: CohereDecoder

    init(config: CohereASRv2Config) {
        self._encoder.wrappedValue = CohereEncoder(config: config.encoderConfig)
        self._decoder.wrappedValue = CohereDecoder(config: config.decoderConfig)
        super.init()
    }
}

private final class CohereASRv2Container: Module {
    @ModuleInfo(key: "model") var model: CohereASRv2Root

    init(config: CohereASRv2Config) {
        self._model.wrappedValue = CohereASRv2Root(config: config)
        super.init()
    }
}

// MARK: - High-Level Cohere Transcribe 2.0 Inference Wrapper

final class CohereTranscribeModel: @unchecked Sendable {
    let config: CohereASRv2Config
    private let root: CohereASRv2Container
    private let tokenizer: any Tokenizers.Tokenizer
    private let specialTokenIDs: [String: Int]

    private init(
        config: CohereASRv2Config,
        root: CohereASRv2Container,
        tokenizer: any Tokenizers.Tokenizer,
        specialTokenIDs: [String: Int]
    ) {
        self.config = config
        self.root = root
        self.tokenizer = tokenizer
        self.specialTokenIDs = specialTokenIDs
    }

    static func load(from directory: URL) async throws -> CohereTranscribeModel {
        let configURL = directory.appendingPathComponent("config.json")
        let configData = try Data(contentsOf: configURL)
        let config = try JSONDecoder().decode(CohereASRv2Config.self, from: configData)

        let tokenizer = try await AutoTokenizer.from(modelFolder: directory)
        let specialTokenIDs = parseSpecialTokenIDs(in: directory)

        let rawWeights = try loadAllSafetensors(in: directory)
        let sanitized = sanitizeWeights(rawWeights, config: config)

        let root = CohereASRv2Container(config: config)
        if let q = config.quantization {
            let groupSize = q.groupSize
            let bits = q.bits
            quantize(model: root, filter: { path, _ in
                sanitized["\(path).scales"] != nil
            }, apply: { module, _, _, _ in
                if let linear = module as? Linear {
                    return QuantizedLinear(linear, groupSize: groupSize, bits: bits, mode: .affine)
                }
                if let embedding = module as? Embedding {
                    return QuantizedEmbedding(embedding, groupSize: groupSize, bits: bits, mode: .affine)
                }
                return nil
            })
        }

        try root.update(parameters: ModuleParameters.unflattened(sanitized), verify: [.noUnusedKeys, .shapeMismatch])
        root.train(false)
        eval(root)

        return CohereTranscribeModel(
            config: config,
            root: root,
            tokenizer: tokenizer,
            specialTokenIDs: specialTokenIDs
        )
    }

    func transcribe(
        samples: [Float],
        cleanMode: Bool = false,
        languageCode: String? = nil,
        maxTokens: Int = 512,
        repetitionPenalty: Float = 1.05,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> LocalASRTranscriptionOutput {
        let startTime = CFAbsoluteTimeGetCurrent()
        let audioDuration = Double(samples.count) / Double(CohereTranscribeAudioFrontend.sampleRate)
        guard !samples.isEmpty else {
            return LocalASRTranscriptionOutput(
                text: "",
                audioDurationSeconds: 0,
                inferenceDurationMs: 0,
                tokenCount: 0
            )
        }

        let chunks = Qwen3ASRModel.splitLongAudio(
            samples,
            maxChunkSeconds: CohereTranscribeAudioFrontend.maxClipSeconds,
            searchExpandSeconds: 5.0
        )
        var texts: [String] = []
        var totalTokens = 0

        for chunk in chunks {
            if isCancelled?() == true { break }
            let result = transcribeSingleChunk(
                samples: chunk,
                cleanMode: cleanMode,
                languageCode: languageCode,
                maxTokens: maxTokens,
                repetitionPenalty: repetitionPenalty,
                isCancelled: isCancelled
            )
            totalTokens += result.tokenCount
            if !result.text.isEmpty {
                texts.append(result.text)
            }
        }

        let merged = LocalASRAudioSegmenter.joinSegments(texts)
        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startTime) * 1000).rounded())
        return LocalASRTranscriptionOutput(
            text: merged,
            audioDurationSeconds: audioDuration,
            inferenceDurationMs: elapsedMs,
            tokenCount: totalTokens
        )
    }

    private func transcribeSingleChunk(
        samples: [Float],
        cleanMode: Bool,
        languageCode: String?,
        maxTokens: Int,
        repetitionPenalty: Float,
        isCancelled: (@Sendable () -> Bool)?
    ) -> (text: String, tokenCount: Int) {
        let mel = CohereTranscribeAudioFrontend.computeNormalizedLogMel(
            samples: samples,
            numMelBins: config.encoderConfig.numMelBins
        )
        let encoderStates = root.model.encoder(mel)
        let projectedEncoder = root.model.decoder.projectEncoder(encoderStates)
        eval(projectedEncoder)

        let promptIDs = buildPromptTokenIDs(cleanMode: cleanMode, languageCode: languageCode)
        let eosID = config.eosTokenID
        let noSpeechID = specialTokenIDs["<|nospeech|>"] ?? 1

        let numLayers = config.decoderConfig.numHiddenLayers
        let selfCaches = (0..<numLayers).map { _ in KVCacheSimple() }
        let crossCaches = (0..<numLayers).map { _ in CohereCrossAttentionCache() }

        let promptArray = MLXArray(promptIDs.map(Int32.init), [1, promptIDs.count])
        let prefillLogits = root.model.decoder(
            inputIDs: promptArray,
            projectedEncoderStates: projectedEncoder,
            selfCaches: selfCaches,
            crossCaches: crossCaches
        )
        var lastLogits = prefillLogits[0, -1, 0...]
        eval(lastLogits)

        var generated: [Int] = []
        generated.reserveCapacity(min(maxTokens, 256))
        let penaltyContextSize = 32

        for _ in 0..<maxTokens {
            if isCancelled?() == true { break }
            let logitsForPick: MLXArray
            if repetitionPenalty > 1.0, !generated.isEmpty {
                let recent = Array(Set(generated.suffix(penaltyContextSize)))
                let idx = MLXArray(recent.map(Int32.init))
                let selected = lastLogits[idx]
                let penalized = which(selected .< 0, selected * repetitionPenalty, selected / repetitionPenalty)
                let adjusted = lastLogits
                adjusted[idx] = penalized
                logitsForPick = adjusted
            } else {
                logitsForPick = lastLogits
            }

            let nextToken = argMax(logitsForPick, axis: -1).item(Int.self)
            if nextToken == eosID || nextToken == noSpeechID {
                break
            }
            generated.append(nextToken)

            let stepInput = MLXArray([Int32(nextToken)], [1, 1])
            let stepLogits = root.model.decoder(
                inputIDs: stepInput,
                projectedEncoderStates: projectedEncoder,
                selfCaches: selfCaches,
                crossCaches: crossCaches
            )
            lastLogits = stepLogits[0, -1, 0...]
            eval(lastLogits)
        }

        let decoded = Self.cleanDecodedText(tokenizer.decode(tokens: generated, skipSpecialTokens: true))
        return (decoded, generated.count)
    }

    private func buildPromptTokenIDs(cleanMode: Bool, languageCode: String?) -> [Int] {
        let startTok = config.decoderStartTokenID
        let startOfContext = specialTokenIDs["<|startofcontext|>"] ?? 7
        let startOfTranscript = specialTokenIDs["<|startoftranscript|>"] ?? 4
        let pnc = specialTokenIDs["<|pnc|>"] ?? 5
        let modeTok = cleanMode
            ? (specialTokenIDs["<|clean|>"] ?? 222)
            : (specialTokenIDs["<|verbatim|>"] ?? 221)
        let langKey: String
        if let languageCode, !languageCode.isEmpty {
            langKey = "<|\(languageCode.lowercased())|>"
        } else {
            langKey = "<|unklang|>"
        }
        let langTok = specialTokenIDs[langKey] ?? specialTokenIDs["<|unklang|>"] ?? 21
        return [startTok, startOfContext, startOfTranscript, pnc, modeTok, langTok]
    }

    static func cleanDecodedText(_ raw: String) -> String {
        var text = raw
        if let regex = try? NSRegularExpression(pattern: #"<\|[^|]+\|>"#) {
            let range = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: range, withTemplate: "")
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseSpecialTokenIDs(in directory: URL) -> [String: Int] {
        var result: [String: Int] = [:]
        let tokenizerURL = directory.appendingPathComponent("tokenizer.json")
        guard let data = try? Data(contentsOf: tokenizerURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let added = json["added_tokens"] as? [[String: Any]] else {
            return result
        }
        for item in added {
            if let content = item["content"] as? String, let id = item["id"] as? Int {
                result[content] = id
            }
        }
        return result
    }

    private static func loadAllSafetensors(in directory: URL) throws -> [String: MLXArray] {
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "safetensors" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else {
            throw NSError(
                domain: "Douvo.CohereTranscribe",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "No .safetensors files found in \(directory.path)"]
            )
        }
        var merged: [String: MLXArray] = [:]
        for file in files {
            let arrays = try loadArrays(url: file)
            for (k, v) in arrays {
                merged[k] = v
            }
        }
        return merged
    }

    private static func sanitizeWeights(
        _ weights: [String: MLXArray],
        config: CohereASRv2Config
    ) -> [String: MLXArray] {
        var sanitized: [String: MLXArray] = [:]
        sanitized.reserveCapacity(weights.count)

        for (rawKey, rawValue) in weights {
            // Skip word alignment / boundary heads & preprocessor buffers not used for transcription.
            if rawKey.hasPrefix("word_timestamp_head.")
                || rawKey.hasPrefix("word_boundary_head.")
                || rawKey.hasPrefix("preprocessor.")
                || rawKey.hasSuffix(".num_batches_tracked")
                || rawKey == "lm_head.weight"
            {
                continue
            }

            var key = rawKey
            // Map PyTorch transformers key `model.multi_modal_projector.linear.*` -> `model.decoder.proj.*`
            if key.hasPrefix("model.multi_modal_projector.linear.") {
                key = key.replacingOccurrences(of: "model.multi_modal_projector.linear.", with: "model.decoder.proj.")
            }

            var value = rawValue
            // Auto-transpose PyTorch Conv2d [out, in, kH, kW] -> MLX [out, kH, kW, in] if needed.
            if key.contains(".subsampler.layers."), key.hasSuffix(".weight"), value.ndim == 4 {
                let isLayer0 = key.hasSuffix(".layers.0.weight")
                let isPointwise = key.hasSuffix(".layers.3.weight") || key.hasSuffix(".layers.6.weight")
                if isLayer0 && value.dim(1) == 1 && value.dim(3) != 1 {
                    value = value.transposed(0, 2, 3, 1)
                } else if isPointwise && value.dim(1) == config.encoderConfig.subsamplingConvChannels && value.dim(2) == 1 && value.dim(3) == 1 {
                    value = value.transposed(0, 2, 3, 1)
                } else if !isLayer0 && !isPointwise && value.dim(1) == 1 && value.dim(3) != 1 {
                    value = value.transposed(0, 2, 3, 1)
                }
            }

            // Auto-transpose PyTorch Conv1d [out, in, k] -> MLX [out, k, in] if needed.
            if key.contains(".conv."), key.hasSuffix(".weight"), value.ndim == 3 {
                if key.hasSuffix(".depthwise_conv.weight"), value.dim(1) == 1, value.dim(2) == config.encoderConfig.convKernelSize {
                    value = value.transposed(0, 2, 1)
                } else if (key.hasSuffix(".pointwise_conv1.weight") || key.hasSuffix(".pointwise_conv2.weight")),
                          value.dim(2) == 1, value.dim(1) == config.encoderConfig.hiddenSize {
                    value = value.transposed(0, 2, 1)
                }
            }

            sanitized[key] = value
        }

        return sanitized
    }
}
