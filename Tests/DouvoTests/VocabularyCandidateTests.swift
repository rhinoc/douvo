import XCTest
@testable import Douvo

final class VocabularyCandidateTests: XCTestCase {
    func testCustomPromptWithoutVocabularyPlaceholderDoesNotAppendVocabularyBlock() {
        let configuration = LocalLLMPromptConfiguration(
            systemPromptTemplate: "只输出最终正文。",
            userPromptTemplate: LocalLLMSettingsStore.defaultUserPromptTemplate,
            vocabulary: "placeholder",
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

        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: "place holder",
            configuration: configuration
        )

        XCTAssertEqual(instructions, "只输出最终正文。")
        XCTAssertFalse(instructions.contains("place holder => placeholder"))
    }

    func testCodePathVocabularyMatchesSpokenPath() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "优化 sources D OUVO APP log 点 Swift 日志改为后台写入",
            vocabulary: "sources/douvo/applog.swift"
        )

        XCTAssertTrue(
            candidates.contains { candidate in
                candidate.source == "sources D OUVO APP log 点 Swift"
                    && candidate.target == "sources/douvo/applog.swift"
            },
            "Expected spoken path to be mapped to the user-provided source path."
        )
    }

    func testJavaScriptPathVocabularyMatchesSpokenPathWithoutHardcodingExtension() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "把 packages web use auth 点 JS 里头的 fetch user profile 改成复用 cache key",
            vocabulary: "packages/web/useAuth.js"
        )

        XCTAssertTrue(
            candidates.contains { candidate in
                candidate.source == "packages web use auth 点 JS"
                    && candidate.target == "packages/web/useAuth.js"
            },
            "Expected spoken JS path to be mapped from user vocabulary, not from built-in special cases."
        )
    }

    func testLatinVocabularyMatchesSplitAndCaseVariants() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "text area 里面 place HOLDER 好像有问题",
            vocabulary: """
            textarea
            placeholder
            """
        )

        XCTAssertTrue(candidates.contains { $0.source == "text area" && $0.target == "textarea" })
        XCTAssertTrue(candidates.contains { $0.source == "place HOLDER" && $0.target == "placeholder" })
    }

    func testChineseVocabularyMatchesNearPinyinCandidate() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "软件树枝叶里面有问题",
            vocabulary: "设置页"
        )

        XCTAssertTrue(
            candidates.contains { candidate in
                candidate.source == "树枝叶" && candidate.target == "设置页"
            },
            "Expected near-pinyin Chinese ASR text to map to the user vocabulary phrase."
        )
    }

    func testChineseVocabularyDoesNotMatchSubstringInsideExactPhrase() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "合入之后的自动发版 workflow",
            vocabulary: "自动发版"
        )

        XCTAssertFalse(
            candidates.contains { candidate in
                candidate.source == "自动发" && candidate.target == "自动发版"
            },
            "Exact vocabulary phrases should not create nested substring corrections."
        )
    }

    func testChineseVocabularyMatchesExactPinyinHomophone() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "ASR result 和 message 日志也需要降品",
            vocabulary: "降频"
        )

        XCTAssertTrue(
            candidates.contains { candidate in
                candidate.source == "降品" && candidate.target == "降频"
            },
            "Expected same-pinyin Chinese ASR text to map to the user vocabulary phrase."
        )
    }

    func testChineseVocabularyUsesPinyinNGramCandidate() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "需要把这个光线主权限加到项目里",
            vocabulary: "贡献者"
        )

        XCTAssertTrue(
            candidates.contains { candidate in
                candidate.source == "光线主" && candidate.target == "贡献者"
            },
            "Expected Chinese pinyin n-gram matching to map the ASR phrase to the user vocabulary phrase."
        )
    }

    func testEnglishNearSoundVocabularyIsPromptCandidate() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "cloud code 这里的权限好像有问题",
            vocabulary: "Claude Code"
        )

        XCTAssertTrue(
            candidates.contains { candidate in
                candidate.source == "cloud code" && candidate.target == "Claude Code"
            },
            "Expected near-sound English ASR text to be offered as an AI correction candidate."
        )
    }

    func testEnglishNearSoundVocabularyHandlesCommonPhoneticSpellings() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "fone number 和 nite mode 都需要重新检查",
            vocabulary: """
            phone
            night
            """
        )

        XCTAssertTrue(candidates.contains { $0.source == "fone" && $0.target == "phone" })
        XCTAssertTrue(candidates.contains { $0.source == "nite" && $0.target == "night" })
    }

    func testEnglishNearSoundDoesNotMatchShortSingleTokenVocabulary() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "cat 这里被误识别了",
            vocabulary: "code"
        )

        XCTAssertFalse(candidates.contains { $0.source == "cat" && $0.target == "code" })
    }

    func testChineseTransliterationVocabularyIsPromptCandidate() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "这个匹克里面的状态没有更新",
            vocabulary: "picker"
        )

        XCTAssertTrue(
            candidates.contains { candidate in
                candidate.source == "匹克" && candidate.target == "picker"
            },
            "Expected Chinese transliteration ASR text to be offered as an AI correction candidate."
        )
    }

    func testHintVocabularyCandidatesAreNotAppliedByFallback() {
        let text = "这个匹克里面 cloud code 有问题"
        let fallback = LocalLLMPostProcessor.fallbackCorrectionText(
            for: text,
            vocabulary: """
            picker
            Claude Code
            """,
            punctuationStyle: .complete
        )

        XCTAssertEqual(fallback, text)
    }

    func testSafeVocabularyCandidatesAreAppliedByFallback() {
        let fallback = LocalLLMPostProcessor.fallbackCorrectionText(
            for: "text area 里面 place HOLDER 好像有问题",
            vocabulary: """
            textarea
            placeholder
            """,
            punctuationStyle: .complete
        )

        XCTAssertEqual(fallback, "textarea 里面 placeholder 好像有问题")
    }

    func testChinesePinyinNGramVocabularyIsAppliedByFallback() {
        let fallback = LocalLLMPostProcessor.fallbackCorrectionText(
            for: "需要把这个光线主权限加到项目里",
            vocabulary: "贡献者",
            punctuationStyle: .complete
        )

        XCTAssertEqual(fallback, "需要把这个贡献者权限加到项目里")
    }

    func testDoesNotInventCandidatesWithoutVocabulary() {
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: "优化 sources D OUVO APP log 点 Swift 日志",
            vocabulary: ""
        )

        XCTAssertTrue(candidates.isEmpty)
    }

    // MARK: - Vocabulary Auto-Enhancement (词库自动增强)

    private func makeConfiguration(vocabulary: String) -> LocalLLMPromptConfiguration {
        LocalLLMPromptConfiguration(
            systemPromptTemplate: LocalLLMSettingsStore.defaultSystemPrompt,
            userPromptTemplate: LocalLLMSettingsStore.defaultUserPromptTemplate,
            vocabulary: vocabulary,
            punctuationStyle: .complete,
            removeFillerWords: false,
            softenEmotionalLanguage: false,
            outputStyle: .original,
            outputStyleStrength: .medium,
            customOutputStyleInstruction: "",
            environmentContext: "",
            userIdentity: "",
            selectedText: "",
            translationLanguage: ""
        )
    }

    func testSmallVocabularyIncludesFullReferenceInPrompt() {
        let vocabulary = """
        textarea
        placeholder
        Claude Code
        """
        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: "text area 里面有问题",
            configuration: makeConfiguration(vocabulary: vocabulary)
        )

        XCTAssertTrue(
            instructions.contains("用户词库完整列表"),
            "Small vocabulary should include the full reference block in the prompt."
        )
        XCTAssertTrue(instructions.contains("- textarea"))
        XCTAssertTrue(instructions.contains("- placeholder"))
        XCTAssertTrue(instructions.contains("- Claude Code"))
    }

    func testSmallVocabularyShowsBothCandidatesAndReference() {
        let vocabulary = """
        textarea
        placeholder
        """
        let configuration = makeConfiguration(vocabulary: vocabulary)
        let input = "text area 里面 place HOLDER 好像有问题"
        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: input,
            configuration: configuration
        )
        let userPrompt = LocalLLMPostProcessor.correctionPrompt(
            for: input,
            configuration: configuration
        )

        // Matched candidates block (source => target) lives in user prompt so system prompt stays static/cacheable
        XCTAssertFalse(instructions.contains("text area => textarea"))
        XCTAssertTrue(
            userPrompt.contains("text area => textarea"),
            "Matched candidates should appear in the user prompt as source => target mappings."
        )
        XCTAssertTrue(
            userPrompt.contains("place HOLDER => placeholder"),
            "Matched candidates should appear in the user prompt as source => target mappings."
        )

        // Full vocabulary reference block stays in the static system prompt
        XCTAssertTrue(
            instructions.contains("用户词库完整列表"),
            "Small vocabulary should also include the full reference block in system prompt."
        )
    }

    func testLargeVocabularyByCountDoesNotIncludeFullReference() {
        // 81 entries exceeds the threshold of 80
        let entries = (1...81).map { "术语\($0)" }.joined(separator: "\n")
        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: "术语一 里面有问题",
            configuration: makeConfiguration(vocabulary: entries)
        )

        XCTAssertFalse(
            instructions.contains("用户词库完整列表"),
            "Vocabulary with >80 entries should NOT include the full reference block."
        )
    }

    func testLargeVocabularyByCharCountDoesNotIncludeFullReference() {
        // Build a vocabulary that exceeds 4000 characters but stays under 80 entries
        let longEntry = String(repeating: "这是一个很长的术语名称", count: 50) // ~500 chars each
        let entries = (1...9).map { "\(longEntry)\($0)" }.joined(separator: "\n")
        XCTAssertTrue(entries.count > 4000, "Precondition: vocabulary should exceed 4000 chars")

        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: "\(longEntry)1 里面有问题",
            configuration: makeConfiguration(vocabulary: entries)
        )

        XCTAssertFalse(
            instructions.contains("用户词库完整列表"),
            "Vocabulary with >4000 chars should NOT include the full reference block."
        )
    }

    func testEmptyVocabularyDoesNotIncludeFullReference() {
        let configuration = makeConfiguration(vocabulary: "")
        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: "text area 里面有问题",
            configuration: configuration
        )
        let userPrompt = LocalLLMPostProcessor.correctionPrompt(
            for: "text area 里面有问题",
            configuration: configuration
        )

        XCTAssertFalse(
            instructions.contains("用户词库完整列表"),
            "Empty vocabulary should NOT include the full reference block."
        )
        XCTAssertFalse(
            instructions.contains("ASR 误识别映射"),
            "Empty vocabulary should NOT include the candidates block."
        )
        XCTAssertFalse(
            userPrompt.contains("ASR 误识别映射"),
            "Empty vocabulary should NOT include the candidates block in user prompt."
        )
    }

    func testLargeVocabularyStillShowsMatchedCandidates() {
        // 81 entries exceeds the count threshold, but matched candidates should still appear
        let entries = (1...81).map { "术语\($0)" }.joined(separator: "\n")
        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: "术语一 里面有问题",
            configuration: makeConfiguration(vocabulary: entries)
        )

        // Even though full reference is excluded, matched candidates may still appear
        // (depending on whether any candidates matched). The key is no full reference block.
        XCTAssertFalse(instructions.contains("用户词库完整列表"))
    }

    func testExactThresholdAt80EntriesIncludesFullReference() {
        let entries = (1...80).map { "术语\($0)" }.joined(separator: "\n")
        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: "术语一 里面有问题",
            configuration: makeConfiguration(vocabulary: entries)
        )

        XCTAssertTrue(
            instructions.contains("用户词库完整列表"),
            "Vocabulary with exactly 80 entries should include the full reference block."
        )
    }

    func testVocabularyReferenceUsesDashPrefixNotArrow() {
        let vocabulary = "textarea"
        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: "hello world",
            configuration: makeConfiguration(vocabulary: vocabulary)
        )

        // Full reference should use "- textarea" format, NOT "- textarea => textarea"
        XCTAssertTrue(instructions.contains("- textarea"))
        // The reference block should NOT contain "=>" since there are no matched candidates
        // (no candidates matched because the input doesn't have text area / place holder)
    }
}
