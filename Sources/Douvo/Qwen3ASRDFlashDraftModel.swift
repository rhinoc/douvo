import Foundation
import MLX
import MLXLMCommon
import MLXNN

// MARK: - DFlash Configuration

struct Qwen3ASRDFlashConfig: Sendable, Equatable {
    let modelType: String
    let hiddenSize: Int
    let targetHiddenSize: Int
    let intermediateSize: Int
    let numHiddenLayers: Int
    let numAttentionHeads: Int
    let numKeyValueHeads: Int
    let headDim: Int
    let rmsNormEps: Float
    let ropeTheta: Float
    let vocabSize: Int
    let draftVocabSize: Int?
    let blockSize: Int
    let maskTokenID: Int
    let auxLayerIDs: [Int]
    let sampleFromAnchor: Bool
    let slidingWindowNonCausal: Bool
    let layerTypes: [String]
    let slidingWindow: Int?
    let quantization: Qwen3ASRQuantizationConfig?

    var numSpeculativeTokens: Int {
        sampleFromAnchor ? blockSize : max(1, blockSize - 1)
    }

    func isCausal(layerIndex: Int) -> Bool {
        guard layerIndex < layerTypes.count else {
            return false
        }
        if layerTypes[layerIndex] == "sliding_attention" {
            return !slidingWindowNonCausal
        }
        return false
    }

    func validateCompatibility(with targetConfig: Qwen3TextConfig) throws {
        guard targetHiddenSize == targetConfig.hiddenSize else {
            throw NSError(
                domain: "Douvo.LocalASR.DFlash",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "DFlash draft targetHiddenSize (\(targetHiddenSize)) does not match target model hiddenSize (\(targetConfig.hiddenSize))."]
            )
        }
        guard !auxLayerIDs.isEmpty else {
            throw NSError(
                domain: "Douvo.LocalASR.DFlash",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "DFlash draft config has empty aux_hidden_state_layer_ids."]
            )
        }
        for layerID in auxLayerIDs {
            guard layerID >= 0 && layerID < targetConfig.numHiddenLayers else {
                throw NSError(
                    domain: "Douvo.LocalASR.DFlash",
                    code: 3,
                    userInfo: [NSLocalizedDescriptionKey: "DFlash aux layer ID \(layerID) is out of range for target model with \(targetConfig.numHiddenLayers) layers."]
                )
            }
        }
    }

    static func decode(from data: Data) throws -> Qwen3ASRDFlashConfig {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(
                domain: "Douvo.LocalASR.DFlash",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Invalid DFlash config.json root object."]
            )
        }

        // Speculators format nests Qwen3 layer parameters under `transformer_layer_config`;
        // z-lab format places them directly at the top level.
        let layerCfg = (root["transformer_layer_config"] as? [String: Any]) ?? root
        let dflashCfg = root["dflash_config"] as? [String: Any]

        let modelType = (root["speculators_model_type"] as? String)
            ?? (root["model_type"] as? String)
            ?? "dflash"

        let hiddenSize = intValue(layerCfg["hidden_size"]) ?? 2048
        let targetHiddenSize = intValue(root["target_hidden_size"]) ?? hiddenSize
        let intermediateSize = intValue(layerCfg["intermediate_size"]) ?? 6144
        let numHiddenLayers = intValue(layerCfg["num_hidden_layers"]) ?? 5
        let numAttentionHeads = intValue(layerCfg["num_attention_heads"]) ?? 16
        let numKeyValueHeads = intValue(layerCfg["num_key_value_heads"]) ?? 8
        let headDim = intValue(layerCfg["head_dim"]) ?? (hiddenSize / max(1, numAttentionHeads))
        let rmsNormEps = floatValue(layerCfg["rms_norm_eps"]) ?? 1e-6

        let ropeParams = layerCfg["rope_parameters"] as? [String: Any]
        let ropeTheta = floatValue(ropeParams?["rope_theta"])
            ?? floatValue(layerCfg["rope_theta"])
            ?? 1_000_000.0

        let vocabSize = intValue(layerCfg["vocab_size"]) ?? 151_936
        let draftVocabSize = intValue(root["draft_vocab_size"])
        let blockSize = max(2, intValue(root["block_size"]) ?? 8)
        let maskTokenID = intValue(root["mask_token_id"])
            ?? intValue(dflashCfg?["mask_token_id"])
            ?? 151_705

        let auxLayerIDs = intArrayValue(root["aux_hidden_state_layer_ids"])
            ?? intArrayValue(dflashCfg?["target_layer_ids"])
            ?? [2, 14, 25]

        let sampleFromAnchor = (root["sample_from_anchor"] as? Bool) ?? false
        let slidingWindowNonCausal = (root["sliding_window_non_causal"] as? Bool) ?? false
        let layerTypes = (layerCfg["layer_types"] as? [String]) ?? []
        let slidingWindow = intValue(layerCfg["sliding_window"])

        var quantization: Qwen3ASRQuantizationConfig?
        if let qObj = (root["quantization"] as? [String: Any]) ?? (root["quantization_config"] as? [String: Any]),
           let groupSize = intValue(qObj["group_size"]),
           let bits = intValue(qObj["bits"]) {
            quantization = Qwen3ASRQuantizationConfig(groupSize: groupSize, bits: bits)
        }

        return Qwen3ASRDFlashConfig(
            modelType: modelType,
            hiddenSize: hiddenSize,
            targetHiddenSize: targetHiddenSize,
            intermediateSize: intermediateSize,
            numHiddenLayers: numHiddenLayers,
            numAttentionHeads: numAttentionHeads,
            numKeyValueHeads: numKeyValueHeads,
            headDim: headDim,
            rmsNormEps: rmsNormEps,
            ropeTheta: ropeTheta,
            vocabSize: vocabSize,
            draftVocabSize: draftVocabSize,
            blockSize: blockSize,
            maskTokenID: maskTokenID,
            auxLayerIDs: auxLayerIDs,
            sampleFromAnchor: sampleFromAnchor,
            slidingWindowNonCausal: slidingWindowNonCausal,
            layerTypes: layerTypes,
            slidingWindow: slidingWindow,
            quantization: quantization
        )
    }

    private static func intValue(_ any: Any?) -> Int? {
        if let n = any as? Int { return n }
        if let n = any as? NSNumber { return n.intValue }
        return nil
    }

    private static func floatValue(_ any: Any?) -> Float? {
        if let f = any as? Float { return f }
        if let d = any as? Double { return Float(d) }
        if let n = any as? NSNumber { return n.floatValue }
        return nil
    }

    private static func intArrayValue(_ any: Any?) -> [Int]? {
        guard let arr = any as? [Any] else { return nil }
        let ints = arr.compactMap(intValue)
        return ints.count == arr.count && !ints.isEmpty ? ints : nil
    }
}

// MARK: - Context KV Cache

/// Step-allocated per-layer context KV cache for DFlash.
/// Stores ONLY target-confirmed context K/V projections so draft block K/V remain ephemeral.
final class DFlashContextKVCache {
    private static let step = 256

    private var keysBuffer: MLXArray?
    private var valuesBuffer: MLXArray?
    private(set) var offset: Int = 0
    private let slidingWindow: Int?

    init(slidingWindow: Int? = nil) {
        self.slidingWindow = slidingWindow
    }

    func append(keys: MLXArray, values: MLXArray) {
        let newCount = keys.dim(2)
        guard newCount > 0 else { return }

        let prevOffset = offset
        let required = prevOffset + newCount

        if keysBuffer == nil || required > keysBuffer!.dim(2) {
            let batch = keys.dim(0)
            let kvHeads = keys.dim(1)
            let headDim = keys.dim(3)
            let newSteps = ((Self.step + newCount - 1) / Self.step) * Self.step
            let newK = MLXArray.zeros([batch, kvHeads, newSteps, headDim], dtype: keys.dtype)
            let newV = MLXArray.zeros([batch, kvHeads, newSteps, headDim], dtype: values.dtype)

            if let existingK = keysBuffer, let existingV = valuesBuffer {
                if prevOffset % Self.step != 0 {
                    keysBuffer = MLX.concatenated([existingK[0..., 0..., 0..<prevOffset, 0...], newK], axis: 2)
                    valuesBuffer = MLX.concatenated([existingV[0..., 0..., 0..<prevOffset, 0...], newV], axis: 2)
                } else {
                    keysBuffer = MLX.concatenated([existingK, newK], axis: 2)
                    valuesBuffer = MLX.concatenated([existingV, newV], axis: 2)
                }
            } else {
                keysBuffer = newK
                valuesBuffer = newV
            }
        }

        keysBuffer![0..., 0..., prevOffset..<required, 0...] = keys
        valuesBuffer![0..., 0..., prevOffset..<required, 0...] = values
        offset = required
    }

    func currentKV() -> (keys: MLXArray, values: MLXArray)? {
        guard offset > 0, let keysBuffer, let valuesBuffer else {
            return nil
        }
        let start: Int
        if let slidingWindow, offset > slidingWindow {
            start = offset - slidingWindow
        } else {
            start = 0
        }
        return (
            keysBuffer[0..., 0..., start..<offset, 0...],
            valuesBuffer[0..., 0..., start..<offset, 0...]
        )
    }
}

// MARK: - DFlash Transformer Layers

private final class Qwen3ASRDFlashAttention: Module {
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

    init(_ config: Qwen3ASRDFlashConfig) {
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

    func appendContextKV(_ normedContext: MLXArray, cache: DFlashContextKVCache) {
        let batch = normedContext.dim(0)
        let seqLen = normedContext.dim(1)
        var kCtx = kNorm(kProj(normedContext).reshaped(batch, seqLen, numKvHeads, headDim))
            .transposed(0, 2, 1, 3)
        let vCtx = vProj(normedContext)
            .reshaped(batch, seqLen, numKvHeads, headDim)
            .transposed(0, 2, 1, 3)
        kCtx = rope(kCtx, offset: cache.offset)
        cache.append(keys: kCtx, values: vCtx)
    }

    func forwardBlock(
        _ normedBlock: MLXArray,
        cache: DFlashContextKVCache,
        isCausal: Bool
    ) -> MLXArray {
        let batch = normedBlock.dim(0)
        let seqLen = normedBlock.dim(1)
        let positionOffset = cache.offset

        var q = qNorm(qProj(normedBlock).reshaped(batch, seqLen, numHeads, headDim))
            .transposed(0, 2, 1, 3)
        var kBlock = kNorm(kProj(normedBlock).reshaped(batch, seqLen, numKvHeads, headDim))
            .transposed(0, 2, 1, 3)
        let vBlock = vProj(normedBlock)
            .reshaped(batch, seqLen, numKvHeads, headDim)
            .transposed(0, 2, 1, 3)

        q = rope(q, offset: positionOffset)
        kBlock = rope(kBlock, offset: positionOffset)

        let kAll: MLXArray
        let vAll: MLXArray
        if let cached = cache.currentKV() {
            kAll = MLX.concatenated([cached.keys, kBlock], axis: 2)
            vAll = MLX.concatenated([cached.values, vBlock], axis: 2)
        } else {
            kAll = kBlock
            vAll = vBlock
        }

        let maskMode: MLXFast.ScaledDotProductAttentionMaskMode = isCausal ? .causal : .none
        let output = MLXFast.scaledDotProductAttention(
            queries: q,
            keys: kAll,
            values: vAll,
            scale: scale,
            mask: maskMode
        ).transposed(0, 2, 1, 3).reshaped(batch, seqLen, -1)

        return oProj(output)
    }
}

private final class Qwen3ASRDFlashMLP: Module {
    @ModuleInfo(key: "gate_proj") var gateProj: Linear
    @ModuleInfo(key: "up_proj") var upProj: Linear
    @ModuleInfo(key: "down_proj") var downProj: Linear

    init(_ config: Qwen3ASRDFlashConfig) {
        _gateProj.wrappedValue = Linear(config.hiddenSize, config.intermediateSize, bias: false)
        _upProj.wrappedValue = Linear(config.hiddenSize, config.intermediateSize, bias: false)
        _downProj.wrappedValue = Linear(config.intermediateSize, config.hiddenSize, bias: false)
    }

    func callAsFunction(_ x: MLXArray) -> MLXArray {
        downProj(silu(gateProj(x)) * upProj(x))
    }
}

private final class Qwen3ASRDFlashLayer: Module {
    let isCausal: Bool

    @ModuleInfo(key: "self_attn") var selfAttn: Qwen3ASRDFlashAttention
    @ModuleInfo(key: "mlp") var mlp: Qwen3ASRDFlashMLP
    @ModuleInfo(key: "input_layernorm") var inputLayernorm: RMSNorm
    @ModuleInfo(key: "post_attention_layernorm") var postAttentionLayernorm: RMSNorm

    init(_ config: Qwen3ASRDFlashConfig, layerIndex: Int) {
        self.isCausal = config.isCausal(layerIndex: layerIndex)
        _selfAttn.wrappedValue = Qwen3ASRDFlashAttention(config)
        _mlp.wrappedValue = Qwen3ASRDFlashMLP(config)
        _inputLayernorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        _postAttentionLayernorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
    }

    func appendContextKV(_ normedContext: MLXArray, cache: DFlashContextKVCache) {
        selfAttn.appendContextKV(normedContext, cache: cache)
    }

    func forwardBlock(_ hiddenStates: MLXArray, cache: DFlashContextKVCache) -> MLXArray {
        let h = hiddenStates + selfAttn.forwardBlock(
            inputLayernorm(hiddenStates),
            cache: cache,
            isCausal: isCausal
        )
        return h + mlp(postAttentionLayernorm(h))
    }
}

// MARK: - DFlash Draft Model

final class Qwen3ASRDFlashDraftModel: Module, @unchecked Sendable {
    let config: Qwen3ASRDFlashConfig
    let auxLayerIDSet: Set<Int>

    @ModuleInfo(key: "fc") private var fc: Linear
    @ModuleInfo(key: "hidden_norm") private var hiddenNorm: RMSNorm
    @ModuleInfo(key: "layers") private var layers: [Qwen3ASRDFlashLayer]
    @ModuleInfo(key: "norm") private var norm: RMSNorm
    @ModuleInfo(key: "lm_head") private var lmHead: Linear?

    /// Non-Module holder so `MLXNN.Module` parameter reflection (`update(verify: .all)`)
    /// does not treat the `d2t` offset lookup table as a trainable/quantizable parameter.
    private final class RuntimeBuffers: @unchecked Sendable {
        var draftToTargetOffset: MLXArray?
    }

    private let runtimeBuffers = RuntimeBuffers()
    private var computeDType: DType = .bfloat16

    init(_ config: Qwen3ASRDFlashConfig, hasDedicatedLMHead: Bool) {
        self.config = config
        self.auxLayerIDSet = Set(config.auxLayerIDs)
        let fcInputDim = config.auxLayerIDs.count * config.targetHiddenSize
        _fc.wrappedValue = Linear(fcInputDim, config.hiddenSize, bias: false)
        _hiddenNorm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        _layers.wrappedValue = (0..<config.numHiddenLayers).map { idx in
            Qwen3ASRDFlashLayer(config, layerIndex: idx)
        }
        _norm.wrappedValue = RMSNorm(dimensions: config.hiddenSize, eps: config.rmsNormEps)
        if hasDedicatedLMHead, let draftVocab = config.draftVocabSize {
            _lmHead.wrappedValue = Linear(config.hiddenSize, draftVocab, bias: false)
        } else {
            _lmHead.wrappedValue = nil
        }
    }

    func makeCaches() -> [DFlashContextKVCache] {
        (0..<config.numHiddenLayers).map { _ in
            DFlashContextKVCache(slidingWindow: config.slidingWindow)
        }
    }

    /// Projects newly confirmed target auxiliary hidden states and appends them to the draft context KV caches.
    func appendContext(auxHiddenStates: [MLXArray], caches: [DFlashContextKVCache]) {
        guard !auxHiddenStates.isEmpty, auxHiddenStates[0].dim(1) > 0 else { return }
        let concat: MLXArray
        if auxHiddenStates.count == 1 {
            concat = auxHiddenStates[0]
        } else {
            concat = MLX.concatenated(auxHiddenStates, axis: -1)
        }
        let projected = hiddenNorm(fc(concat.asType(computeDType)))
        for (i, layer) in layers.enumerated() {
            layer.appendContextKV(projected, cache: caches[i])
        }
    }

    /// Proposes `config.numSpeculativeTokens` candidate token IDs (in target vocabulary space)
    /// in a single non-autoregressive block forward pass.
    func proposeTokens(
        anchorTokenID: Int,
        caches: [DFlashContextKVCache],
        targetEmbedTokens: Embedding,
        targetLMHead: Linear?
    ) -> [Int] {
        let blockSize = config.blockSize
        var blockIDs = [Int32](repeating: Int32(config.maskTokenID), count: blockSize)
        blockIDs[0] = Int32(anchorTokenID)
        let blockInput = MLXArray(blockIDs).expandedDimensions(axis: 0) // [1, blockSize]

        var h = targetEmbedTokens(blockInput).asType(computeDType)
        for (i, layer) in layers.enumerated() {
            h = layer.forwardBlock(h, cache: caches[i])
        }
        h = norm(h)

        let proposalHidden: MLXArray
        if config.sampleFromAnchor {
            proposalHidden = h
        } else {
            proposalHidden = h[0..., 1..<blockSize, 0...]
        }

        let tokenIDs: MLXArray
        if let lmHead {
            let logits = lmHead(proposalHidden)
            let draftIDs = logits.argMax(axis: -1).reshaped(-1)
            if let d2t = runtimeBuffers.draftToTargetOffset {
                tokenIDs = draftIDs.asType(.int32) + d2t[draftIDs].asType(.int32)
            } else {
                tokenIDs = draftIDs.asType(.int32)
            }
        } else {
            let logits: MLXArray
            if let targetLMHead {
                logits = targetLMHead(proposalHidden)
            } else {
                logits = targetEmbedTokens.asLinear(proposalHidden)
            }
            tokenIDs = logits.argMax(axis: -1).reshaped(-1).asType(.int32)
        }

        return tokenIDs.asArray(Int32.self).map(Int.init)
    }

    // MARK: - Loading

    /// Loads a DFlash draft checkpoint from `draftDir`.
    /// When `runtimeQuantizeBits` (e.g. 8 or 4) is provided and the checkpoint is unquantized (BF16/FP16),
    /// linear layers are quantized in-memory via MLX to cut unified memory usage and bandwidth with
    /// zero impact on verified output accuracy.
    static func load(
        from draftDir: URL,
        runtimeQuantizeBits: Int? = 8
    ) throws -> Qwen3ASRDFlashDraftModel {
        let configURL = draftDir.appendingPathComponent("config.json")
        let configData = try Data(contentsOf: configURL)
        let config = try Qwen3ASRDFlashConfig.decode(from: configData)

        let files = try FileManager.default.contentsOfDirectory(
            at: draftDir,
            includingPropertiesForKeys: nil
        )
        let safetensorFiles = files
            .filter { $0.pathExtension == "safetensors" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        guard !safetensorFiles.isEmpty else {
            throw NSError(
                domain: "Douvo.LocalASR.DFlash",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "No .safetensors weights found in \(draftDir.path)"]
            )
        }

        var rawWeights: [String: MLXArray] = [:]
        for file in safetensorFiles {
            let loaded = try MLX.loadArrays(url: file)
            rawWeights.merge(loaded) { _, new in new }
        }

        var sanitized: [String: MLXArray] = [:]
        sanitized.reserveCapacity(rawWeights.count)
        var d2tArray: MLXArray?

        for (rawKey, value) in rawWeights {
            if rawKey == "t2d" || rawKey.hasSuffix(".t2d") {
                continue
            }
            if rawKey == "d2t" || rawKey.hasSuffix(".d2t") || rawKey == "draft_id_to_target_id" {
                d2tArray = value.asType(.int32)
                continue
            }
            var key = rawKey
            if key.hasPrefix("model.") {
                key = String(key.dropFirst("model.".count))
            }
            sanitized[key] = value
        }

        let hasDedicatedLMHead = sanitized["lm_head.weight"] != nil
        let draftModel = Qwen3ASRDFlashDraftModel(config, hasDedicatedLMHead: hasDedicatedLMHead)
        draftModel.runtimeBuffers.draftToTargetOffset = d2tArray
        if let normWeight = sanitized["hidden_norm.weight"] ?? sanitized["norm.weight"] {
            draftModel.computeDType = normWeight.dtype
        }

        if let quant = config.quantization {
            MLXNN.quantize(model: draftModel) { path, _ in
                if sanitized["\(path).scales"] != nil {
                    return (quant.groupSize, quant.bits, .affine)
                }
                return nil
            }
        }

        try draftModel.update(parameters: ModuleParameters.unflattened(sanitized), verify: .all)

        if config.quantization == nil, let bits = runtimeQuantizeBits, (bits == 4 || bits == 8) {
            MLXNN.quantize(model: draftModel, groupSize: 64, bits: bits)
        }

        eval(draftModel)
        if let d2t = draftModel.runtimeBuffers.draftToTargetOffset {
            eval(d2t)
        }
        return draftModel
    }

    /// Maps an integer draft vocabulary index through an offset table (`target = draft + offset[draft]`).
    static func mapDraftTokenID(_ draftID: Int, offsetTable: [Int]) -> Int {
        guard draftID >= 0 && draftID < offsetTable.count else { return draftID }
        return draftID + offsetTable[draftID]
    }
}
