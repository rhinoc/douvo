import XCTest
@testable import Douvo

final class VocabularyLexiconTests: XCTestCase {
    func testParsesPlainTermsAliasesAndAppScopes() {
        let raw = """
        # Global terms
        Douvo, Qwen3-ASR
        pray, 背 => pre
        凡齐 -> 繁齐

        [com.tencent.xinWeChat]
        微信群名
        小凡 => 小繁
        """

        let entries = VocabularyLexicon.parseEntries(from: raw)
        XCTAssertEqual(entries.count, 6)
        XCTAssertEqual(entries[0], VocabularyLexiconEntry(target: "Douvo", aliases: [], appScope: nil))
        XCTAssertEqual(entries[1], VocabularyLexiconEntry(target: "Qwen3-ASR", aliases: [], appScope: nil))
        XCTAssertEqual(entries[2], VocabularyLexiconEntry(target: "pre", aliases: ["pray", "背"], appScope: nil))
        XCTAssertEqual(entries[3], VocabularyLexiconEntry(target: "繁齐", aliases: ["凡齐"], appScope: nil))
        XCTAssertEqual(entries[4], VocabularyLexiconEntry(target: "微信群名", aliases: [], appScope: "com.tencent.xinWeChat"))
        XCTAssertEqual(entries[5], VocabularyLexiconEntry(target: "小繁", aliases: ["小凡"], appScope: "com.tencent.xinWeChat"))

        // Semicolons allow mixing plain terms and alias rules on a single CLI line.
        let singleLine = VocabularyLexicon.parseEntries(from: "繁齐; Douvo; Qwen3-ASR; pray, 背 => pre")
        XCTAssertEqual(singleLine.count, 4)
        XCTAssertEqual(singleLine[0].target, "繁齐")
        XCTAssertEqual(singleLine[1].target, "Douvo")
        XCTAssertEqual(singleLine[2].target, "Qwen3-ASR")
        XCTAssertEqual(singleLine[3], VocabularyLexiconEntry(target: "pre", aliases: ["pray", "背"], appScope: nil))
    }

    func testRankedASRHotwordsExcludesAliasesAndRanksByScopeFrequencyAndRecency() {
        let raw = """
        Alpha
        Beta
        pray, 背 => pre
        凡齐 => 繁齐

        [WeChat]
        微信专属词
        """

        let stats: [String: VocabularyUsageStat] = [
            "pre": VocabularyUsageStat(hitCount: 5, lastUsedAt: 1_000),
            "beta": VocabularyUsageStat(hitCount: 2, lastUsedAt: 2_000),
            "alpha": VocabularyUsageStat(hitCount: 2, lastUsedAt: 500)
        ]

        let wechatHotwords = VocabularyLexicon.rankedASRHotwords(
            from: raw,
            activeAppBundleID: "com.tencent.xinWeChat",
            usageStats: stats
        )
        // App-scoped term first, then highest hit count ("pre"), then tie-break by recency ("Beta" > "Alpha"), then "繁齐".
        XCTAssertEqual(wechatHotwords, ["微信专属词", "pre", "Beta", "Alpha", "繁齐"])
        // Aliases must NEVER be passed as ASR hotwords.
        XCTAssertFalse(wechatHotwords.contains("pray"))
        XCTAssertFalse(wechatHotwords.contains("背"))
        XCTAssertFalse(wechatHotwords.contains("凡齐"))

        // Outside WeChat, WeChat-scoped term is excluded.
        let cursorHotwords = VocabularyLexicon.rankedASRHotwords(
            from: raw,
            activeAppBundleID: "com.todesktop.cursor",
            usageStats: stats,
            limit: 3
        )
        XCTAssertEqual(cursorHotwords, ["pre", "Beta", "Alpha"])
    }

    func testAndroidPersonalLexiconExtractsTargetsOnly() {
        let raw = """
        Douvo, Qwen3-ASR
        pray, 背 => pre
        [WeChat]
        凡齐 => 繁齐
        """
        XCTAssertEqual(
            DoubaoAndroidPersonalLexicon.words(from: raw),
            ["Douvo", "Qwen3-ASR", "pre", "繁齐"]
        )
    }

    func testExplicitAliasReplacementRespectsWordBoundariesAndAppScope() {
        let raw = """
        pray, 背 => pre
        凡齐 => 繁齐

        [WeChat]
        小凡 => 小繁
        """

        let globalResult = VocabularyLexicon.applyExplicitAliases(
            to: "凡齐，一起 pray，不要 spray。",
            vocabulary: raw,
            activeAppBundleID: "com.apple.Terminal"
        )
        XCTAssertEqual(globalResult.text, "繁齐，一起 pre，不要 spray。")
        XCTAssertEqual(Set(globalResult.matchedTargets), Set(["繁齐", "pre"]))

        // WeChat-only alias should NOT fire in Terminal, but SHOULD fire in WeChat.
        let terminalResult = VocabularyLexicon.applyExplicitAliases(
            to: "叫一下小凡",
            vocabulary: raw,
            activeAppBundleID: "com.apple.Terminal"
        )
        XCTAssertEqual(terminalResult.text, "叫一下小凡")

        let wechatResult = VocabularyLexicon.applyExplicitAliases(
            to: "叫一下小凡",
            vocabulary: raw,
            activeAppBundleID: "com.tencent.xinWeChat"
        )
        XCTAssertEqual(wechatResult.text, "叫一下小繁")
    }

    func testLocalLLMPostProcessorAppliesExplicitAliasesAndRendersPromptReference() {
        let raw = """
        pray, 背 => pre
        凡齐 => 繁齐
        """

        XCTAssertEqual(
            LocalLLMPostProcessor.applyCorrectionVocabularyNormalizations(
                to: "凡齐，一起 pray.",
                vocabulary: raw
            ),
            "繁齐，一起 pre."
        )

        let config = LocalLLMPromptConfiguration(
            systemPromptTemplate: LocalLLMSettingsStore.defaultSystemPrompt,
            userPromptTemplate: LocalLLMSettingsStore.defaultUserPromptTemplate,
            vocabulary: raw,
            punctuationStyle: .complete,
            removeFillerWords: false,
            softenEmotionalLanguage: false,
            outputStyle: .original,
            outputStyleStrength: .medium,
            customOutputStyleInstruction: "",
            environmentContext: "",
            activeAppBundleID: "",
            userIdentity: "",
            selectedText: "",
            translationLanguage: ""
        )

        let bundle = LocalLLMPostProcessor.buildCorrectionPrompts(
            for: "凡齐，一起 pray.",
            configuration: config
        )
        XCTAssertTrue(bundle.instructions.contains("- pre (常见误听: pray, 背)"))
        XCTAssertTrue(bundle.instructions.contains("- 繁齐 (常见误听: 凡齐)"))
        XCTAssertTrue(bundle.safeCandidates.contains(where: { $0.source == "pray" && $0.target == "pre" }))
        XCTAssertTrue(bundle.safeCandidates.contains(where: { $0.source == "凡齐" && $0.target == "繁齐" }))
    }

    func testUsageStoreTracksAndPersistsHitCounts() {
        let suiteName = "douvo.test.vocab.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = VocabularyUsageStore(defaults: defaults, storageKey: "test.stats")
        store.recordHits(["pre", "繁齐"], now: 100)
        store.recordHits(["PRE"], now: 200)

        XCTAssertEqual(store.stat(for: "pre")?.hitCount, 2)
        XCTAssertEqual(store.stat(for: "pre")?.lastUsedAt, 200)
        XCTAssertEqual(store.stat(for: "繁齐")?.hitCount, 1)

        // Reload from UserDefaults to verify persistence.
        let reloaded = VocabularyUsageStore(defaults: defaults, storageKey: "test.stats")
        XCTAssertEqual(reloaded.stat(for: "pre")?.hitCount, 2)
    }

    func testContextMatchAndNewTermWarmupPreventStarvationBeyond80Words() {
        var lines = (1...95).map { "老词\($0)" }
        lines.append("繁齐") // #96: appears in active window title
        lines.append("新加术语") // #97: newly added within 7 days, 0 hits
        let vocab = lines.joined(separator: "\n")

        let now: TimeInterval = 1_000_000
        var stats: [String: VocabularyUsageStat] = [:]
        for i in 1...85 {
            stats["老词\(i)"] = VocabularyUsageStat(hitCount: 10, lastUsedAt: now - 3600, firstSeenAt: now - 30 * 86_400)
        }
        stats["新加术语"] = VocabularyUsageStat(hitCount: 0, lastUsedAt: 0, firstSeenAt: now - 600)

        let top80 = VocabularyLexicon.rankedASRHotwords(
            from: vocab,
            activeAppBundleID: "com.tencent.xinWeChat",
            contextText: "微信聊天窗口 - 繁齐",
            usageStats: stats,
            limit: 80,
            now: now
        )
        XCTAssertEqual(top80.count, 80)
        XCTAssertEqual(top80.first, "繁齐", "Window-title context match must jump to #1")
        XCTAssertTrue(top80.contains("新加术语"), "Newly added term must get a reserved warmup slot inside Top-80")
    }

    func testColdTailRetrieverRecallsUnseenWordsBeyondTop80() {
        var lines = (1...90).map { "常见词\($0)" }
        lines.append(contentsOf: ["繁齐", "Qwen3-ASR", "Douvo", "pre"])
        let vocab = lines.joined(separator: "\n")
        let pass1Top80 = (1...80).map { "常见词\($0)" }

        let recalled = VocabularyLexicon.retrieveColdTailHotwords(
            from: "凡奇，我们一起用刀V测试混三ASR，顺便准备一下pray。",
            vocabulary: vocab,
            alreadySentHotwords: pass1Top80,
            limit: 12
        )

        XCTAssertTrue(recalled.contains("繁齐"), "Near-pinyin CJK cold-tail word must be recalled (got \(recalled))")
        XCTAssertTrue(recalled.contains("Qwen3-ASR"), "Mixed CJK-digit-Latin cold-tail word must be recalled (got \(recalled))")
        XCTAssertTrue(recalled.contains("pre"), "Short Latin phonetic match ('pray' -> 'pre') must be recalled (got \(recalled))")
        XCTAssertTrue(recalled.contains("Douvo"), "Mixed spoken brand ('刀V' -> 'Douvo') must be recalled (got \(recalled))")

        let recalledEnglish = VocabularyLexicon.retrieveColdTailHotwords(
            from: "Dalvo demo recognition test. One two three.",
            vocabulary: vocab,
            alreadySentHotwords: pass1Top80,
            limit: 12
        )
        XCTAssertTrue(recalledEnglish.contains("Douvo"), "Near-spelling English cold-tail word ('Dalvo' -> 'Douvo') must be recalled")
    }

    func testLargeVocabularyInjectsColdTailRecallIntoUserPromptWithoutBreakingStaticReferenceRule() {
        var lines = (1...85).map { "词条\($0)" }
        lines.append("Qwen3-ASR")
        let vocab = lines.joined(separator: "\n")

        let config = LocalLLMPromptConfiguration(
            systemPromptTemplate: LocalLLMSettingsStore.defaultSystemPrompt,
            userPromptTemplate: LocalLLMSettingsStore.defaultUserPromptTemplate,
            vocabulary: vocab,
            punctuationStyle: .complete,
            removeFillerWords: false,
            softenEmotionalLanguage: false,
            outputStyle: .original,
            outputStyleStrength: .medium,
            customOutputStyleInstruction: "",
            environmentContext: "",
            activeAppBundleID: "",
            userIdentity: "",
            selectedText: "",
            translationLanguage: ""
        )

        let bundle = LocalLLMPostProcessor.buildCorrectionPrompts(
            for: "今天测试一下 Qwen 三 ASR 的效果",
            configuration: config
        )
        XCTAssertFalse(bundle.instructions.contains("用户词库完整列表"))
        XCTAssertTrue(bundle.userPrompt.contains("Qwen3-ASR"))
    }

    func testCompiledVocabularyIndexCachesFeaturesAcrossLookupsAndInvalidatesOnChange() {
        VocabularyLexicon.resetCompiledIndexCacheForTesting()
        defer { VocabularyLexicon.resetCompiledIndexCacheForTesting() }

        var lines = (1...2000).map { "term\($0)" }
        lines.append(contentsOf: ["繁齐", "Qwen3-ASR", "Douvo", "pray => pre"])
        let vocabV1 = lines.joined(separator: "\n")

        _ = VocabularyLexicon.rankedASRHotwords(from: vocabV1, limit: 80)
        XCTAssertEqual(VocabularyLexicon.compiledIndexBuildCountForTesting, 1)

        let recalled = VocabularyLexicon.retrieveColdTailHotwords(
            from: "凡奇，我们用Dalvo测试Qwen三ASR，一起pray。",
            vocabulary: vocabV1,
            alreadySentHotwords: [],
            limit: 12
        )
        XCTAssertTrue(recalled.contains("繁齐"))
        XCTAssertTrue(recalled.contains("Qwen3-ASR"))
        XCTAssertTrue(recalled.contains("Douvo"))
        XCTAssertTrue(recalled.contains("pre"))

        let aliasApplied = VocabularyLexicon.applyExplicitAliases(to: "一起 pray", vocabulary: vocabV1)
        XCTAssertEqual(aliasApplied.text, "一起 pre")

        let matched = VocabularyLexicon.matchedTargetWords(in: "欢迎使用 Douvo 和 繁齐", vocabulary: vocabV1)
        XCTAssertTrue(matched.contains("Douvo"))
        XCTAssertTrue(matched.contains("繁齐"))

        // All four operations against the same vocabulary must reuse the single compiled index.
        XCTAssertEqual(VocabularyLexicon.compiledIndexBuildCountForTesting, 1)

        // Updating the vocabulary string must build a fresh index.
        let vocabV2 = vocabV1 + "\n新术语"
        let recalledV2 = VocabularyLexicon.retrieveColdTailHotwords(
            from: "心树语测试",
            vocabulary: vocabV2,
            alreadySentHotwords: [],
            limit: 12
        )
        XCTAssertEqual(VocabularyLexicon.compiledIndexBuildCountForTesting, 2)
        XCTAssertTrue(recalledV2.contains("新术语"))
    }
}
