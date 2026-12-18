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
}
