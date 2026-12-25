import XCTest
@testable import Douvo

final class LocalQwen3ASRTests: XCTestCase {
    func testDecodesNestedThinkerConfig() throws {
        let json = """
        {
          "model_type": "qwen3_asr",
          "quantization": { "group_size": 64, "bits": 8, "mode": "affine" },
          "support_languages": ["Chinese", "English", "Cantonese"],
          "thinker_config": {
            "audio_start_token_id": 151669,
            "audio_end_token_id": 151670,
            "audio_token_id": 151676,
            "audio_config": {
              "num_mel_bins": 128,
              "encoder_layers": 18,
              "encoder_attention_heads": 14,
              "encoder_ffn_dim": 3584,
              "d_model": 896,
              "output_dim": 1024,
              "n_window": 50,
              "n_window_infer": 800,
              "downsample_hidden_size": 480
            },
            "text_config": {
              "vocab_size": 151936,
              "hidden_size": 1024,
              "intermediate_size": 3072,
              "num_hidden_layers": 28,
              "num_attention_heads": 16,
              "num_key_value_heads": 8,
              "head_dim": 128,
              "rms_norm_eps": 1e-6,
              "rope_theta": 1000000,
              "tie_word_embeddings": true
            }
          }
        }
        """

        let config = try JSONDecoder().decode(Qwen3ASRConfiguration.self, from: Data(json.utf8))
        XCTAssertEqual(config.modelType, "qwen3_asr")
        XCTAssertEqual(config.quantization, Qwen3ASRQuantizationConfig(groupSize: 64, bits: 8))
        XCTAssertEqual(config.audioTokenID, 151676)
        XCTAssertEqual(config.audioConfig.dModel, 896)
        XCTAssertEqual(config.audioConfig.encoderLayers, 18)
        XCTAssertEqual(config.textConfig.hiddenSize, 1024)
        XCTAssertEqual(config.textConfig.numHiddenLayers, 28)
        XCTAssertTrue(config.textConfig.tieWordEmbeddings)
    }

    func testFeatureOutputLengthMatchesQwen3ConvStemFormula() {
        XCTAssertEqual(qwen3ASRFeatureOutputLength(forFrameCount: 0), 0)
        XCTAssertEqual(qwen3ASRFeatureOutputLength(forFrameCount: 50), 7)
        XCTAssertEqual(qwen3ASRFeatureOutputLength(forFrameCount: 100), 13)
        XCTAssertEqual(qwen3ASRFeatureOutputLength(forFrameCount: 150), 20)
        XCTAssertEqual(qwen3ASRFeatureOutputLength(forFrameCount: 200), 26)
        XCTAssertEqual(qwen3ASRFeatureOutputLength(forFrameCount: 800), 104)
    }

    func testBuildPromptAndSystemContext() {
        let context = Qwen3ASRModel.buildSystemContext(
            hotwords: ["Douvo", "Qwen3-ASR", "pre", "繁齐"],
            previousTranscript: "刚才讨论了项目进展"
        )
        XCTAssertEqual(context, "Douvo, Qwen3-ASR, pre, 繁齐\n刚才讨论了项目进展")

        let prompt = Qwen3ASRModel.buildPromptText(
            numAudioTokens: 3,
            context: context,
            language: nil,
            supportLanguages: ["Chinese", "English"]
        )
        XCTAssertTrue(prompt.contains("<|im_start|>system\nDouvo, Qwen3-ASR, pre, 繁齐\n刚才讨论了项目进展<|im_end|>"))
        XCTAssertTrue(prompt.contains("<|audio_start|><|audio_pad|><|audio_pad|><|audio_pad|><|audio_end|>"))
        XCTAssertTrue(prompt.hasSuffix("<|im_start|>assistant\n"))

        let forcedPrompt = Qwen3ASRModel.buildPromptText(
            numAudioTokens: 2,
            context: "",
            language: "zh",
            supportLanguages: ["Chinese", "English"]
        )
        XCTAssertTrue(forcedPrompt.hasSuffix("<|im_start|>assistant\nlanguage Chinese<asr_text>"))
    }

    func testParseGeneratedTextExtractsLanguageAndTranscript() {
        let parsed = Qwen3ASRModel.parseGeneratedText(
            "language Chinese<asr_text>繁齐，一起 pre。",
            supportLanguages: ["Chinese", "English"]
        )
        XCTAssertEqual(parsed.language, "Chinese")
        XCTAssertEqual(parsed.text, "繁齐，一起 pre。")

        let bare = Qwen3ASRModel.parseGeneratedText(
            "<asr_text>hello world",
            supportLanguages: ["Chinese", "English"]
        )
        XCTAssertNil(bare.language)
        XCTAssertEqual(bare.text, "hello world")

        let forced = Qwen3ASRModel.parseGeneratedText(
            "  hello world  ",
            forcedLanguage: "en",
            supportLanguages: ["Chinese", "English"]
        )
        XCTAssertEqual(forced.language, "English")
        XCTAssertEqual(forced.text, "hello world")
    }

    func testRecommendedMaxTokensScalesWithAudioDuration() {
        XCTAssertEqual(Qwen3ASRModel.recommendedMaxTokens(forAudioDurationSeconds: 0.5), 56)
        XCTAssertEqual(Qwen3ASRModel.recommendedMaxTokens(forAudioDurationSeconds: 5.0), 128)
        XCTAssertEqual(Qwen3ASRModel.recommendedMaxTokens(forAudioDurationSeconds: 120.0), 1024)
    }

    func testWeightSanitizationHandlesThinkerPrefixAndConvLayout() {
        XCTAssertEqual(
            Qwen3ASRModel.sanitizedWeightKey("thinker.audio_tower.conv2d1.weight", skipLmHead: true),
            "audio_tower.conv2d1.weight"
        )
        XCTAssertNil(
            Qwen3ASRModel.sanitizedWeightKey("thinker.lm_head.weight", skipLmHead: true)
        )
        XCTAssertEqual(
            Qwen3ASRModel.sanitizedWeightKey("thinker.lm_head.weight", skipLmHead: false),
            "lm_head.weight"
        )
        XCTAssertEqual(
            Qwen3ASRModel.sanitizedWeightKey("thinker.model.norm.weight", skipLmHead: true),
            "model.norm.weight"
        )

        // PyTorch thinker-prefixed Conv2d weights must transpose OIHW -> OHWI.
        XCTAssertTrue(
            Qwen3ASRModel.shouldTransposeConv2dWeight(
                sanitizedKey: "audio_tower.conv2d1.weight",
                hasThinkerPrefix: true,
                ndim: 4
            )
        )
        // Already-converted MLX weights without thinker. prefix must not be transposed again.
        XCTAssertFalse(
            Qwen3ASRModel.shouldTransposeConv2dWeight(
                sanitizedKey: "audio_tower.conv2d1.weight",
                hasThinkerPrefix: false,
                ndim: 4
            )
        )
        XCTAssertFalse(
            Qwen3ASRModel.shouldTransposeConv2dWeight(
                sanitizedKey: "audio_tower.conv2d1.bias",
                hasThinkerPrefix: true,
                ndim: 1
            )
        )
    }

    func testEchoFilterStripsHallucinatedTrailingHotwordsWithoutHarmingRealSpeech() {
        let hotwords = ["Douvo", "Qwen3-ASR", "SGLang", "pre"]

        // Chained dictionary echoes separated by sentence-ending punctuation or commas.
        XCTAssertEqual(
            Qwen3ASREchoFilter.filter(
                text: "今天我们测一下效果。Douvo，Qwen3-ASR。",
                hotwords: hotwords,
                hasWeakTrailingAudio: false
            ),
            "今天我们测一下效果。"
        )
        XCTAssertEqual(
            Qwen3ASREchoFilter.filter(
                text: "今天我们测一下效果。Douvo。SGLang。",
                hotwords: hotwords,
                hasWeakTrailingAudio: false
            ),
            "今天我们测一下效果。"
        )

        // Pure echoed hotword on weak/silent audio should be suppressed.
        XCTAssertEqual(
            Qwen3ASREchoFilter.filter(
                text: "Douvo。",
                hotwords: hotwords,
                hasWeakTrailingAudio: true
            ),
            ""
        )

        // Legitimate spoken sentence ending in a hotword with normal audio must be preserved.
        XCTAssertEqual(
            Qwen3ASREchoFilter.filter(
                text: "我们正在用 Douvo。",
                hotwords: hotwords,
                hasWeakTrailingAudio: false
            ),
            "我们正在用 Douvo。"
        )

        // Must never strip Latin substring matches like "pre" at the end of "compare".
        XCTAssertEqual(
            Qwen3ASREchoFilter.filter(
                text: "Please compare.",
                hotwords: hotwords,
                hasWeakTrailingAudio: true
            ),
            "Please compare."
        )
    }

    func testAudioSegmenterTrimsSilenceAndJoinsSegmentsCleanly() {
        let silence = [Float](repeating: 0, count: 16_000)
        let silentResult = LocalASRAudioSegmenter.trimSilence(silence)
        XCTAssertFalse(silentResult.hasSpeech)
        XCTAssertTrue(silentResult.trimmed.isEmpty)

        // 0.5s silence + 0.5s tone + 0.6s trailing silence
        var clip = [Float](repeating: 0, count: 8_000)
        clip.append(contentsOf: repeatElement(Float(0.25), count: 8_000))
        clip.append(contentsOf: repeatElement(Float(0), count: 9_600))
        let trimmed = LocalASRAudioSegmenter.trimSilence(clip)
        XCTAssertTrue(trimmed.hasSpeech)
        XCTAssertTrue(trimmed.hasWeakTrailingAudio)
        XCTAssertLessThan(trimmed.trimmed.count, clip.count)
        XCTAssertGreaterThan(trimmed.trimmed.count, 8_000)

        XCTAssertEqual(
            LocalASRAudioSegmenter.joinSegments(["今天天气不错，", "一起出去走走。"]),
            "今天天气不错，一起出去走走。"
        )
        XCTAssertEqual(
            LocalASRAudioSegmenter.joinSegments(["Hello", "world"]),
            "Hello world"
        )
    }

    @MainActor
    func testLocalASRProviderSelectionAndQuietCompletionPolicy() throws {
        XCTAssertEqual(ASRProviderSelection.parse("local"), ASRProviderSelection(.local))
        XCTAssertEqual(ASRProviderSelection.parse("web,local"), ASRProviderSelection([.web, .local]))
        XCTAssertFalse(ASRProvider.local.requiresLogin)
        XCTAssertFalse(ASRProvider.local.supportsIncrementalRevision)

        // Pending "local" must wait for onFinish instead of firing quiet timeout early.
        XCTAssertNil(
            TranscriptionManager.quietCompletionInterval(
                awaitingFinalResult: true,
                activeProviders: ["local"],
                finishedProviders: [],
                failedProviders: [],
                receivedPostStopWebResult: false
            )
        )

        let labOptions = try ASRLabCommand.options(from: [
            "Douvo", "--asr-lab", "/tmp/sample.aiff", "--providers", "local"
        ])
        XCTAssertEqual(labOptions.selection, ASRProviderSelection(.local))
    }

    func testLocalASRModelDirectoryValidationAndTokenizerGeneration() throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        XCTAssertFalse(LocalASRModel.isValidModelDirectory(dir))

        // Write valid qwen3_asr config + weights + vocab/merges.
        try #"{"model_type":"qwen3_asr"}"#.write(
            to: dir.appendingPathComponent("config.json"),
            atomically: true,
            encoding: .utf8
        )
        try Data([0x00]).write(to: dir.appendingPathComponent("model.safetensors"))
        try #"{"a":0,"b":1}"#.write(
            to: dir.appendingPathComponent("vocab.json"),
            atomically: true,
            encoding: .utf8
        )
        try "#version: 0.2\na b\n".write(
            to: dir.appendingPathComponent("merges.txt"),
            atomically: true,
            encoding: .utf8
        )
        try #"{"added_tokens_decoder":{"151676":{"content":"<|audio_pad|>","special":true}}}"#.write(
            to: dir.appendingPathComponent("tokenizer_config.json"),
            atomically: true,
            encoding: .utf8
        )

        XCTAssertTrue(LocalASRModel.isValidModelDirectory(dir))

        let tokenizerDir = try Qwen3ASRModel.ensureTokenizerDirectory(for: dir)
        let generatedURL = tokenizerDir.appendingPathComponent("tokenizer.json")
        let generatedData = try Data(contentsOf: generatedURL)
        let parsed = try JSONSerialization.jsonObject(with: generatedData) as? [String: Any]
        let addedTokens = parsed?["added_tokens"] as? [[String: Any]]
        XCTAssertEqual(addedTokens?.first?["id"] as? Int, 151676)
        XCTAssertEqual(addedTokens?.first?["content"] as? String, "<|audio_pad|>")

        // Non-Qwen3-ASR folder must be rejected.
        try #"{"model_type":"qwen3"}"#.write(
            to: dir.appendingPathComponent("config.json"),
            atomically: true,
            encoding: .utf8
        )
        XCTAssertFalse(LocalASRModel.isValidModelDirectory(dir))
    }

    func testSoftLimiterPreservesNormalSpeechAndCompressesTransientPeaks() {
        let normal: [Float] = [-0.5, -0.1, 0.0, 0.25, 0.84]
        XCTAssertEqual(Qwen3ASRAudioFrontend.applySoftLimiter(normal), normal)

        let spiky: [Float] = [0.2, 0.95, 1.8, -1.5, -0.4]
        let limited = Qwen3ASRAudioFrontend.applySoftLimiter(spiky)
        XCTAssertEqual(limited[0], 0.2, accuracy: 1e-6)
        XCTAssertEqual(limited[4], -0.4, accuracy: 1e-6)
        XCTAssertGreaterThan(limited[1], 0.85)
        XCTAssertLessThan(limited[1], 0.95)
        XCTAssertGreaterThan(limited[2], 0.85)
        XCTAssertLessThan(limited[2], 1.0)
        XCTAssertLessThan(limited[3], -0.85)
        XCTAssertGreaterThan(limited[3], -1.0)
    }

    func testAdaptiveVADHandlesQuietMicAndRejectsFlatSteadyNoise() {
        // Low-gain mic: 0.3s near-zero floor + 0.4s quiet speech (0.0036 RMS) + 0.3s floor.
        var quietMic = [Float](repeating: 0.0002, count: 4_800)
        quietMic.append(contentsOf: repeatElement(Float(0.0036), count: 6_400))
        quietMic.append(contentsOf: repeatElement(Float(0.0002), count: 4_800))
        let quietResult = LocalASRAudioSegmenter.trimSilence(quietMic)
        XCTAssertTrue(quietResult.hasSpeech, "Adaptive VAD should preserve quiet low-gain speech")

        // Clean low-gain USB mic with sparse speech in a 10s recording (0.00009 floor, 0.0022 speech).
        var sparseQuietMic = [Float](repeating: 0.00009, count: 10 * 16_000)
        for i in (5 * 16_000)..<(5 * 16_000 + 8_000) {
            sparseQuietMic[i] = 0.0022
        }
        let sparseResult = LocalASRAudioSegmenter.trimSilence(sparseQuietMic)
        XCTAssertTrue(sparseResult.hasSpeech, "Adaptive VAD should preserve clean low-gain sparse speech")

        // Steady flat fan noise (0.015 constant amplitude, SNR ~ 1.0): must be rejected as non-speech.
        let steadyNoise = [Float](repeating: 0.015, count: 16_000)
        let noiseResult = LocalASRAudioSegmenter.trimSilence(steadyNoise)
        XCTAssertFalse(noiseResult.hasSpeech, "Adaptive VAD should reject steady background noise")
    }

    func testLongAudioSplitsAtLowEnergyValleyUnder30Seconds() {
        // 36 seconds total with a clear 0.5s silence valley at 23.0s.
        var audio = [Float](repeating: 0.2, count: 36 * 16_000)
        for i in (23 * 16_000)..<(23 * 16_000 + 8_000) {
            audio[i] = 0.0
        }
        let chunks = Qwen3ASRModel.splitLongAudio(audio, maxChunkSeconds: 25.0, searchExpandSeconds: 4.0)
        XCTAssertEqual(chunks.count, 2)
        // Cut should land right inside the 23.0s..23.5s silence valley.
        let firstSeconds = Double(chunks[0].count) / 16_000.0
        XCTAssertGreaterThanOrEqual(firstSeconds, 22.9)
        XCTAssertLessThanOrEqual(firstSeconds, 23.6)
        XCTAssertEqual(chunks[0].count + chunks[1].count, audio.count)
    }

    func testWindowFeatureCacheFingerprintDetectsChanges() {
        let a = [Float](repeating: 0.1, count: 1024)
        var b = a
        b[512] = 0.25
        XCTAssertEqual(
            Qwen3ASRWindowFeatureCache.fingerprint(for: a[...]),
            Qwen3ASRWindowFeatureCache.fingerprint(for: a[...])
        )
        XCTAssertNotEqual(
            Qwen3ASRWindowFeatureCache.fingerprint(for: a[...]),
            Qwen3ASRWindowFeatureCache.fingerprint(for: b[...])
        )
    }

    func testMultiEngineLocalASRModelCatalogAndDirectoryDetection() throws {
        let builtIns = LocalASRModel.builtInCases
        XCTAssertTrue(builtIns.contains(.qwen3ASR06B8Bit))
        XCTAssertTrue(builtIns.contains(.cohereTranscribe2Nano8Bit))
        XCTAssertTrue(builtIns.contains(.cohereTranscribe28Bit))
        XCTAssertFalse(builtIns.contains(.mossTranscribeDiarize8Bit))
        XCTAssertFalse(builtIns.contains(.mossTranscribeDiarizeBF16))
        if AppleSpeechAnalyzerSupport.isSupportedOS {
            XCTAssertTrue(builtIns.contains(.appleSpeechAnalyzer))
            XCTAssertTrue(LocalASRModel.appleSpeechAnalyzer.isDownloaded)
        }

        let tmpRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("DouvoMultiEngineTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmpRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmpRoot) }

        func makeFakeModelDir(_ name: String, modelType: String) throws -> URL {
            let dir = tmpRoot.appendingPathComponent(name, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try "{\"model_type\": \"\(modelType)\"}".write(
                to: dir.appendingPathComponent("config.json"),
                atomically: true,
                encoding: .utf8
            )
            try Data().write(to: dir.appendingPathComponent("model.safetensors"))
            try "{}".write(to: dir.appendingPathComponent("tokenizer.json"), atomically: true, encoding: .utf8)
            return dir
        }

        let qwenDir = try makeFakeModelDir("qwen", modelType: "qwen3_asr")
        let cohereDir = try makeFakeModelDir("cohere", modelType: "cohere_asr_v2")
        let mossDir = try makeFakeModelDir("moss", modelType: "moss_transcribe_diarize")
        let invalidDir = try makeFakeModelDir("llm", modelType: "qwen3")

        XCTAssertEqual(LocalASREngineKind.detect(in: qwenDir), .qwen3ASR)
        XCTAssertEqual(LocalASREngineKind.detect(in: cohereDir), .cohereTranscribe)
        XCTAssertEqual(LocalASREngineKind.detect(in: mossDir), .mossTranscribeDiarize)
        XCTAssertNil(LocalASREngineKind.detect(in: invalidDir))

        XCTAssertTrue(LocalASRModel.isValidModelDirectory(qwenDir))
        XCTAssertTrue(LocalASRModel.isValidModelDirectory(cohereDir))
        XCTAssertTrue(LocalASRModel.isValidModelDirectory(mossDir))
        XCTAssertFalse(LocalASRModel.isValidModelDirectory(invalidDir))
    }

    func testMossTranscriptFormatterParsesSegmentsAndStripsTagsForDictation() {
        let raw = "[0.11][S01]繁齐，我们一起用 Douvo 测试本地语音识别。[3.42]\n[3.50][S02]顺便准备一下 pre。[5.10]"
        let segments = MossTranscriptFormatter.parseSegments(from: raw)
        XCTAssertEqual(segments.count, 2)
        XCTAssertEqual(segments[0].speaker, "S01")
        XCTAssertEqual(segments[0].startSeconds ?? -1, 0.11, accuracy: 1e-3)
        XCTAssertEqual(segments[0].endSeconds ?? -1, 3.42, accuracy: 1e-3)
        XCTAssertEqual(segments[0].text, "繁齐，我们一起用 Douvo 测试本地语音识别。")
        XCTAssertEqual(segments[1].speaker, "S02")
        XCTAssertEqual(segments[1].text, "顺便准备一下 pre。")

        let dictation = MossTranscriptFormatter.extractDictationText(from: "<think>hidden</think>\n" + raw)
        XCTAssertEqual(dictation, "繁齐，我们一起用 Douvo 测试本地语音识别。顺便准备一下 pre。")
    }

    func testCohereTextCleanerAndASRLabLocalModelFlags() throws {
        XCTAssertEqual(
            CohereTranscribeModel.cleanDecodedText("<|pnc|><|clean|>Hello world!<|endoftext|>"),
            "Hello world!"
        )

        let parsed = try ASRLabCommand.options(from: [
            "Douvo",
            "--asr-lab", "/tmp/demo.wav",
            "--providers", "local",
            "--local-model", "cohereTranscribe2Nano8Bit",
            "--locale", "zh-Hans-CN",
            "--vocabulary", "Douvo, 繁齐"
        ])
        XCTAssertEqual(parsed.localModelID, "cohereTranscribe2Nano8Bit")
        XCTAssertEqual(parsed.appleLocale, "zh-Hans-CN")
        XCTAssertEqual(parsed.selection, ASRProviderSelection(.local))
        XCTAssertFalse(parsed.benchmarkSpeculative)

        let bench = try ASRLabCommand.options(from: [
            "Douvo",
            "--asr-lab", "/tmp/demo.wav",
            "--providers", "local",
            "--local-model", "qwen3ASR17B4Bit",
            "--benchmark-speculative"
        ])
        XCTAssertTrue(bench.benchmarkSpeculative)
        XCTAssertEqual(bench.localModelID, "qwen3ASR17B4Bit")
    }

    func testDFlashConfigDecodingSpeculatorsAndZLabFormats() throws {
        let speculatorsJSON = """
        {
          "architectures": ["DFlashDraftModel"],
          "aux_hidden_state_layer_ids": [2, 14, 25],
          "block_size": 8,
          "draft_vocab_size": 48000,
          "mask_token_id": 151705,
          "sample_from_anchor": false,
          "sliding_window_non_causal": false,
          "speculators_model_type": "dflash",
          "transformer_layer_config": {
            "hidden_size": 2048,
            "intermediate_size": 6144,
            "num_hidden_layers": 5,
            "num_attention_heads": 16,
            "num_key_value_heads": 8,
            "head_dim": 128,
            "rms_norm_eps": 1e-6,
            "rope_parameters": { "rope_theta": 1000000 },
            "sliding_window": 32768,
            "vocab_size": 151936,
            "layer_types": ["sliding_attention", "sliding_attention", "sliding_attention", "sliding_attention", "sliding_attention"]
          }
        }
        """
        let specCfg = try Qwen3ASRDFlashConfig.decode(from: Data(speculatorsJSON.utf8))
        XCTAssertEqual(specCfg.auxLayerIDs, [2, 14, 25])
        XCTAssertEqual(specCfg.blockSize, 8)
        XCTAssertEqual(specCfg.numSpeculativeTokens, 7)
        XCTAssertEqual(specCfg.draftVocabSize, 48000)
        XCTAssertEqual(specCfg.hiddenSize, 2048)
        XCTAssertEqual(specCfg.targetHiddenSize, 2048)
        XCTAssertEqual(specCfg.maskTokenID, 151705)
        XCTAssertTrue(specCfg.isCausal(layerIndex: 0))

        let zlabJSON = """
        {
          "architectures": ["DFlashDraftModel"],
          "model_type": "qwen3",
          "block_size": 16,
          "dflash_config": {
            "mask_token_id": 151705,
            "target_layer_ids": [1, 7, 13, 19, 25]
          },
          "hidden_size": 2048,
          "intermediate_size": 6144,
          "num_hidden_layers": 5,
          "num_attention_heads": 16,
          "num_key_value_heads": 8,
          "head_dim": 128,
          "rms_norm_eps": 1e-6,
          "rope_theta": 1000000,
          "vocab_size": 151936,
          "layer_types": ["full_attention", "full_attention", "full_attention", "full_attention", "full_attention"]
        }
        """
        let zlabCfg = try Qwen3ASRDFlashConfig.decode(from: Data(zlabJSON.utf8))
        XCTAssertEqual(zlabCfg.auxLayerIDs, [1, 7, 13, 19, 25])
        XCTAssertEqual(zlabCfg.blockSize, 16)
        XCTAssertEqual(zlabCfg.numSpeculativeTokens, 15)
        XCTAssertNil(zlabCfg.draftVocabSize)
        XCTAssertFalse(zlabCfg.isCausal(layerIndex: 0))

        // Verify target hidden_size compatibility check rejects mismatched target/draft pairs.
        let textConfig06B = try JSONDecoder().decode(
            Qwen3TextConfig.self,
            from: Data(#"{"hidden_size": 1024, "num_hidden_layers": 28}"#.utf8)
        )
        let textConfig17B = try JSONDecoder().decode(
            Qwen3TextConfig.self,
            from: Data(#"{"hidden_size": 2048, "num_hidden_layers": 28}"#.utf8)
        )
        XCTAssertNoThrow(try specCfg.validateCompatibility(with: textConfig17B))
        XCTAssertThrowsError(try specCfg.validateCompatibility(with: textConfig06B))
    }

    func testDFlashDraftTokenOffsetMappingAndSelfSpeculativeCursor() {
        // Speculators `d2t` stores offsets: target_id = draft_id + d2t[draft_id].
        let offsets = [0, 0, 1, 1, 5]
        XCTAssertEqual(Qwen3ASRDFlashDraftModel.mapDraftTokenID(0, offsetTable: offsets), 0)
        XCTAssertEqual(Qwen3ASRDFlashDraftModel.mapDraftTokenID(2, offsetTable: offsets), 3)
        XCTAssertEqual(Qwen3ASRDFlashDraftModel.mapDraftTokenID(4, offsetTable: offsets), 9)

        // Self-speculative cursor should propose blocks and re-sync after a hotword edit.
        let pass1Tokens = [10, 20, 30, 40, 50, 60, 70, 80, 90]
        var cursor = 0
        let firstDraft = Qwen3ASRModel.proposeSelfSpeculativeTokens(
            anchorToken: 10,
            seedTokens: pass1Tokens,
            cursor: &cursor,
            blockWidth: 4
        )
        XCTAssertEqual(firstDraft, [20, 30, 40, 50])
        XCTAssertEqual(cursor, 1)

        // Suppose Pass 2 accepted [20] and substituted 999 instead of 30, then next token is 50 (re-sync).
        cursor += 1
        let diverged = Qwen3ASRModel.proposeSelfSpeculativeTokens(
            anchorToken: 999,
            seedTokens: pass1Tokens,
            cursor: &cursor,
            blockWidth: 4
        )
        XCTAssertEqual(diverged, [])
        let resynced = Qwen3ASRModel.proposeSelfSpeculativeTokens(
            anchorToken: 50,
            seedTokens: pass1Tokens,
            cursor: &cursor,
            blockWidth: 4
        )
        XCTAssertEqual(resynced, [60, 70, 80, 90])

        XCTAssertEqual(LocalASRModel.qwen3ASR17B4Bit.recommendedDFlashDraft, .qwen3ASR17B)
        XCTAssertEqual(LocalASRModel.qwen3ASR17B8Bit.recommendedDFlashDraft, .qwen3ASR17B)
        XCTAssertEqual(LocalASRModel.qwen3ASR06B8Bit.recommendedDFlashDraft, .qwen3ASR06B)
        XCTAssertNil(LocalASRModel.cohereTranscribe2Nano8Bit.recommendedDFlashDraft)
    }

    func testMLXMemoryPressurePolicyRespectsActiveWorkAndIdleThreshold() {
        // Never interrupt unloaded or busy engines.
        XCTAssertEqual(
            MLXMemoryPressurePolicy.action(isLoaded: false, isBusy: false, idleSeconds: 120),
            .ignore
        )
        XCTAssertEqual(
            MLXMemoryPressurePolicy.action(isLoaded: true, isBusy: true, idleSeconds: 120),
            .ignore
        )

        // Idle for >= 60s under pressure -> immediate unload.
        XCTAssertEqual(
            MLXMemoryPressurePolicy.action(isLoaded: true, isBusy: false, idleSeconds: 60),
            .unloadNow
        )
        XCTAssertEqual(
            MLXMemoryPressurePolicy.action(isLoaded: true, isBusy: false, idleSeconds: 180),
            .unloadNow
        )

        // Recently used -> expedite unload to the remaining time (min 5s floor).
        XCTAssertEqual(
            MLXMemoryPressurePolicy.action(isLoaded: true, isBusy: false, idleSeconds: 20),
            .scheduleUnload(afterSeconds: 40)
        )
        XCTAssertEqual(
            MLXMemoryPressurePolicy.action(isLoaded: true, isBusy: false, idleSeconds: 58),
            .scheduleUnload(afterSeconds: 5)
        )
        XCTAssertEqual(
            MLXMemoryPressurePolicy.action(isLoaded: true, isBusy: false, idleSeconds: nil),
            .scheduleUnload(afterSeconds: 60)
        )
    }
}
