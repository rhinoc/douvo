import Foundation
import MLX
import MLXLMCommon
import MLXNN
import Tokenizers

// MARK: - MOSS-Transcribe-Diarize (0.9B) Configuration

struct MossWhisperAudioConfig: Decodable, Sendable {
    let numMelBins: Int
    let dModel: Int
    let encoderLayers: Int
    let encoderAttentionHeads: Int
    let encoderFFNDim: Int
    let maxSourcePositions: Int

    enum CodingKeys: String, CodingKey {
        case numMelBins = "num_mel_bins"
        case dModel = "d_model"
        case encoderLayers = "encoder_layers"
        case encoderAttentionHeads = "encoder_attention_heads"
        case encoderFFNDim = "encoder_ffn_dim"
        case maxSourcePositions = "max_source_positions"
    }

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        numMelBins = try c.decodeIfPresent(Int.self, forKey: .numMelBins) ?? 80
        dModel = try c.decodeIfPresent(Int.self, forKey: .dModel) ?? 1024
        encoderLayers = try c.decodeIfPresent(Int.self, forKey: .encoderLayers) ?? 24
        encoderAttentionHeads = try c.decodeIfPresent(Int.self, forKey: .encoderAttentionHeads) ?? 16
        encoderFFNDim = try c.decodeIfPresent(Int.self, forKey: .encoderFFNDim) ?? 4096
        maxSourcePositions = try c.decodeIfPresent(Int.self, forKey: .maxSourcePositions) ?? 1500
    }
}

struct MossQwen3TextConfig: Decodable, Sendable {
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

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        vocabSize = try c.decodeIfPresent(Int.self, forKey: .vocabSize) ?? 151936
        hiddenSize = try c.decodeIfPresent(Int.self, forKey: .hiddenSize) ?? 1024
        intermediateSize = try c.decodeIfPresent(Int.self, forKey: .intermediateSize) ?? 3072
        numHiddenLayers = try c.decodeIfPresent(Int.self, forKey: .numHiddenLayers) ?? 28
        numAttentionHeads = try c.decodeIfPresent(Int.self, forKey: .numAttentionHeads) ?? 16
        numKeyValueHeads = try c.decodeIfPresent(Int.self, forKey: .numKeyValueHeads) ?? 8
        headDim = try c.decodeIfPresent(Int.self, forKey: .headDim) ?? 128
        rmsNormEps = try c.decodeIfPresent(Float.self, forKey: .rmsNormEps) ?? 1e-6
        ropeTheta = try c.decodeIfPresent(Float.self, forKey: .ropeTheta) ?? 1_000_000
        tieWordEmbeddings = try c.decodeIfPresent(Bool.self, forKey: .tieWordEmbeddings) ?? true
    }
}

struct MossTranscribeDiarizeConfig: Decodable, Sendable {
    let textConfig: MossQwen3TextConfig
    let audioConfig: MossWhisperAudioConfig
    let audioTokenID: Int
    let audioMergeSize: Int
    let adaptorInputDim: Int
    let quantization: Qwen3ASRQuantizationConfig?

    enum CodingKeys: String, CodingKey {
        case textConfig = "text_config"
        case audioConfig = "audio_config"
        case audioTokenID = "audio_token_id"
        case audioMergeSize = "audio_merge_size"
        case adaptorInputDim = "adaptor_input_dim"
        case quantization
        case quantizationConfig = "quantization_config"
    }

    init(from decoder: Swift.Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        textConfig = try c.decode(MossQwen3TextConfig.self, forKey: .textConfig)
        audioConfig = try c.decode(MossWhisperAudioConfig.self, forKey: .audioConfig)
        audioTokenID = try c.decodeIfPresent(Int.self, forKey: .audioTokenID) ?? 151671
        audioMergeSize = try c.decodeIfPresent(Int.self, forKey: .audioMergeSize) ?? 4
        adaptorInputDim = try c.decodeIfPresent(Int.self, forKey: .adaptorInputDim) ?? 4096
        if let q = try c.decodeIfPresent(Qwen3ASRQuantizationConfig.self, forKey: .quantization) {
            quantization = q
        } else {
            quantization = try c.decodeIfPresent(Qwen3ASRQuantizationConfig.self, forKey: .quantizationConfig)
        }
    }
}

// MARK: - Whisper-Medium Audio Encoder

private final class MossWhisperAttention: Module {
    let numHeads: Int
    let headDim: Int
    let scale: Float

    @ModuleInfo(key: "q_proj") var qProj: Linear
    @ModuleInfo(key: "k_proj") var kProj: Linear
    @ModuleInfo(key: "v_proj") var vProj: Linear
    @ModuleInfo(key: "out_proj") var outProj: Linear

    init(config: MossWhisperAudioConfig) {
        self.numHeads = config.encoderAttentionHeads
        self.headDim = config.dModel / config.encoderAttentionHeads
        self.scale = pow(Float(headDim), -0.5)
        self._qProj.wrappedValue = Linear(config.dModel, config.dModel, bias: true)
        self._kProj.wrappedValue = Linear(config.dModel, config.dModel, bias: false)
        self._vProj.wrappedValue = Linear(config.dModel, config.dModel, bias: true)
        self._outProj.wrappedValue = Linear(config.dModel, config.dModel, bias: true)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        let (b, l, _) = (x.dim(0), x.dim(1), x.dim(2))
        let q = qProj(x).reshaped([b, l, numHeads, headDim]).transposed(0, 2, 1, 3)
        let k = kProj(x).reshaped([b, l, numHeads, headDim]).transposed(0, 2, 1, 3)
        let v = vProj(x).reshaped([b, l, numHeads, headDim]).transposed(0, 2, 1, 3)
        let out = MLXFast.scaledDotProductAttention(
            queries: q,
            keys: k,
            values: v,
            scale: scale,
            mask: .none
        )
        return outProj(out.transposed(0, 2, 1, 3).reshaped([b, l, numHeads * headDim]))
    }
}

private final class MossWhisperEncoderLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttn: MossWhisperAttention
    @ModuleInfo(key: "self_attn_layer_norm") var selfAttnLayerNorm: LayerNorm
    @ModuleInfo(key: "fc1") var fc1: Linear
    @ModuleInfo(key: "fc2") var fc2: Linear
    @ModuleInfo(key: "final_layer_norm") var finalLayerNorm: LayerNorm

    init(config: MossWhisperAudioConfig) {
        self._selfAttn.wrappedValue = MossWhisperAttention(config: config)
        self._selfAttnLayerNorm.wrappedValue = LayerNorm(dimensions: config.dModel)
        self._fc1.wrappedValue = Linear(config.dModel, config.encoderFFNDim, bias: true)
        self._fc2.wrappedValue = Linear(config.encoderFFNDim, config.dModel, bias: true)
        self._finalLayerNorm.wrappedValue = LayerNorm(dimensions: config.dModel)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        var h = x + selfAttn(selfAttnLayerNorm(x))
        h = h + fc2(gelu(fc1(finalLayerNorm(h))))
        return h
    }
}

private final class MossWhisperEncoder: Module {
    @ModuleInfo(key: "conv1") var conv1: Conv1d
    @ModuleInfo(key: "conv2") var conv2: Conv1d
    @ModuleInfo(key: "embed_positions") var embedPositions: Embedding
    @ModuleInfo(key: "layers") var layers: [MossWhisperEncoderLayer]
    @ModuleInfo(key: "layer_norm") var layerNorm: LayerNorm

    init(config: MossWhisperAudioConfig) {
        self._conv1.wrappedValue = Conv1d(
            inputChannels: config.numMelBins, outputChannels: config.dModel, kernelSize: 3, stride: 1, padding: 1, bias: true
        )
        self._conv2.wrappedValue = Conv1d(
            inputChannels: config.dModel, outputChannels: config.dModel, kernelSize: 3, stride: 2, padding: 1, bias: true
        )
        self._embedPositions.wrappedValue = Embedding(embeddingCount: config.maxSourcePositions, dimensions: config.dModel)
        self._layers.wrappedValue = (0..<config.encoderLayers).map { _ in MossWhisperEncoderLayer(config: config) }
        self._layerNorm.wrappedValue = LayerNorm(dimensions: config.dModel)
        super.init()
    }

    /// Encodes `[B, 3000, 80]` log-mel spectrograms -> `[B, 1500, 1024]`.
    func callAsFunction(_ mel: MLXArray) -> MLXArray {
        var h = gelu(conv1(mel))
        h = gelu(conv2(h))
        let seqLen = h.dim(1)
        let pos = embedPositions.weight[0..<seqLen]
        h = h + pos.expandedDimensions(axis: 0)
        for layer in layers {
            h = layer(h)
        }
        return layerNorm(h)
    }
}

// MARK: - VQAdaptor (4x Time-Merge Projection: 4096 -> 1024 -> SiLU -> 1024 -> LayerNorm)

private final class MossSiLUModule: Module, UnaryLayer {
    func callAsFunction(_ x: MLXArray) -> MLXArray { silu(x) }
}

private final class MossVQAdaptor: Module {
    let layers: [Module]

    init(inputDim: Int, hiddenSize: Int, normEps: Float) {
        self.layers = [
            Linear(inputDim, hiddenSize, bias: true),
            MossSiLUModule(),
            Linear(hiddenSize, hiddenSize, bias: true),
            LayerNorm(dimensions: hiddenSize, eps: normEps)
        ]
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        var h = x
        for layer in layers {
            if let unary = layer as? UnaryLayer {
                h = unary(h)
            }
        }
        return h
    }
}

// MARK: - Qwen3-0.6B Language Backbone

private final class MossQwen3Attention: Module {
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

    init(config: MossQwen3TextConfig) {
        self.numHeads = config.numAttentionHeads
        self.numKVHeads = config.numKeyValueHeads
        self.headDim = config.headDim
        self.scale = pow(Float(config.headDim), -0.5)

        self._qProj.wrappedValue = Linear(config.hiddenSize, numHeads * headDim, bias: false)
        self._kProj.wrappedValue = Linear(config.hiddenSize, numKVHeads * headDim, bias: false)
        self._vProj.wrappedValue = Linear(config.hiddenSize, numKVHeads * headDim, bias: false)
        self._oProj.wrappedValue = Linear(numHeads * headDim, config.hiddenSize, bias: false)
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

private final class MossQwen3MLP: Module {
    @ModuleInfo(key: "gate_proj") var gateProj: Linear
    @ModuleInfo(key: "up_proj") var upProj: Linear
    @ModuleInfo(key: "down_proj") var downProj: Linear

    init(config: MossQwen3TextConfig) {
        self._gateProj.wrappedValue = Linear(config.hiddenSize, config.intermediateSize, bias: false)
        self._upProj.wrappedValue = Linear(config.hiddenSize, config.intermediateSize, bias: false)
        self._downProj.wrappedValue = Linear(config.intermediateSize, config.hiddenSize, bias: false)
        super.init()
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        downProj(silu(gateProj(x)) * upProj(x))
    }
}

private final class MossQwen3DecoderLayer: Module {
    @ModuleInfo(key: "self_attn") var selfAttn: MossQwen3Attention
    @ModuleInfo(key: "mlp") var mlp: MossQwen3MLP
    @ModuleInfo(key: "input_layernorm") var inputLayernorm: RMSNorm
    @ModuleInfo(key: "post_attention_layernorm") var postAttentionLayernorm: RMSNorm

    init(config: MossQwen3TextConfig) {
        self._selfAttn.wrappedValue = MossQwen3Attention(config: config)
        self._mlp.wrappedValue = MossQwen3MLP(config: config)
        self._inputLayernorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        self._postAttentionLayernorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        super.init()
    }

    func callAsFunction(_ x: MLXArray, cache: KVCacheSimple) -> MLXArray {
        var h = x + selfAttn(inputLayernorm(x), cache: cache)
        h = h + mlp(postAttentionLayernorm(h))
        return h
    }
}

private final class MossQwen3LanguageModel: Module {
    @ModuleInfo(key: "embed_tokens") var embedTokens: Embedding
    @ModuleInfo(key: "layers") var layers: [MossQwen3DecoderLayer]
    @ModuleInfo(key: "norm") var norm: RMSNorm

    init(config: MossQwen3TextConfig) {
        self._embedTokens.wrappedValue = Embedding(embeddingCount: config.vocabSize, dimensions: config.hiddenSize)
        self._layers.wrappedValue = (0..<config.numHiddenLayers).map { _ in MossQwen3DecoderLayer(config: config) }
        self._norm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        super.init()
    }

    func forwardEmbeddings(_ embeddings: MLXArray, caches: [KVCacheSimple]) -> MLXArray {
        var h = embeddings
        for (idx, layer) in layers.enumerated() {
            h = layer(h, cache: caches[idx])
        }
        return embedTokens.asLinear(norm(h))
    }
}

private final class MossRootModel: Module {
    @ModuleInfo(key: "whisper_encoder") var whisperEncoder: MossWhisperEncoder
    @ModuleInfo(key: "vq_adaptor") var vqAdaptor: MossVQAdaptor
    @ModuleInfo(key: "language_model") var languageModel: MossQwen3LanguageModel

    init(config: MossTranscribeDiarizeConfig) {
        self._whisperEncoder.wrappedValue = MossWhisperEncoder(config: config.audioConfig)
        self._vqAdaptor.wrappedValue = MossVQAdaptor(
            inputDim: config.adaptorInputDim,
            hiddenSize: config.textConfig.hiddenSize,
            normEps: config.textConfig.rmsNormEps
        )
        self._languageModel.wrappedValue = MossQwen3LanguageModel(config: config.textConfig)
        super.init()
    }
}

private final class MossContainer: Module {
    @ModuleInfo(key: "model") var model: MossRootModel

    init(config: MossTranscribeDiarizeConfig) {
        self._model.wrappedValue = MossRootModel(config: config)
        super.init()
    }
}

// MARK: - MOSS-Transcribe-Diarize Segment Parser & Dictation Cleaner

struct MossTranscriptSegment: Equatable, Sendable {
    let startSeconds: Double?
    let endSeconds: Double?
    let speaker: String?
    let text: String
}

enum MossTranscriptFormatter {
    private static let timestampRegex = try! NSRegularExpression(pattern: #"\[\d+(?:\.\d+)?\]"#)
    private static let speakerRegex = try! NSRegularExpression(pattern: #"\[S\d+\]"#)
    private static let segmentRegex = try! NSRegularExpression(
        pattern: #"\[(\d+(?:\.\d+)?)\]\s*\[(S\d+)\]\s*([^\n\[]+?)(?:\s*\[(\d+(?:\.\d+)?)\])?(?=\s*\[\d|\s*$)"#
    )

    static func parseSegments(from raw: String) -> [MossTranscriptSegment] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let nsRange = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
        let matches = segmentRegex.matches(in: trimmed, options: [], range: nsRange)
        guard !matches.isEmpty else {
            let cleaned = extractDictationText(from: trimmed)
            return cleaned.isEmpty ? [] : [MossTranscriptSegment(startSeconds: nil, endSeconds: nil, speaker: nil, text: cleaned)]
        }

        var segments: [MossTranscriptSegment] = []
        for match in matches {
            let start = match.range(at: 1).location != NSNotFound
                ? Range(match.range(at: 1), in: trimmed).flatMap { Double(trimmed[$0]) }
                : nil
            let speaker = match.range(at: 2).location != NSNotFound
                ? Range(match.range(at: 2), in: trimmed).map { String(trimmed[$0]) }
                : nil
            let body = match.range(at: 3).location != NSNotFound
                ? Range(match.range(at: 3), in: trimmed).map { String(trimmed[$0]).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
                : ""
            let end = match.range(at: 4).location != NSNotFound
                ? Range(match.range(at: 4), in: trimmed).flatMap { Double(trimmed[$0]) }
                : nil
            if !body.isEmpty {
                segments.append(MossTranscriptSegment(startSeconds: start, endSeconds: end, speaker: speaker, text: body))
            }
        }
        return segments
    }

    /// Strips `[0.11]`, `[S01]`, `[1.03]`, and `<think>...</think>` blocks for clean dictation output.
    static func extractDictationText(from raw: String) -> String {
        var text = raw
        if let thinkEnd = text.range(of: "</think>") {
            text = String(text[thinkEnd.upperBound...])
        }
        let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
        text = timestampRegex.stringByReplacingMatches(in: text, options: [], range: fullRange, withTemplate: " ")
        let r2 = NSRange(text.startIndex..<text.endIndex, in: text)
        text = speakerRegex.stringByReplacingMatches(in: text, options: [], range: r2, withTemplate: " ")

        let lines = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let joined = LocalASRAudioSegmenter.joinSegments(lines)
        return joined.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

// MARK: - High-Level MOSS-Transcribe-Diarize Inference Wrapper

final class MossTranscribeDiarizeModel: @unchecked Sendable {
    static let sampleRate = 16_000
    static let chunkSamples = 480_000 // 30s
    static let hopLength = 160
    static let whisperEncoderStride = 2
    static let audioTokensPerSecond: Double = 12.5
    static let timeMarkerEverySeconds = 2

    static let defaultChinesePrompt =
        "请将音频转写为文本，每一段需以起始时间戳和说话人编号（[S01]、[S02]、[S03]…）开头，正文为对应的语音内容，并在段末标注结束时间戳，以清晰标明该段语音范围。"

    let config: MossTranscribeDiarizeConfig
    private let root: MossContainer
    private let tokenizer: any Tokenizers.Tokenizer
    private let frontend: Qwen3ASRAudioFrontend
    private let digitTokenIDs: [Character: Int]
    private let eosTokenIDs: Set<Int>

    private init(
        config: MossTranscribeDiarizeConfig,
        root: MossContainer,
        tokenizer: any Tokenizers.Tokenizer,
        digitTokenIDs: [Character: Int],
        eosTokenIDs: Set<Int>
    ) {
        self.config = config
        self.root = root
        self.tokenizer = tokenizer
        self.frontend = Qwen3ASRAudioFrontend(nMels: config.audioConfig.numMelBins)
        self.digitTokenIDs = digitTokenIDs
        self.eosTokenIDs = eosTokenIDs
    }

    static func load(from directory: URL) async throws -> MossTranscribeDiarizeModel {
        let configURL = directory.appendingPathComponent("config.json")
        let configData = try Data(contentsOf: configURL)
        let config = try JSONDecoder().decode(MossTranscribeDiarizeConfig.self, from: configData)

        let tokenizerDir = try Qwen3ASRModel.ensureTokenizerDirectory(for: directory)
        let tokenizer = try await AutoTokenizer.from(modelFolder: tokenizerDir)

        var digitIDs: [Character: Int] = [:]
        for ch in "0123456789" {
            let ids = tokenizer.encode(text: String(ch), addSpecialTokens: false)
            if let first = ids.first {
                digitIDs[ch] = first
            }
        }
        var eosIDs: Set<Int> = [151645, 151643]
        if let eos = tokenizer.eosTokenId {
            eosIDs.insert(eos)
        }

        let rawWeights = try loadAllSafetensors(in: directory)
        let sanitized = sanitizeWeights(rawWeights, config: config)

        let root = MossContainer(config: config)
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

        return MossTranscribeDiarizeModel(
            config: config,
            root: root,
            tokenizer: tokenizer,
            digitTokenIDs: digitIDs,
            eosTokenIDs: eosIDs
        )
    }

    /// Computes `[N_audio_tokens, hidden_size]` projected audio features across arbitrary-length audio
    /// (natively supporting long-form audio in 30s Whisper chunks, merged in sequence).
    func encodeAudioFeatures(samples: [Float]) -> (features: MLXArray, totalAudioTokens: Int) {
        let limited = Qwen3ASRAudioFrontend.applySoftLimiter(samples)
        let mergeSize = config.audioMergeSize
        let strideSamples = Self.hopLength * Self.whisperEncoderStride * mergeSize // 1280 samples per audio token

        var parts: [MLXArray] = []
        var totalTokens = 0
        var offset = 0

        while offset < limited.count {
            let end = min(offset + Self.chunkSamples, limited.count)
            let chunkCount = end - offset
            let tokenLen = max(1, (chunkCount - 1) / strideSamples + 1)

            var padded = [Float](repeating: 0, count: Self.chunkSamples)
            for i in 0..<chunkCount {
                padded[i] = limited[offset + i]
            }

            let mel = frontend.computeLogMelSpectrogram(MLXArray(padded)) // [3000, 80]
            let melBatched = mel.expandedDimensions(axis: 0) // [1, 3000, 80]
            let whisperOut = root.model.whisperEncoder(melBatched) // [1, 1500, 1024]
            let validFrames = min(whisperOut.dim(1), tokenLen * mergeSize)
            let trimmedFrames = (validFrames / mergeSize) * mergeSize
            if trimmedFrames > 0 {
                parts.append(whisperOut[0, 0..<trimmedFrames, 0...])
                totalTokens += trimmedFrames / mergeSize
            }
            offset = end
        }

        guard !parts.isEmpty else {
            return (MLXArray.zeros([1, config.textConfig.hiddenSize], type: Float.self), 1)
        }

        let concatWhisper = parts.count == 1 ? parts[0] : MLX.concatenated(parts, axis: 0) // [T_total, 1024]
        let tTrim = (concatWhisper.dim(0) / mergeSize) * mergeSize
        let merged = concatWhisper[0..<tTrim, 0...].reshaped([1, tTrim / mergeSize, config.audioConfig.dModel * mergeSize])
        let adapted = root.model.vqAdaptor(merged)[0] // [N_tokens, 1024]
        eval(adapted)
        return (adapted, adapted.dim(0))
    }

    func transcribe(
        samples: [Float],
        hotwords: [String] = [],
        maxTokens: Int = 1024,
        repetitionPenalty: Float = 1.05,
        coldTailRecall: (@Sendable (String) -> [String])? = nil,
        isCancelled: (@Sendable () -> Bool)? = nil
    ) -> LocalASRTranscriptionOutput {
        let startTime = CFAbsoluteTimeGetCurrent()
        let audioDuration = Double(samples.count) / Double(Self.sampleRate)
        guard !samples.isEmpty else {
            return LocalASRTranscriptionOutput(
                text: "",
                audioDurationSeconds: 0,
                inferenceDurationMs: 0,
                tokenCount: 0
            )
        }

        // Encode audio ONCE so Pass 2 (if triggered by cold-tail hotword recall) reuses exact features.
        let (audioFeatures, numAudioTokens) = encodeAudioFeatures(samples: samples)
        if isCancelled?() == true {
            return LocalASRTranscriptionOutput(
                text: "",
                audioDurationSeconds: audioDuration,
                inferenceDurationMs: Int(((CFAbsoluteTimeGetCurrent() - startTime) * 1000).rounded()),
                tokenCount: 0
            )
        }

        let pass1 = decodeFromAudioFeatures(
            audioFeatures: audioFeatures,
            numAudioTokens: numAudioTokens,
            hotwords: hotwords,
            maxTokens: maxTokens,
            repetitionPenalty: repetitionPenalty,
            isCancelled: isCancelled
        )

        var finalText = pass1.text
        var totalTokens = pass1.tokenCount
        var usedTwoPass = false
        var recalledHotwords: [String] = []

        if isCancelled?() != true,
           let coldTailRecall,
           !pass1.text.isEmpty
        {
            let recalled = coldTailRecall(pass1.text)
            if !recalled.isEmpty {
                let lowerPass1 = pass1.text.lowercased()
                let keptPass1 = hotwords.filter { !$0.isEmpty && lowerPass1.contains($0.lowercased()) }
                let pass2Hotwords = Array((recalled + keptPass1).prefix(16))

                let pass2 = decodeFromAudioFeatures(
                    audioFeatures: audioFeatures,
                    numAudioTokens: numAudioTokens,
                    hotwords: pass2Hotwords,
                    maxTokens: maxTokens,
                    repetitionPenalty: repetitionPenalty,
                    isCancelled: isCancelled
                )
                if !pass2.text.isEmpty {
                    finalText = pass2.text
                    totalTokens += pass2.tokenCount
                    usedTwoPass = true
                    recalledHotwords = recalled
                }
            }
        }

        let elapsedMs = Int(((CFAbsoluteTimeGetCurrent() - startTime) * 1000).rounded())
        return Qwen3ASRTranscriptionOutput(
            text: finalText,
            language: nil,
            promptTokens: numAudioTokens,
            generationTokens: totalTokens,
            durationMilliseconds: elapsedMs,
            usedTwoPass: usedTwoPass,
            recalledHotwords: recalledHotwords,
            cachedWindowHits: 0
        )
    }

    private func decodeFromAudioFeatures(
        audioFeatures: MLXArray,
        numAudioTokens: Int,
        hotwords: [String],
        maxTokens: Int,
        repetitionPenalty: Float,
        isCancelled: (@Sendable () -> Bool)?
    ) -> (text: String, tokenCount: Int) {
        let promptText: String
        if hotwords.isEmpty {
            promptText = Self.defaultChinesePrompt
        } else {
            promptText = Self.defaultChinesePrompt + "热词提示：" + hotwords.joined(separator: ", ")
        }

        let beforeAudio = "<|im_start|>system\nYou are a helpful assistant.<|im_end|>\n<|im_start|>user\n<|audio_start|>"
        let afterAudio = "<|audio_end|>\n\(promptText)<|im_end|>\n<|im_start|>assistant\n"

        let beforeIDs = tokenizer.encode(text: beforeAudio, addSpecialTokens: false)
        let audioSpanIDs = buildAudioSpanIDs(audioSeqLen: numAudioTokens)
        let afterIDs = tokenizer.encode(text: afterAudio, addSpecialTokens: false)

        let inputIDs = beforeIDs + audioSpanIDs + afterIDs
        let inputIDsArray = MLXArray(inputIDs.map(Int32.init), [1, inputIDs.count])

        // Embed prompt text and splice `audioFeatures` into `<|audio_pad|>` positions cleanly
        // (preserving 2s digit anchor token embeddings in between).
        let textEmbeds = root.model.languageModel.embedTokens(inputIDsArray)[0] // [seqLen, hidden]
        let combinedEmbeds = spliceAudioFeatures(
            textEmbeds: textEmbeds,
            inputIDs: inputIDs,
            audioFeatures: audioFeatures.asType(textEmbeds.dtype)
        ).expandedDimensions(axis: 0) // [1, seqLen, hidden]

        let caches = (0..<config.textConfig.numHiddenLayers).map { _ in KVCacheSimple() }
        let prefillLogits = root.model.languageModel.forwardEmbeddings(combinedEmbeds, caches: caches)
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
            if eosTokenIDs.contains(nextToken) {
                break
            }
            generated.append(nextToken)

            let stepEmbed = root.model.languageModel.embedTokens(MLXArray([Int32(nextToken)], [1, 1]))
            let stepLogits = root.model.languageModel.forwardEmbeddings(stepEmbed, caches: caches)
            lastLogits = stepLogits[0, -1, 0...]
            eval(lastLogits)
        }

        let rawText = tokenizer.decode(tokens: generated, skipSpecialTokens: true)
        let cleaned = MossTranscriptFormatter.extractDictationText(from: rawText)
        return (cleaned, generated.count)
    }

    private func buildAudioSpanIDs(audioSeqLen: Int) -> [Int] {
        guard audioSeqLen > 0 else { return [] }
        let audioID = config.audioTokenID
        let tokensPerMarker = Int(Self.audioTokensPerSecond * Double(Self.timeMarkerEverySeconds))
        guard tokensPerMarker > 0, !digitTokenIDs.isEmpty else {
            return Array(repeating: audioID, count: audioSeqLen)
        }

        let duration = Double(audioSeqLen) / Self.audioTokensPerSecond
        let maxSec = Int(duration)
        var output: [Int] = []
        output.reserveCapacity(audioSeqLen + maxSec)
        var consumed = 0

        if maxSec >= Self.timeMarkerEverySeconds {
            var sec = Self.timeMarkerEverySeconds
            while sec <= maxSec {
                let pos = (sec / Self.timeMarkerEverySeconds) * tokensPerMarker
                let segmentLen = pos - consumed
                if segmentLen > 0 {
                    output.append(contentsOf: repeatElement(audioID, count: segmentLen))
                    consumed += segmentLen
                }
                for ch in String(sec) {
                    if let dID = digitTokenIDs[ch] {
                        output.append(dID)
                    }
                }
                sec += Self.timeMarkerEverySeconds
            }
        }

        let remainder = audioSeqLen - consumed
        if remainder > 0 {
            output.append(contentsOf: repeatElement(audioID, count: remainder))
        }
        return output
    }

    private func spliceAudioFeatures(
        textEmbeds: MLXArray,
        inputIDs: [Int],
        audioFeatures: MLXArray
    ) -> MLXArray {
        let audioID = config.audioTokenID
        var segments: [MLXArray] = []
        var textStart = 0
        var audioCursor = 0
        var i = 0

        while i < inputIDs.count {
            if inputIDs[i] == audioID {
                if i > textStart {
                    segments.append(textEmbeds[textStart..<i, 0...])
                }
                var runEnd = i
                while runEnd < inputIDs.count && inputIDs[runEnd] == audioID {
                    runEnd += 1
                }
                let runLen = runEnd - i
                let available = max(0, audioFeatures.dim(0) - audioCursor)
                let takeLen = min(runLen, available)
                if takeLen > 0 {
                    segments.append(audioFeatures[audioCursor..<(audioCursor + takeLen), 0...])
                    audioCursor += takeLen
                }
                if takeLen < runLen {
                    segments.append(textEmbeds[(i + takeLen)..<runEnd, 0...])
                }
                textStart = runEnd
                i = runEnd
            } else {
                i += 1
            }
        }
        if textStart < inputIDs.count {
            segments.append(textEmbeds[textStart..<inputIDs.count, 0...])
        }
        return segments.count == 1 ? segments[0] : MLX.concatenated(segments, axis: 0)
    }

    private static func loadAllSafetensors(in directory: URL) throws -> [String: MLXArray] {
        let fm = FileManager.default
        let files = try fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "safetensors" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !files.isEmpty else {
            throw NSError(
                domain: "Douvo.MossTranscribe",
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
        config: MossTranscribeDiarizeConfig
    ) -> [String: MLXArray] {
        var sanitized: [String: MLXArray] = [:]
        sanitized.reserveCapacity(weights.count)

        for (rawKey, rawValue) in weights {
            if rawKey == "lm_head.weight" {
                continue
            }
            var key = rawKey
            // Normalize `vanch007/mlx-MOSS-Transcribe-Diarize-*` double `.layers.layers.` key path.
            if key.hasPrefix("model.vq_adaptor.layers.layers.") {
                key = key.replacingOccurrences(of: "model.vq_adaptor.layers.layers.", with: "model.vq_adaptor.layers.")
            }

            var value = rawValue
            // Auto-transpose PyTorch Conv1d [out, in, k] -> MLX [out, k, in] for Whisper conv1/conv2.
            if key == "model.whisper_encoder.conv1.weight", value.ndim == 3,
               value.dim(1) == config.audioConfig.numMelBins, value.dim(2) == 3 {
                value = value.transposed(0, 2, 1)
            } else if key == "model.whisper_encoder.conv2.weight", value.ndim == 3,
                      value.dim(1) == config.audioConfig.dModel, value.dim(2) == 3 {
                value = value.transposed(0, 2, 1)
            }

            sanitized[key] = value
        }

        return sanitized
    }
}
