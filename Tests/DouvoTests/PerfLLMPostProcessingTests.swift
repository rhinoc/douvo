import Foundation
import XCTest
@testable import Douvo

final class PerfLLMPostProcessingTests: XCTestCase {
    // MARK: - 1. VocabularyIndex, Single-Pass Pinyin, Template Gating & Bageshuo Memoization

    func testVocabularyIndexCachesCompilationAndAvoidsOVxTPinyinExplosion() {
        LocalLLMPostProcessor.clearVocabularyCachesForTesting()

        let chineseTerms = (0..<60).map { index in
            let prefixes = ["设置", "配置", "系统", "网络", "日志", "缓存"]
            let suffixes = ["页", "项", "器", "端", "口", "层", "值", "表", "池", "栈"]
            return prefixes[index % prefixes.count] + suffixes[(index / prefixes.count) % suffixes.count]
        }
        let vocabulary = (chineseTerms + [
            "sources/douvo/applog.swift",
            "textarea",
            "placeholder",
            "Claude Code",
            "picker"
        ]).joined(separator: "\n")

        let compileCountBefore = LocalLLMPostProcessor.CompiledVocabularyIndex.debugCompileCount
        let input = "软件树枝叶里面 text area 和 place HOLDER 还有 cloud code 以及匹克和 sources D OUVO APP log 点 Swift 都有问题"

        let firstCandidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: input,
            vocabulary: vocabulary
        )
        let compileCountAfterFirst = LocalLLMPostProcessor.CompiledVocabularyIndex.debugCompileCount
        XCTAssertEqual(compileCountAfterFirst, compileCountBefore + 1)

        // Verify all expected candidate categories match identically.
        XCTAssertTrue(firstCandidates.contains { $0.source == "树枝叶" && $0.target == "设置页" })
        XCTAssertTrue(firstCandidates.contains { $0.source == "text area" && $0.target == "textarea" })
        XCTAssertTrue(firstCandidates.contains { $0.source == "place HOLDER" && $0.target == "placeholder" })
        XCTAssertTrue(firstCandidates.contains { $0.source == "cloud code" && $0.target == "Claude Code" })
        XCTAssertTrue(firstCandidates.contains { $0.source == "匹克" && $0.target == "picker" })
        XCTAssertTrue(firstCandidates.contains { $0.source == "sources D OUVO APP log 点 Swift" && $0.target == "sources/douvo/applog.swift" })

        // Calling again with a fresh utterance reusing the SAME vocabulary must NOT recompile the index,
        // and must only run O(T * 3) pinyin transforms (not O(V * T * 3)).
        let pinyinBeforeSecond = LocalLLMPostProcessor.debugPinyinTransformCount
        let freshInput = "今天专门检查一下新的模块功能逻辑是否完全正常稳定运行"
        _ = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: freshInput,
            vocabulary: vocabulary
        )
        let pinyinDelta = LocalLLMPostProcessor.debugPinyinTransformCount - pinyinBeforeSecond
        XCTAssertEqual(
            LocalLLMPostProcessor.CompiledVocabularyIndex.debugCompileCount,
            compileCountAfterFirst,
            "Cached VocabularyIndex should not recompile for the same vocabulary string."
        )
        // freshInput has 25 CJK chars => at most 24 + 23 + 22 = 69 unique windows, far below 60 * 69 = 4140.
        XCTAssertLessThanOrEqual(
            pinyinDelta,
            80,
            "Pinyin transforms should be O(T * 3) per utterance, not O(V * T * 3)."
        )
    }

    func testBuildCorrectionPromptsMatchesIndividualBuildersAndGatesUnusedVocabularyVariables() {
        LocalLLMPostProcessor.clearVocabularyCachesForTesting()

        let configuration = LocalLLMPromptConfiguration(
            systemPromptTemplate: LocalLLMSettingsStore.defaultSystemPrompt,
            userPromptTemplate: LocalLLMSettingsStore.defaultUserPromptTemplate,
            vocabulary: "设置页\ntextarea\nClaude Code",
            punctuationStyle: .complete,
            removeFillerWords: true,
            softenEmotionalLanguage: false,
            outputStyle: .original,
            outputStyleStrength: .medium,
            customOutputStyleInstruction: "",
            environmentContext: "frontmost_app: Cursor",
            activeAppBundleID: "com.todesktop.230313mzl4w4u92",
            userIdentity: "Swift developer",
            selectedText: "",
            translationLanguage: "",
            recentDictationContext: "刚刚聊了性能优化"
        )
        let text = "检查一下树枝叶里面的 text area 和 cloud code"

        let bundle = LocalLLMPostProcessor.buildCorrectionPrompts(for: text, configuration: configuration)
        let standaloneInstructions = LocalLLMPostProcessor.correctionInstructions(for: text, configuration: configuration)
        let standalonePrompt = LocalLLMPostProcessor.correctionPrompt(for: text, configuration: configuration)

        XCTAssertEqual(bundle.instructions, standaloneInstructions)
        XCTAssertEqual(bundle.userPrompt, standalonePrompt)
        XCTAssertTrue(bundle.safeCandidates.contains { $0.source == "树枝叶" && $0.target == "设置页" })
        XCTAssertTrue(bundle.safeCandidates.contains { $0.source == "text area" && $0.target == "textarea" })

        // Verify system prompt without {{vocabularies}} does NOT trigger utterance pinyin computation.
        LocalLLMPostProcessor.clearVocabularyCachesForTesting()
        let staticSystemOnlyConfig = LocalLLMPromptConfiguration(
            systemPromptTemplate: "只输出最终正文。",
            userPromptTemplate: "{{original}}",
            vocabulary: "设置页\n配置项\n缓存池",
            punctuationStyle: .complete,
            removeFillerWords: false,
            softenEmotionalLanguage: false,
            outputStyle: .original,
            outputStyleStrength: .medium,
            customOutputStyleInstruction: "",
            environmentContext: "",
            userIdentity: "",
            selectedText: ""
        )
        let pinyinBefore = LocalLLMPostProcessor.debugPinyinTransformCount
        let staticBundle = LocalLLMPostProcessor.buildCorrectionPrompts(
            for: "这是一段完全不需要词库匹配的测试文本",
            configuration: staticSystemOnlyConfig
        )
        XCTAssertEqual(staticBundle.instructions, "只输出最终正文。")
        XCTAssertEqual(staticBundle.userPrompt, "这是一段完全不需要词库匹配的测试文本")
        XCTAssertEqual(
            LocalLLMPostProcessor.debugPinyinTransformCount,
            pinyinBefore,
            "Templates without {{vocabularies}} or {{vocabulary_reference}} should skip vocabulary compilation and pinyin work."
        )
    }

    func testBageshuoEffectiveVocabularyMemoizesAndInvalidatesOnWrites() {
        let previousManual = LocalLLMSettingsStore.vocabulary
        let previousImported = BageshuoVocabularyStore.importedWords
        let previousSyncedAt = BageshuoVocabularyStore.lastSyncedAt
        defer {
            LocalLLMSettingsStore.vocabulary = previousManual
            if previousSyncedAt != nil || !previousImported.isEmpty {
                BageshuoVocabularyStore.replaceImportedWords(previousImported)
            } else {
                BageshuoVocabularyStore.clear()
            }
        }

        BageshuoVocabularyStore.clear()
        LocalLLMSettingsStore.vocabulary = "Douvo\nManualOnly"
        BageshuoVocabularyStore.replaceImportedWords(["Spark", "Cursor"])

        let beforeFirst = BageshuoVocabularyStore.debugEffectiveVocabularyRecomputeCount
        let first = LocalLLMSettingsStore.effectiveVocabulary
        let second = LocalLLMSettingsStore.effectiveVocabulary
        let third = LocalLLMSettingsStore.effectiveVocabulary

        XCTAssertEqual(first, second)
        XCTAssertEqual(second, third)
        XCTAssertTrue(first.contains("Douvo"))
        XCTAssertTrue(first.contains("ManualOnly"))
        XCTAssertTrue(first.contains("Spark"))
        XCTAssertEqual(
            BageshuoVocabularyStore.debugEffectiveVocabularyRecomputeCount,
            beforeFirst + 1,
            "Repeated effectiveVocabulary reads should hit the memoization cache."
        )

        // Updating manual vocabulary invalidates cache.
        LocalLLMSettingsStore.vocabulary = "Douvo\nXcode"
        let afterManualWrite = LocalLLMSettingsStore.effectiveVocabulary
        XCTAssertTrue(afterManualWrite.contains("Xcode"))
        XCTAssertFalse(afterManualWrite.contains("ManualOnly"))
        XCTAssertEqual(BageshuoVocabularyStore.debugEffectiveVocabularyRecomputeCount, beforeFirst + 2)

        // Updating imported words invalidates cache.
        BageshuoVocabularyStore.replaceImportedWords(["MLX"])
        let afterImportWrite = LocalLLMSettingsStore.effectiveVocabulary
        XCTAssertTrue(afterImportWrite.contains("MLX"))
        XCTAssertFalse(afterImportWrite.contains("Spark"))
        XCTAssertEqual(BageshuoVocabularyStore.debugEffectiveVocabularyRecomputeCount, beforeFirst + 3)

        // Clearing imported words invalidates cache.
        BageshuoVocabularyStore.clear()
        let afterClear = LocalLLMSettingsStore.effectiveVocabulary
        XCTAssertFalse(afterClear.contains("MLX"))
        XCTAssertEqual(BageshuoVocabularyStore.debugEffectiveVocabularyRecomputeCount, beforeFirst + 4)
    }

    // MARK: - 2. Prefix LRU Cache, Settings Caching, Reordering & Fast-Path

    func testPrefixLRUCacheHoldsFourModesAndEvictsLeastRecentlyUsed() {
        var lru = LocalLLMPrefixLRUCache<LocalLLMPrefixCacheKey, String>(capacity: 4)
        let singleKey = LocalLLMPrefixCacheKey(model: .light, instructions: "single", enableThinking: false)
        let multiKey = LocalLLMPrefixCacheKey(model: .light, instructions: "multi", enableThinking: false)
        let editKey = LocalLLMPrefixCacheKey(model: .light, instructions: "edit", enableThinking: false)
        let translateKey = LocalLLMPrefixCacheKey(model: .light, instructions: "translate", enableThinking: false)
        let fifthKey = LocalLLMPrefixCacheKey(model: .light, instructions: "fifth", enableThinking: true)

        lru.insert("single", forKey: singleKey)
        lru.insert("multi", forKey: multiKey)
        lru.insert("edit", forKey: editKey)
        lru.insert("translate", forKey: translateKey)
        XCTAssertEqual(lru.count, 4)

        // Promote singleKey to MRU so multiKey becomes LRU.
        XCTAssertEqual(lru.get(singleKey), "single")
        lru.insert("fifth", forKey: fifthKey)

        XCTAssertEqual(lru.count, 4)
        XCTAssertNil(lru.get(multiKey), "Least recently used entry should be evicted.")
        XCTAssertEqual(lru.get(singleKey), "single")
        XCTAssertEqual(lru.get(editKey), "edit")
        XCTAssertEqual(lru.get(translateKey), "translate")
        XCTAssertEqual(lru.get(fifthKey), "fifth")

        // Model-scoped invalidation removes only matching model entries.
        let otherModelKey = LocalLLMPrefixCacheKey(model: .quality, instructions: "other", enableThinking: false)
        lru.insert("other", forKey: otherModelKey)
        let removed = lru.removeAll { $0.model == .light }
        XCTAssertEqual(removed, 3)
        XCTAssertEqual(lru.count, 1)
        XCTAssertEqual(lru.get(otherModelKey), "other")
    }

    func testDynamicContextUserPromptPrefixOrdersMostStableSectionsFirst() {
        let config = LocalLLMPromptConfiguration(
            systemPromptTemplate: LocalLLMSettingsStore.defaultSystemPrompt,
            userPromptTemplate: LocalLLMSettingsStore.defaultUserPromptTemplate,
            vocabulary: "textarea",
            punctuationStyle: .complete,
            removeFillerWords: false,
            softenEmotionalLanguage: false,
            outputStyle: .original,
            outputStyleStrength: .medium,
            customOutputStyleInstruction: "",
            environmentContext: "frontmost_app: Cursor",
            userIdentity: "",
            selectedText: "",
            translationLanguage: "",
            recentDictationContext: "刚刚聊了音频采集"
        )
        let prompt = LocalLLMPostProcessor.correctionPrompt(for: "text area 坏了", configuration: config)

        let envRange = prompt.range(of: "<context>")
        let recentRange = prompt.range(of: "<recent_context>")
        let vocabRange = prompt.range(of: "<glossary>")
        XCTAssertNotNil(envRange)
        XCTAssertNotNil(recentRange)
        XCTAssertNotNil(vocabRange)
        XCTAssertLessThan(envRange!.lowerBound, recentRange!.lowerBound)
        XCTAssertLessThan(recentRange!.lowerBound, vocabRange!.lowerBound)
    }

    func testFromSettingsBuildsPromptConfigFromSnapshotWithoutReCapturing() {
        let snapshot = DictationContextSnapshot(
            environmentContext: "frontmost_app: Xcode",
            recentDictationContext: "上一句测试",
            activeAppBundleID: "com.apple.dt.Xcode"
        )
        let config = LocalLLMPromptConfiguration.fromSettings(
            contextSnapshot: snapshot,
            selectedText: "old text",
            translationLanguage: "English",
            isMultiRoute: true
        )

        XCTAssertEqual(config.environmentContext, "frontmost_app: Xcode")
        XCTAssertEqual(config.recentDictationContext, "上一句测试")
        XCTAssertEqual(config.activeAppBundleID, "com.apple.dt.Xcode")
        XCTAssertEqual(config.selectedText, "old text")
        XCTAssertEqual(config.translationLanguage, "English")
        XCTAssertTrue(config.systemPromptTemplate.contains("# 多路 ASR 合并"))
        XCTAssertTrue(config.userPromptTemplate.contains("多路 ASR 输入："))
    }

    func testCustomModelsCacheAvoidsRepeatedJSONDecoding() {
        LocalLLMSettingsStore.invalidateCustomModelsCache()
        let before = LocalLLMSettingsStore.debugCustomModelsDecodeCount
        _ = LocalLLMModel.allCases
        _ = LocalLLMModel.allCases
        _ = LocalLLMModel.allCases
        XCTAssertEqual(
            LocalLLMSettingsStore.debugCustomModelsDecodeCount,
            before + 1,
            "Repeated LocalLLMModel.allCases reads should reuse cached custom models without re-decoding JSON."
        )
    }

    func testDeterministicFastPathHandlesTrivialCleanUtterancesConservatively() async throws {
        func makeConfig(
            vocabulary: String = "",
            punctuationStyle: PunctuationStyle = .complete,
            outputStyle: LocalLLMOutputStyle = .original,
            selectedText: String = "",
            translationLanguage: String = "",
            systemPromptTemplate: String = LocalLLMSettingsStore.defaultSystemPrompt
        ) -> LocalLLMPromptConfiguration {
            LocalLLMPromptConfiguration(
                systemPromptTemplate: systemPromptTemplate,
                userPromptTemplate: LocalLLMSettingsStore.defaultUserPromptTemplate,
                vocabulary: vocabulary,
                punctuationStyle: punctuationStyle,
                removeFillerWords: true,
                softenEmotionalLanguage: true,
                outputStyle: outputStyle,
                outputStyleStrength: .medium,
                customOutputStyleInstruction: "",
                environmentContext: "",
                userIdentity: "",
                selectedText: selectedText,
                translationLanguage: translationLanguage
            )
        }

        // Accepted trivial clean utterances
        XCTAssertEqual(
            CorrectionPostProcessor.deterministicFastPathText(for: "好的", promptConfiguration: makeConfig()),
            "好的"
        )
        XCTAssertEqual(
            CorrectionPostProcessor.deterministicFastPathText(for: "好的。", promptConfiguration: makeConfig(punctuationStyle: .omitFinal)),
            "好的"
        )
        XCTAssertEqual(
            CorrectionPostProcessor.deterministicFastPathText(for: "OK", promptConfiguration: makeConfig()),
            "OK"
        )
        XCTAssertEqual(
            CorrectionPostProcessor.deterministicFastPathText(for: "谢谢！", promptConfiguration: makeConfig(punctuationStyle: .omitFinal)),
            "谢谢"
        )

        // Rejected cases: must still hit LLM
        XCTAssertNil(CorrectionPostProcessor.deterministicFastPathText(for: "好的", promptConfiguration: makeConfig(outputStyle: .concise)))
        XCTAssertNil(CorrectionPostProcessor.deterministicFastPathText(for: "好的", promptConfiguration: makeConfig(translationLanguage: "English")))
        XCTAssertNil(CorrectionPostProcessor.deterministicFastPathText(for: "好的", promptConfiguration: makeConfig(selectedText: "some selection")))
        XCTAssertNil(CorrectionPostProcessor.deterministicFastPathText(for: "好的", promptConfiguration: makeConfig(systemPromptTemplate: "custom prompt")))
        XCTAssertNil(CorrectionPostProcessor.deterministicFastPathText(for: "好的", promptConfiguration: makeConfig(), fallbackText: "不同"))
        XCTAssertNil(CorrectionPostProcessor.deterministicFastPathText(for: "嗯", promptConfiguration: makeConfig()))
        XCTAssertNil(CorrectionPostProcessor.deterministicFastPathText(for: "可以吗", promptConfiguration: makeConfig()))
        XCTAssertNil(CorrectionPostProcessor.deterministicFastPathText(for: "树枝叶", promptConfiguration: makeConfig(vocabulary: "设置页")))
        XCTAssertNil(CorrectionPostProcessor.deterministicFastPathText(for: "好的没有问题谢谢", promptConfiguration: makeConfig()))

        // Verify CorrectionPostProcessor.correctedTextWithTrace takes the fast path without invoking any backend!
        let result = try await CorrectionPostProcessor.shared.correctedTextWithTrace(
            for: "好的。",
            requiresEnabled: false,
            backend: .remote,
            promptConfiguration: makeConfig(punctuationStyle: .omitFinal)
        )
        XCTAssertEqual(result.text, "好的")
        XCTAssertEqual(result.metadata["fast_path"], "true")

        // Verify makeIncrementalTurnClient() is nonisolated (callable synchronously without await).
        _ = CorrectionPostProcessor.shared.makeIncrementalTurnClient()
    }

    // MARK: - 3. Remote LLM: Ark Thinking, GPT-5 Effort, SSE Streaming, Early Abort, TTFT Retry, Keychain Cache

    func testArkThinkingPayloadAndOpenAIGPT5MinimalReasoningEffort() {
        let profile = LocalLLMGenerationProfile.currentCorrection(for: "你好")
        let messages = [["role": "user", "content": "你好"]]

        // Ark disabled
        let arkDisabledConfig = RemoteLLMConfiguration(
            provider: .ark,
            baseURL: "https://ark.cn-beijing.volces.com/api/v3",
            apiKey: "sk-test",
            model: "deepseek-v3-2",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .disabled
        )
        let arkDisabledBody = RemoteLLMPostProcessor.chatBody(
            messages: messages,
            configuration: arkDisabledConfig,
            generationProfile: profile
        )
        XCTAssertEqual((arkDisabledBody["thinking"] as? [String: String])?["type"], "disabled")
        XCTAssertNil(arkDisabledBody["enable_thinking"], "Ark should use thinking.type instead of enable_thinking.")
        XCTAssertEqual(arkDisabledBody["stream"] as? Bool, true)

        // Ark enabled
        let arkEnabledConfig = RemoteLLMConfiguration(
            provider: .ark,
            baseURL: "https://ark.cn-beijing.volces.com/api/v3",
            apiKey: "sk-test",
            model: "deepseek-v3-2",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .enabled
        )
        let arkEnabledBody = RemoteLLMPostProcessor.chatBody(
            messages: messages,
            configuration: arkEnabledConfig,
            generationProfile: profile
        )
        XCTAssertEqual((arkEnabledBody["thinking"] as? [String: String])?["type"], "enabled")

        // OpenAI gpt-5-mini disabled -> minimal
        let gpt5Disabled = RemoteLLMConfiguration(
            provider: .openai,
            baseURL: "https://api.openai.com/v1",
            apiKey: "sk-test",
            model: "gpt-5-mini",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .disabled
        )
        let gpt5DisabledBody = RemoteLLMPostProcessor.chatBody(
            messages: messages,
            configuration: gpt5Disabled,
            generationProfile: profile
        )
        XCTAssertEqual(gpt5DisabledBody["reasoning_effort"] as? String, "minimal")

        // OpenAI gpt-5 enabled -> medium
        let gpt5Enabled = RemoteLLMConfiguration(
            provider: .openai,
            baseURL: "https://api.openai.com/v1",
            apiKey: "sk-test",
            model: "gpt-5",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .enabled
        )
        let gpt5EnabledBody = RemoteLLMPostProcessor.chatBody(
            messages: messages,
            configuration: gpt5Enabled,
            generationProfile: profile
        )
        XCTAssertEqual(gpt5EnabledBody["reasoning_effort"] as? String, "medium")

        // OpenAI o3-mini disabled -> low
        let o3Disabled = RemoteLLMConfiguration(
            provider: .openai,
            baseURL: "https://api.openai.com/v1",
            apiKey: "sk-test",
            model: "o3-mini",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .disabled
        )
        let o3DisabledBody = RemoteLLMPostProcessor.chatBody(
            messages: messages,
            configuration: o3Disabled,
            generationProfile: profile
        )
        XCTAssertEqual(o3DisabledBody["reasoning_effort"] as? String, "low")

        // Dedicated URLSession configuration check
        let sessionConfig = RemoteLLMPostProcessor.sharedSession.configuration
        XCTAssertFalse(sessionConfig.waitsForConnectivity)
        XCTAssertEqual(sessionConfig.requestCachePolicy, .reloadIgnoringLocalCacheData)
    }

    func testRemoteSSEStreamingAccumulatesChunksAndFallsBackToJSON() async throws {
        MockPerfStreamURLProtocol.reset()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockPerfStreamURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        let processor = RemoteLLMPostProcessor()
        let config = RemoteLLMConfiguration(
            provider: .deepseek,
            baseURL: "https://stream-test.example.com/v1",
            apiKey: "sk-test",
            model: "deepseek-chat",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .disabled
        )
        let profile = LocalLLMGenerationProfile.currentCorrection(for: "你好世界")

        // 1. Multi-chunk SSE response
        let sseBody = """
        data: {"choices":[{"delta":{"role":"assistant"}}]}

        data: {"choices":[{"delta":{"content":"你好，"}}]}

        data: {"choices":[{"delta":{"content":"世界！"}}]}

        data: [DONE]

        """
        MockPerfStreamURLProtocol.enqueue(.sse(statusCode: 200, chunks: [sseBody], delaySeconds: 0))

        let streamed = try await processor.sendMultiTurnChatCompletion(
            messages: [["role": "user", "content": "你好世界"]],
            configuration: config,
            generationProfile: profile,
            session: session,
            expectedOriginalLength: 4
        )
        XCTAssertEqual(streamed, "你好，世界！")

        // 2. Graceful JSON fallback when server ignores stream: true
        let jsonBody = #"{"choices":[{"message":{"content":"普通 JSON 返回。"}}]}"#
        MockPerfStreamURLProtocol.enqueue(.json(statusCode: 200, body: jsonBody, delaySeconds: 0))

        let fallback = try await processor.sendMultiTurnChatCompletion(
            messages: [["role": "user", "content": "你好世界"]],
            configuration: config,
            generationProfile: profile,
            session: session,
            expectedOriginalLength: 4
        )
        XCTAssertEqual(fallback, "普通 JSON 返回。")
    }

    func testRemoteSSEEarlyAbortTriggersOnBlockedPrefixThinkAndRunawayLength() async {
        // Unit-level earlyAbortReason checks
        XCTAssertEqual(
            RemoteLLMPostProcessor.earlyAbortReason(
                for: "思考过程：先分析",
                reasoningEnabled: false,
                expectedOriginalLength: 10
            ),
            "blocked_prefix"
        )
        XCTAssertEqual(
            RemoteLLMPostProcessor.earlyAbortReason(
                for: "<think>Let me analyze",
                reasoningEnabled: false,
                expectedOriginalLength: 10
            ),
            "unexpected_think_block"
        )
        // Empty Qwen3 think block must NOT abort!
        XCTAssertNil(
            RemoteLLMPostProcessor.earlyAbortReason(
                for: "<think>\n\n</think>\n好的",
                reasoningEnabled: false,
                expectedOriginalLength: 10
            )
        )
        XCTAssertEqual(
            RemoteLLMPostProcessor.earlyAbortReason(
                for: String(repeating: "长", count: 200),
                reasoningEnabled: false,
                expectedOriginalLength: 10
            ),
            "runaway_length"
        )

        // End-to-end SSE early abort via mock protocol (and verify it does NOT retry!)
        MockPerfStreamURLProtocol.reset()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockPerfStreamURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        let processor = RemoteLLMPostProcessor()
        let config = RemoteLLMConfiguration(
            provider: .deepseek,
            baseURL: "https://abort-test.example.com/v1",
            apiKey: "sk-test",
            model: "deepseek-chat",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .disabled
        )
        let profile = LocalLLMGenerationProfile.currentCorrection(for: "你好")
        let sseThink = """
        data: {"choices":[{"delta":{"content":"<think>"}}]}

        data: {"choices":[{"delta":{"content":"先思考一下用户的意图"}}]}

        data: [DONE]

        """
        MockPerfStreamURLProtocol.enqueue(.sse(statusCode: 200, chunks: [sseThink], delaySeconds: 0))

        do {
            _ = try await processor.sendMultiTurnChatCompletion(
                messages: [["role": "user", "content": "你好"]],
                configuration: config,
                generationProfile: profile,
                session: session,
                expectedOriginalLength: 2
            )
            XCTFail("Expected earlyAborted error")
        } catch let error as RemoteLLMError {
            if case .earlyAborted(let reason) = error {
                XCTAssertEqual(reason, "unexpected_think_block")
            } else {
                XCTFail("Unexpected RemoteLLMError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
        XCTAssertEqual(
            MockPerfStreamURLProtocol.requestCount(),
            1,
            "Early abort should not trigger a retry."
        )
    }

    func testRemoteTTFTTimesOutAndRetriesOnceFast() async throws {
        MockPerfStreamURLProtocol.reset()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockPerfStreamURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        let processor = RemoteLLMPostProcessor()
        let config = RemoteLLMConfiguration(
            provider: .deepseek,
            baseURL: "https://ttft-test.example.com/v1",
            apiKey: "sk-test",
            model: "deepseek-chat",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .disabled
        )
        let profile = LocalLLMGenerationProfile.currentCorrection(for: "你好")

        // Attempt 1 stalls past 0.15s TTFT deadline; Attempt 2 succeeds immediately.
        MockPerfStreamURLProtocol.enqueue(.sse(
            statusCode: 200,
            chunks: ["data: {\"choices\":[{\"delta\":{\"content\":\"太慢了\"}}]}\n\ndata: [DONE]\n\n"],
            delaySeconds: 1.0
        ))
        MockPerfStreamURLProtocol.enqueue(.sse(
            statusCode: 200,
            chunks: ["data: {\"choices\":[{\"delta\":{\"content\":\"重试成功！\"}}]}\n\ndata: [DONE]\n\n"],
            delaySeconds: 0
        ))

        let result = try await processor.sendMultiTurnChatCompletion(
            messages: [["role": "user", "content": "你好"]],
            configuration: config,
            generationProfile: profile,
            session: session,
            ttftTimeoutSeconds: 0.15,
            expectedOriginalLength: 2,
            maxRetries: 1
        )
        XCTAssertEqual(result, "重试成功！")
        XCTAssertEqual(MockPerfStreamURLProtocol.requestCount(), 2)
    }

    func testRemoteCredentialStoreCachesReadsAndUpdatesOnWriteAndDelete() throws {
        let storage = MockKeychainStorage()
        let store = RemoteLLMCredentialStore(
            readFromKeychain: { profile in storage.read(profile.id) },
            writeToKeychain: { value, profile in storage.write(value, for: profile.id) }
        )
        let profile = RemoteLLMModelProfile(
            id: "test-profile-1",
            provider: .ark,
            displayName: "Ark Test",
            baseURL: "https://ark.cn-beijing.volces.com/api/v3",
            model: "deepseek-v3-2"
        )

        // Miss is cached too so Keychain isn't spammed for unconfigured profiles.
        XCTAssertNil(store.apiKey(profile: profile))
        XCTAssertNil(store.apiKey(profile: profile))
        XCTAssertEqual(storage.readCount, 1)

        // Setting key updates cache immediately -> subsequent reads hit memory only.
        try store.setAPIKey("  sk-cached-123  ", profile: profile)
        XCTAssertEqual(store.apiKey(profile: profile), "sk-cached-123")
        XCTAssertEqual(store.apiKey(profile: profile), "sk-cached-123")
        XCTAssertEqual(storage.readCount, 1)

        // Clearing key updates cache to nil.
        try store.setAPIKey("   ", profile: profile)
        XCTAssertNil(store.apiKey(profile: profile))
        XCTAssertEqual(storage.readCount, 1)

        // Explicit clearCache forces a fresh Keychain read.
        store.clearCache(profileID: profile.id)
        XCTAssertNil(store.apiKey(profile: profile))
        XCTAssertEqual(storage.readCount, 2)
    }

    func testRemoteSettingsStoreProfilesCacheAvoidsRepeatedJSONDecoding() {
        let previousProfiles = RemoteLLMSettingsStore.profiles
        let previousSelectedID = RemoteLLMSettingsStore.selectedProfileID
        defer {
            RemoteLLMSettingsStore.profiles = previousProfiles
            RemoteLLMSettingsStore.selectedProfileID = previousSelectedID
        }

        let p1 = RemoteLLMModelProfile(
            id: "perf-test-p1",
            provider: .ark,
            displayName: "Ark",
            baseURL: "https://ark.cn-beijing.volces.com/api/v3",
            model: "deepseek-v3-2"
        )
        let p2 = RemoteLLMModelProfile(
            id: "perf-test-p2",
            provider: .openai,
            displayName: "OpenAI",
            baseURL: "https://api.openai.com/v1",
            model: "gpt-5-mini"
        )
        RemoteLLMSettingsStore.profiles = [p1, p2]
        RemoteLLMSettingsStore.selectedProfileID = p2.id

        let decodesBefore = RemoteLLMSettingsStore.debugProfilesDecodeCount
        XCTAssertEqual(RemoteLLMSettingsStore.selectedProfile?.id, p2.id)
        XCTAssertEqual(RemoteLLMSettingsStore.selectedProfile?.id, p2.id)
        XCTAssertEqual(RemoteLLMSettingsStore.selectedProfileID, p2.id)
        XCTAssertEqual(
            RemoteLLMSettingsStore.debugProfilesDecodeCount,
            decodesBefore,
            "Cached profiles should serve selectedProfile and selectedProfileID with zero extra JSON decodes."
        )
    }

    // MARK: - 4. Incremental Revision Turn 2+ Context Stripping & Lowered Activation Threshold

    func testIncrementalRevisionDefaultActivationIs15SecondsAndTurn2StripsContextAndInstructions() async {
        XCTAssertEqual(IncrementalRevisionPolicy.default.activationSeconds, 15)

        let client = RecordingIncrementalTurnClient()
        let policy = IncrementalRevisionPolicy(
            activationSeconds: 15,
            minChunkChars: 18,
            maxChunkChars: 80,
            clauseFallbackChars: 50,
            tailSafetyChars: 10,
            requiredStableUpdates: 2
        )
        let config = LocalLLMPromptConfiguration(
            systemPromptTemplate: LocalLLMSettingsStore.defaultSystemPrompt,
            userPromptTemplate: LocalLLMSettingsStore.defaultUserPromptTemplate,
            vocabulary: "textarea",
            punctuationStyle: .complete,
            removeFillerWords: true,
            softenEmotionalLanguage: false,
            outputStyle: .original,
            outputStyleStrength: .medium,
            customOutputStyleInstruction: "",
            environmentContext: "current_time: 2026-12-18 15:00\nfrontmost_app: Cursor",
            activeAppBundleID: "com.todesktop.230313mzl4w4u92",
            userIdentity: "developer",
            selectedText: "",
            translationLanguage: "",
            recentDictationContext: "刚刚在讨论 KV cache"
        )
        let coordinator = IncrementalRevisionCoordinator(
            turnClient: client,
            promptConfiguration: config,
            policy: policy
        )

        let chunk1 = "第一段在十五秒后已经稳定可以进入多轮润色。"
        let chunk2 = "第二段接着提到 text area 里的具体交互细节。"
        let tail = "最后一句收尾"

        await coordinator.handleUpdate(
            fullText: chunk1 + "继续说",
            nativeStablePrefix: chunk1,
            elapsedSeconds: 16
        )
        await coordinator.handleUpdate(
            fullText: chunk1 + chunk2 + "尾巴",
            nativeStablePrefix: chunk1 + chunk2,
            elapsedSeconds: 22
        )

        let outcome = await coordinator.finalize(finalRawText: chunk1 + chunk2 + tail)
        guard case .completed = outcome else {
            return XCTFail("Expected incremental revision to complete")
        }

        let turns = await client.turns
        XCTAssertEqual(turns.count, 3)

        // Turn 1: full system instructions + environmentContext + recentDictationContext
        XCTAssertTrue(turns[0].isFirstTurn)
        XCTAssertFalse(turns[0].instructions.isEmpty)
        XCTAssertTrue(turns[0].userPrompt.contains("<context>"))
        XCTAssertTrue(turns[0].userPrompt.contains("<recent_context>"))

        // Turn 2 & Turn 3 (tail): skip instructions AND strip environment/recent context,
        // while still keeping per-chunk vocabulary candidates!
        for index in 1..<turns.count {
            XCTAssertFalse(turns[index].isFirstTurn)
            XCTAssertEqual(turns[index].instructions, "")
            XCTAssertFalse(turns[index].userPrompt.contains("<context>"))
            XCTAssertFalse(turns[index].userPrompt.contains("<recent_context>"))
        }
        XCTAssertTrue(turns[1].userPrompt.contains("text area => textarea"))
    }

    // MARK: - 5. Spark2_5 Configuration Sliding Window

    func testSpark2_5ConfigurationRespectsCustomSlidingWindow() throws {
        let json = """
        {
          "model_type": "spark2_5",
          "hidden_size": 64,
          "intermediate_size": 128,
          "num_hidden_layers": 2,
          "num_attention_heads": 4,
          "num_key_value_heads": 2,
          "head_dim": 16,
          "vocab_size": 256,
          "layer_types": ["sliding_attention", "full_attention"],
          "rope_parameters": {
            "sliding_attention": { "rope_theta": 10000 },
            "full_attention": { "rope_theta": 10000 }
          },
          "sliding_window": 256,
          "rms_norm_eps": 1e-6,
          "max_position_embeddings": 2048,
          "attention_bias": false,
          "mlp_bias": false,
          "hidden_act": "gelu",
          "gate_attn_act_mode": "sigmoid",
          "headwise_attn_output_gate": true,
          "tie_word_embeddings": true
        }
        """
        let config = try JSONDecoder().decode(Spark2_5Configuration.self, from: Data(json.utf8))
        XCTAssertEqual(config.slidingWindow, 256)
    }

    // MARK: - 6. Non-Blocking PromptSnapshotStore

    func testPromptSnapshotStoreReturnsImmediatelyWritesAsyncDeduplicatesAndPrunes() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("douvo-snapshot-tests-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tempDir)
        }

        let store = PromptSnapshotStore(directoryURL: tempDir, maxSnapshots: 3)

        let url1 = await store.saveIfChanged(systemPrompt: "SYS_1", userPrompt: "USR_1")
        XCTAssertNotNil(url1)
        // Same signature returns the same URL without scheduling a duplicate file.
        let url1Dup = await store.saveIfChanged(systemPrompt: "SYS_1", userPrompt: "USR_1")
        XCTAssertEqual(url1, url1Dup)

        // Rapidly save 4 more distinct snapshots to verify collision disambiguation + pruning to 3.
        let url2 = await store.saveIfChanged(systemPrompt: "SYS_2", userPrompt: "USR_2")
        let url3 = await store.saveIfChanged(systemPrompt: "SYS_3", userPrompt: "USR_3")
        let url4 = await store.saveIfChanged(systemPrompt: "SYS_4", userPrompt: "USR_4")
        let url5 = await store.saveIfChanged(systemPrompt: "SYS_5", userPrompt: "USR_5")

        let allURLs = [url1, url2, url3, url4, url5].compactMap { $0 }
        XCTAssertEqual(Set(allURLs).count, 5, "Distinct saves even within the same millisecond must get unique paths.")

        await store.flushPendingWrites()

        let files = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "txt" }
        XCTAssertEqual(files.count, 3, "Old snapshots should be pruned down to maxSnapshots.")

        let latestContent = try String(contentsOf: url5!, encoding: .utf8)
        XCTAssertTrue(latestContent.contains("SYS_5"))
        XCTAssertTrue(latestContent.contains("USR_5"))
    }
}

// MARK: - Test Doubles

private final class MockKeychainStorage: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [String: String] = [:]
    private var reads = 0

    var readCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return reads
    }

    func read(_ id: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        reads += 1
        return values[id]
    }

    func write(_ value: String, for id: String) {
        lock.lock()
        defer { lock.unlock() }
        if value.isEmpty {
            values.removeValue(forKey: id)
        } else {
            values[id] = value
        }
    }
}

private actor RecordingIncrementalTurnClient: IncrementalRevisionTurnClient {
    struct RecordedTurn: Sendable {
        let chunk: String
        let isFirstTurn: Bool
        let instructions: String
        let userPrompt: String
    }

    nonisolated let backendName = "mock"
    nonisolated let modelName = "mock-model"

    private(set) var turns: [RecordedTurn] = []

    func reviseTurn(
        chunk: String,
        isFirstTurn: Bool,
        instructions: String,
        userPrompt: String,
        generationProfile: LocalLLMGenerationProfile
    ) async throws -> String {
        turns.append(RecordedTurn(
            chunk: chunk,
            isFirstTurn: isFirstTurn,
            instructions: instructions,
            userPrompt: userPrompt
        ))
        return chunk
    }

    func release() async {}
}

private enum MockPerfStreamResponse: Sendable {
    case sse(statusCode: Int, chunks: [String], delaySeconds: TimeInterval)
    case json(statusCode: Int, body: String, delaySeconds: TimeInterval)
}

private final class MockPerfStreamState: @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [MockPerfStreamResponse] = []
    private var count = 0

    func reset() {
        lock.lock()
        queue.removeAll()
        count = 0
        lock.unlock()
    }

    func enqueue(_ response: MockPerfStreamResponse) {
        lock.lock()
        queue.append(response)
        lock.unlock()
    }

    func dequeue() -> MockPerfStreamResponse {
        lock.lock()
        defer { lock.unlock() }
        count += 1
        if queue.isEmpty {
            return .json(statusCode: 200, body: #"{"choices":[{"message":{"content":"ok"}}]}"#, delaySeconds: 0)
        }
        return queue.removeFirst()
    }

    func requestCount() -> Int {
        lock.lock()
        defer { lock.unlock() }
        return count
    }
}

private final class MockPerfStreamURLProtocol: URLProtocol {
    private final class WeakRef: @unchecked Sendable {
        weak var value: MockPerfStreamURLProtocol?
        init(_ value: MockPerfStreamURLProtocol) { self.value = value }
    }

    private static let state = MockPerfStreamState()
    private let cancelledLock = NSLock()
    private var isStopped = false

    static func reset() { state.reset() }
    static func enqueue(_ response: MockPerfStreamResponse) { state.enqueue(response) }
    static func requestCount() -> Int { state.requestCount() }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let next = Self.state.dequeue()
        let url = request.url!
        let weakSelf = WeakRef(self)

        let deliver: @Sendable () -> Void = {
            guard let proto = weakSelf.value else { return }
            proto.cancelledLock.lock()
            let stopped = proto.isStopped
            proto.cancelledLock.unlock()
            guard !stopped else { return }

            switch next {
            case .sse(let statusCode, let chunks, _):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "text/event-stream; charset=utf-8"]
                )!
                proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                for chunk in chunks {
                    proto.cancelledLock.lock()
                    let aborted = proto.isStopped
                    proto.cancelledLock.unlock()
                    if aborted { return }
                    proto.client?.urlProtocol(proto, didLoad: Data(chunk.utf8))
                }
                proto.client?.urlProtocolDidFinishLoading(proto)

            case .json(let statusCode, let body, _):
                let response = HTTPURLResponse(
                    url: url,
                    statusCode: statusCode,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Type": "application/json"]
                )!
                proto.client?.urlProtocol(proto, didReceive: response, cacheStoragePolicy: .notAllowed)
                proto.client?.urlProtocol(proto, didLoad: Data(body.utf8))
                proto.client?.urlProtocolDidFinishLoading(proto)
            }
        }

        let delay: TimeInterval
        switch next {
        case .sse(_, _, let d), .json(_, _, let d):
            delay = d
        }

        if delay > 0 {
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + delay, execute: deliver)
        } else {
            deliver()
        }
    }

    override func stopLoading() {
        cancelledLock.lock()
        isStopped = true
        cancelledLock.unlock()
    }
}
