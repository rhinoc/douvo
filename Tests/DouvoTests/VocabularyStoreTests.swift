import Foundation
import XCTest
@testable import Douvo

final class VocabularyStoreTests: XCTestCase {
    private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suiteName = "VocabularyStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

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

    // MARK: - Parsing & Serialization

    func testParseLineHandlesPlainLeftArrowRightArrowAndLeadingDash() {
        let plain = VocabularyEntry.parseLine("  - Claude Code  ")
        XCTAssertEqual(plain?.term, "Claude Code")
        XCTAssertEqual(plain?.aliases, [])
        XCTAssertEqual(plain?.serializedLine, "Claude Code")

        let leftArrow = VocabularyEntry.parseLine("Claude Code <= cloud code, clod code；CLOUD CODE，claude code")
        XCTAssertEqual(leftArrow?.term, "Claude Code")
        XCTAssertEqual(leftArrow?.aliases, ["cloud code", "clod code"])
        XCTAssertEqual(leftArrow?.serializedLine, "Claude Code <= cloud code, clod code")

        let rightArrow = VocabularyEntry.parseLine("- 豆抱、豆宝 => 豆包")
        XCTAssertEqual(rightArrow?.term, "豆包")
        XCTAssertEqual(rightArrow?.aliases, ["豆抱", "豆宝"])
        XCTAssertEqual(rightArrow?.serializedLine, "豆包 <= 豆抱, 豆宝")

        XCTAssertNil(VocabularyEntry.parseLine("   "))
        XCTAssertNil(VocabularyEntry.parseLine("-   "))
        XCTAssertNil(VocabularyEntry.parseLine(" <= cloud code"))
        XCTAssertNil(VocabularyEntry.parseLine("cloud code => "))
    }

    func testParseEntriesSupportsLegacySeparatorsAndMergesDuplicates() {
        let raw = """
        textarea, README，claude Code、TEXTAREA; Codex；
        Claude Code <= cloud code, clod code
        cloud code 2 => claude code
        豆抱 => 豆包
        """

        let entries = VocabularyStore.parseEntries(from: raw)
        XCTAssertEqual(entries.map(\.term), ["textarea", "README", "claude Code", "Codex", "豆包"])
        XCTAssertEqual(entries[2].aliases, ["cloud code", "clod code", "cloud code 2"])
        XCTAssertEqual(entries[4].aliases, ["豆抱"])

        let serialized = VocabularyStore.serializedVocabulary(from: entries)
        XCTAssertEqual(
            serialized,
            """
            textarea
            README
            claude Code <= cloud code, clod code, cloud code 2
            Codex
            豆包 <= 豆抱
            """
        )

        let roundTripped = VocabularyStore.parseEntries(from: serialized)
        XCTAssertEqual(roundTripped.map(\.term), entries.map(\.term))
        XCTAssertEqual(roundTripped.map(\.aliases), entries.map(\.aliases))
    }

    // MARK: - VocabularyStore CRUD & Migration

    func testLegacyMigrationAndReconciliationWithIsolatedDefaults() throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(VocabularyStore.entries(defaults: defaults).isEmpty)

        defaults.set("Claude Code <= cloud code\nSwiftUI, MLX", forKey: "localLLM.vocabulary")

        let migrated = VocabularyStore.entries(defaults: defaults)
        XCTAssertEqual(migrated.map(\.term), ["Claude Code", "SwiftUI", "MLX"])
        XCTAssertEqual(migrated[0].aliases, ["cloud code"])
        XCTAssertEqual(migrated[0].source, .manual)

        let createdAt = Date(timeIntervalSince1970: 1_700_000_000)
        let updatedAt = Date(timeIntervalSince1970: 1_700_000_500)
        VocabularyStore.saveEntries([
            VocabularyEntry(
                term: "Claude Code",
                aliases: ["cloud code"],
                source: .autoLearned,
                createdAt: createdAt,
                updatedAt: updatedAt
            )
        ], defaults: defaults)

        // Simulate direct edit to legacy vocabulary string adding a new term and alias
        defaults.set("Claude Code <= clod code\nDouvo", forKey: "localLLM.vocabulary")
        let reconciled = VocabularyStore.entries(defaults: defaults)
        XCTAssertEqual(reconciled.map(\.term), ["Claude Code", "Douvo"])
        XCTAssertEqual(reconciled[0].source, .autoLearned)
        XCTAssertEqual(reconciled[0].createdAt, createdAt)
        XCTAssertEqual(reconciled[0].updatedAt, updatedAt)
        XCTAssertEqual(reconciled[0].aliases, ["cloud code", "clod code"])
        XCTAssertEqual(reconciled[1].source, .manual)

        // Clearing legacy string clears resolved entries
        defaults.set("", forKey: "localLLM.vocabulary")
        XCTAssertTrue(VocabularyStore.entries(defaults: defaults).isEmpty)
    }

    func testEntriesReturnsStoredJSONWhenLegacyKeyIsUnset() throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let entry = VocabularyEntry(term: "Douvo", aliases: ["都沃"], source: .autoLearned)
        let data = try JSONEncoder().encode([entry])
        defaults.set(data, forKey: "vocabulary.structuredEntries.v1")

        let loaded = VocabularyStore.entries(defaults: defaults)
        XCTAssertEqual(loaded.count, 1)
        XCTAssertEqual(loaded[0].term, "Douvo")
        XCTAssertEqual(loaded[0].aliases, ["都沃"])
        XCTAssertEqual(loaded[0].source, .autoLearned)
    }

    func testVocabularyStoreUpsertUpdateRemoveAndContains() throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        VocabularyStore.upsert(
            term: "Claude Code",
            aliases: ["cloud code"],
            source: .manual,
            defaults: defaults
        )
        XCTAssertTrue(VocabularyStore.contains(term: "claude code", defaults: defaults))
        XCTAssertFalse(VocabularyStore.contains(term: "Codex", defaults: defaults))

        // Auto-learned upsert merges alias while keeping existing term casing
        let afterAutoUpsert = VocabularyStore.upsert(
            term: "claude code",
            aliases: ["clod code", "CLOUD CODE"],
            source: .autoLearned,
            defaults: defaults
        )
        XCTAssertEqual(afterAutoUpsert.count, 1)
        XCTAssertEqual(afterAutoUpsert[0].term, "Claude Code")
        XCTAssertEqual(afterAutoUpsert[0].aliases, ["cloud code", "clod code"])
        XCTAssertEqual(afterAutoUpsert[0].source, .manual)

        // Manual upsert updates term casing
        let afterManualUpsert = VocabularyStore.upsert(
            term: "CLAUDE CODE",
            aliases: [],
            source: .manual,
            defaults: defaults
        )
        XCTAssertEqual(afterManualUpsert[0].term, "CLAUDE CODE")
        XCTAssertEqual(afterManualUpsert[0].aliases, ["cloud code", "clod code"])

        // Add second entry and test update + collision merge
        VocabularyStore.upsert(
            term: "Codex",
            aliases: ["code x"],
            source: .manual,
            defaults: defaults
        )
        let afterRename = VocabularyStore.update(
            originalTerm: "CLAUDE CODE",
            term: "Claude Code",
            aliases: ["cloud code"],
            defaults: defaults
        )
        XCTAssertEqual(afterRename.map(\.term), ["Claude Code", "Codex"])
        XCTAssertEqual(afterRename[0].aliases, ["cloud code"])

        let afterCollisionMerge = VocabularyStore.update(
            originalTerm: "Codex",
            term: "Claude Code",
            aliases: ["code x"],
            defaults: defaults
        )
        XCTAssertEqual(afterCollisionMerge.count, 1)
        XCTAssertEqual(afterCollisionMerge[0].term, "Claude Code")
        XCTAssertEqual(afterCollisionMerge[0].aliases, ["cloud code", "code x"])

        // Updating term to empty removes the entry
        let afterEmptyUpdate = VocabularyStore.update(
            originalTerm: "Claude Code",
            term: "   ",
            aliases: [],
            defaults: defaults
        )
        XCTAssertTrue(afterEmptyUpdate.isEmpty)

        // Remove entry by case-insensitive term
        VocabularyStore.upsert(term: "Douvo", aliases: ["都沃"], source: .manual, defaults: defaults)
        XCTAssertTrue(VocabularyStore.contains(term: "DOUVO", defaults: defaults))
        let afterRemove = VocabularyStore.remove(term: "douvo", defaults: defaults)
        XCTAssertTrue(afterRemove.isEmpty)
        XCTAssertFalse(VocabularyStore.contains(term: "Douvo", defaults: defaults))
    }

    // MARK: - ASR Hotword Propagation

    func testDoubaoAndroidPersonalLexiconStripsAliasesAndReturnsCanonicalTermsOnly() {
        let raw = """
        Claude Code <= cloud code, clod code
        豆抱、豆宝 => 豆包
        SwiftUI, swiftui
        """

        let words = DoubaoAndroidPersonalLexicon.words(from: raw)
        XCTAssertEqual(words, ["Claude Code", "豆包", "SwiftUI"])
    }

    func testBageshuoMergedVocabularyPreservesAliasesOnManualEntries() {
        let merged = BageshuoVocabularyStore.mergedVocabulary(
            manualVocabulary: """
            Claude Code <= cloud code, clod code
            豆包 <= 豆抱
            """,
            importedWords: ["claude code", "端侧模型", "豆包", "MLX"]
        )

        XCTAssertEqual(
            merged,
            """
            Claude Code <= cloud code, clod code
            豆包 <= 豆抱
            端侧模型
            MLX
            """
        )
    }

    // MARK: - LLM Post-Processing & Deterministic Alias Replacement

    func testExplicitLatinAliasMatchesCaseInsensitivelyWithWordBoundaries() {
        let vocabulary = "Claude Code <= cloud code"

        let matchedText = "今天用 Cloud Code 和 cloud code 写代码"
        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: matchedText,
            vocabulary: vocabulary
        )
        XCTAssertTrue(candidates.contains { $0.source == "Cloud Code" && $0.target == "Claude Code" })
        XCTAssertTrue(candidates.contains { $0.source == "cloud code" && $0.target == "Claude Code" })

        let fallback = LocalLLMPostProcessor.fallbackCorrectionText(
            for: matchedText,
            vocabulary: vocabulary,
            punctuationStyle: .complete
        )
        XCTAssertEqual(fallback, "今天用 Claude Code 和 Claude Code 写代码")

        let boundaryText = "subcloud coder and mycloud code should stay untouched"
        let boundaryCandidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: boundaryText,
            vocabulary: vocabulary
        )
        XCTAssertFalse(boundaryCandidates.contains { $0.target == "Claude Code" })
        XCTAssertEqual(
            LocalLLMPostProcessor.fallbackCorrectionText(
                for: boundaryText,
                vocabulary: vocabulary,
                punctuationStyle: .complete
            ),
            boundaryText
        )
    }

    func testShortASCIIAliasDoesNotCorruptLongerWord() {
        let vocabulary = "CatTool <= cat"
        let text = "use cat in this category"
        let fallback = LocalLLMPostProcessor.fallbackCorrectionText(
            for: text,
            vocabulary: vocabulary,
            punctuationStyle: .complete
        )
        XCTAssertEqual(fallback, "use CatTool in this category")
    }

    func testExplicitCJKAliasMatchesDeterministicallyAndSkipsInsideExactTerm() {
        let vocabulary = "豆包 <= 豆抱"
        let input = "我用豆抱来语音输入"

        let candidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: input,
            vocabulary: vocabulary
        )
        XCTAssertTrue(candidates.contains { $0.source == "豆抱" && $0.target == "豆包" })

        let fallback = LocalLLMPostProcessor.fallbackCorrectionText(
            for: input,
            vocabulary: vocabulary,
            punctuationStyle: .complete
        )
        XCTAssertEqual(fallback, "我用豆包来语音输入")

        let substringAliasVocabulary = "豆包 <= 豆"
        let exactText = "我用豆包来语音输入"
        let nestedCandidates = LocalLLMPostProcessor.correctionVocabularyCandidates(
            for: exactText,
            vocabulary: substringAliasVocabulary
        )
        XCTAssertFalse(nestedCandidates.contains { $0.source == "豆" && $0.target == "豆包" })
        XCTAssertEqual(
            LocalLLMPostProcessor.fallbackCorrectionText(
                for: exactText,
                vocabulary: substringAliasVocabulary,
                punctuationStyle: .complete
            ),
            exactText
        )
    }

    func testFullVocabularyPromptReferenceIncludesAliasHints() {
        let vocabulary = """
        Claude Code <= cloud code, clod code
        SwiftUI
        豆包 <= 豆抱
        """

        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: "随便测试一句",
            configuration: makeConfiguration(vocabulary: vocabulary)
        )

        XCTAssertTrue(instructions.contains("- Claude Code（常见误识别：cloud code、clod code）"))
        XCTAssertTrue(instructions.contains("- SwiftUI"))
        XCTAssertFalse(instructions.contains("- SwiftUI（"))
        XCTAssertTrue(instructions.contains("- 豆包（常见误识别：豆抱）"))
    }

    func testExplicitAliasNormalizationAppliesAliasesOnlyWithoutFuzzyGuesses() {
        let vocabulary = """
        Claude Code <= cloud code
        豆包 <= 豆抱
        设置页
        textarea
        """
        let input = "用 cloud code 和豆抱打开树枝叶的 text area"

        let result = LocalLLMPostProcessor.applyExplicitAliasNormalizations(
            to: input,
            vocabulary: vocabulary
        )

        // Confirmed explicit aliases apply deterministically even when AI post-processing is disabled.
        // Fuzzy pinyin ("树枝叶" -> "设置页") and split-Latin ("text area" -> "textarea") remain untouched.
        XCTAssertEqual(result, "用 Claude Code 和豆包打开树枝叶的 text area")
    }
}
