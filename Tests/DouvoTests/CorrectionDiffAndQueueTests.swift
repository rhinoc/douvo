import Foundation
import XCTest
@testable import Douvo

final class CorrectionDiffAndQueueTests: XCTestCase {
    // MARK: - CorrectionDiffFilter Tests

    func testChineseSingleCharacterTypoInContextIsCaptured() {
        let evaluation = CorrectionDiffFilter.evaluate(
            insertedText: "我今天用豆抱写代码",
            baselineText: "我今天用豆抱写代码",
            latestText: "我今天用豆包写代码",
            appName: "Notes",
            appBundleID: "com.apple.Notes"
        )

        guard case .captured(let edit) = evaluation else {
            return XCTFail("Expected .captured, got \(evaluation)")
        }

        XCTAssertEqual(edit.changedBefore, "抱")
        XCTAssertEqual(edit.changedAfter, "包")
        XCTAssertEqual(edit.insertedFragment, "我今天用豆抱写代码")
        XCTAssertEqual(edit.finalFragment, "我今天用豆包写代码")
        XCTAssertEqual(edit.appName, "Notes")
        XCTAssertEqual(edit.appBundleID, "com.apple.Notes")
        XCTAssertEqual(edit.source, .autoObserved)
        XCTAssertEqual(edit.status, .pending)
    }

    func testEnglishMixedEditExpandsToWordBoundaries() {
        let evaluation = CorrectionDiffFilter.evaluate(
            insertedText: "帮我打开 cloud code 检查一下",
            baselineText: "帮我打开 cloud code 检查一下",
            latestText: "帮我打开 Claude Code 检查一下",
            appName: "Slack",
            appBundleID: "com.tinyspeck.slackmacgap"
        )

        guard case .captured(let edit) = evaluation else {
            return XCTFail("Expected .captured, got \(evaluation)")
        }

        XCTAssertEqual(edit.changedBefore, "cloud code")
        XCTAssertEqual(edit.changedAfter, "Claude Code")
        XCTAssertEqual(edit.insertedFragment, "帮我打开 cloud code 检查一下")
        XCTAssertEqual(edit.finalFragment, "帮我打开 Claude Code 检查一下")
    }

    func testASCIIWordBoundaryExpansionForSingleMissingLetter() {
        let evaluation = CorrectionDiffFilter.evaluate(
            insertedText: "打开 Claud 写代码",
            baselineText: "打开 Claud 写代码",
            latestText: "打开 Claude 写代码"
        )

        guard case .captured(let edit) = evaluation else {
            return XCTFail("Expected .captured, got \(evaluation)")
        }

        XCTAssertEqual(edit.changedBefore, "Claud")
        XCTAssertEqual(edit.changedAfter, "Claude")
    }

    func testPureTailAppendIsIgnored() {
        let evaluation = CorrectionDiffFilter.evaluate(
            insertedText: "打开 Claude",
            baselineText: "打开 Claude",
            latestText: "打开 Claude 然后看看日志"
        )

        XCTAssertEqual(evaluation, .ignored(reason: "pure_tail_append"))
    }

    func testEditOutsideInsertedSpanIsIgnored() {
        let beforeEditEvaluation = CorrectionDiffFilter.evaluate(
            insertedText: "打开 Claude",
            baselineText: "前面内容。打开 Claude。后面内容",
            latestText: "前面修改。打开 Claude。后面内容"
        )
        XCTAssertEqual(beforeEditEvaluation, .ignored(reason: "outside_inserted_range"))

        let afterEditEvaluation = CorrectionDiffFilter.evaluate(
            insertedText: "打开 Claude",
            baselineText: "前面内容。打开 Claude。后面内容",
            latestText: "前面内容。打开 Claude。后面修改"
        )
        XCTAssertEqual(afterEditEvaluation, .ignored(reason: "outside_inserted_range"))
    }

    func testPureDeletionMidEditReturnsPendingDeletion() {
        let evaluation = CorrectionDiffFilter.evaluate(
            insertedText: "用豆抱写代码",
            baselineText: "用豆抱写代码",
            latestText: "用豆写代码"
        )

        XCTAssertEqual(evaluation, .pendingDeletion)
    }

    func testPunctuationOnlyEditIsIgnored() {
        let replacedPunctuation = CorrectionDiffFilter.evaluate(
            insertedText: "你好，世界",
            baselineText: "你好，世界",
            latestText: "你好！世界"
        )
        XCTAssertEqual(replacedPunctuation, .ignored(reason: "punctuation_or_whitespace_only"))

        let deletedPunctuation = CorrectionDiffFilter.evaluate(
            insertedText: "你好，世界",
            baselineText: "你好，世界",
            latestText: "你好世界"
        )
        XCTAssertEqual(deletedPunctuation, .ignored(reason: "punctuation_or_whitespace_only"))
    }

    func testHugeRewriteOfLongSentenceIsIgnored() {
        let original = "今天下午我们计划去公园散步然后一起吃顿晚饭再看电影"
        let rewritten = "明天早上的技术架构评审会议改到三楼大会议室准时开始"

        let evaluation = CorrectionDiffFilter.evaluate(
            insertedText: original,
            baselineText: original,
            latestText: rewritten
        )

        XCTAssertEqual(evaluation, .ignored(reason: "rewritten_too_much"))
    }

    func testShortCompleteReplacementIsCaptured() {
        let evaluation = CorrectionDiffFilter.evaluate(
            insertedText: "豆抱",
            baselineText: "豆抱",
            latestText: "豆包"
        )

        guard case .captured(let edit) = evaluation else {
            return XCTFail("Expected .captured, got \(evaluation)")
        }

        XCTAssertEqual(edit.changedBefore, "抱")
        XCTAssertEqual(edit.changedAfter, "包")
        XCTAssertEqual(edit.insertedFragment, "豆抱")
        XCTAssertEqual(edit.finalFragment, "豆包")
    }

    func testCompactLocalContextTrimsLongDocument() {
        let prefix = String(repeating: "前面的测试上下文", count: 15)
        let suffix = String(repeating: "后面的测试上下文", count: 15)
        let baseline = "\(prefix)豆抱\(suffix)"
        let latest = "\(prefix)豆包\(suffix)"

        let evaluation = CorrectionDiffFilter.evaluate(
            insertedText: baseline,
            baselineText: baseline,
            latestText: latest
        )

        guard case .captured(let edit) = evaluation else {
            return XCTFail("Expected .captured, got \(evaluation)")
        }

        XCTAssertEqual(edit.changedBefore, "抱")
        XCTAssertEqual(edit.changedAfter, "包")
        XCTAssertLessThanOrEqual(edit.insertedFragment.count, 140)
        XCTAssertLessThanOrEqual(edit.finalFragment.count, 140)
        XCTAssertTrue(edit.insertedFragment.contains("豆抱"))
        XCTAssertTrue(edit.finalFragment.contains("豆包"))
    }

    func testManualEditEvaluationCapturesAndRejectsNoise() {
        let captured = CorrectionDiffFilter.evaluateManualEdit(
            originalText: "帮我配置一下 cloud code",
            correctedText: "帮我配置一下 Claude Code"
        )

        guard case .captured(let edit) = captured else {
            return XCTFail("Expected .captured, got \(captured)")
        }
        XCTAssertEqual(edit.source, .manualHistory)
        XCTAssertEqual(edit.appName, "Manual")
        XCTAssertEqual(edit.changedBefore, "cloud code")
        XCTAssertEqual(edit.changedAfter, "Claude Code")

        let unchanged = CorrectionDiffFilter.evaluateManualEdit(
            originalText: "Claude Code",
            correctedText: "Claude Code"
        )
        XCTAssertEqual(unchanged, .unchanged)

        let punctuationOnly = CorrectionDiffFilter.evaluateManualEdit(
            originalText: "Claude Code",
            correctedText: "Claude Code。"
        )
        XCTAssertEqual(punctuationOnly, .ignored(reason: "punctuation_or_whitespace_only"))
    }

    func testIsFieldIntactReturnsFalseWhenCleared() {
        XCTAssertFalse(
            CorrectionDiffFilter.isFieldIntact(
                baselineText: "帮我打开 Claude Code",
                latestText: "",
                insertedText: "帮我打开 Claude Code"
            )
        )
        XCTAssertFalse(
            CorrectionDiffFilter.isFieldIntact(
                baselineText: "帮我打开 Claude Code",
                latestText: "   \n ",
                insertedText: "帮我打开 Claude Code"
            )
        )
        XCTAssertTrue(
            CorrectionDiffFilter.isFieldIntact(
                baselineText: "帮我打开 cloud code",
                latestText: "帮我打开 Claude Code",
                insertedText: "帮我打开 cloud code"
            )
        )
    }

    // MARK: - CorrectionPendingQueue Tests

    func testQueueEnqueueDeduplicatesAndPersists() throws {
        let url = makeTempQueueURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let queue = CorrectionPendingQueue(fileURL: url, postsNotifications: false)
        let firstTime = Date(timeIntervalSince1970: 1_000)
        let secondTime = Date(timeIntervalSince1970: 2_000)

        let edit1 = CapturedCorrectionEdit(
            insertedFragment: "打开 cloud code",
            finalFragment: "打开 Claude Code",
            changedBefore: "cloud code",
            changedAfter: "Claude Code",
            createdAt: firstTime
        )
        let duplicateEdit = CapturedCorrectionEdit(
            insertedFragment: "打开 cloud code",
            finalFragment: "打开 Claude Code",
            changedBefore: "Cloud Code",
            changedAfter: "claude code",
            createdAt: secondTime
        )

        XCTAssertTrue(queue.enqueue(edit1))
        XCTAssertFalse(queue.enqueue(duplicateEdit))

        let snapshot = queue.snapshot()
        XCTAssertEqual(snapshot.pendingCount, 1)
        XCTAssertEqual(snapshot.pendingEdits.first?.id, edit1.id)
        XCTAssertEqual(snapshot.pendingEdits.first?.createdAt, secondTime)

        let reloaded = CorrectionPendingQueue(fileURL: url, postsNotifications: false)
        XCTAssertEqual(reloaded.snapshot().pendingCount, 1)
        XCTAssertEqual(reloaded.snapshot().pendingEdits.first?.id, edit1.id)
    }

    func testQueueClaimCrashRecoveryAndFailRollback() throws {
        let url = makeTempQueueURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let queue = CorrectionPendingQueue(fileURL: url, postsNotifications: false)
        let edit = CapturedCorrectionEdit(
            insertedFragment: "我用豆抱写代码",
            finalFragment: "我用豆包写代码",
            changedBefore: "抱",
            changedAfter: "包"
        )
        queue.enqueue(edit)

        let claimed = queue.claimPendingEdits()
        XCTAssertEqual(claimed.count, 1)
        XCTAssertEqual(claimed[0].status, .extracting)
        XCTAssertEqual(queue.snapshot().pendingCount, 0)
        XCTAssertEqual(queue.snapshot().extractingEdits.count, 1)

        // Simulate crash/relaunch: reloading from disk recovers .extracting -> .pending.
        let recoveredQueue = CorrectionPendingQueue(fileURL: url, postsNotifications: false)
        XCTAssertEqual(recoveredQueue.snapshot().pendingCount, 1)
        XCTAssertEqual(recoveredQueue.snapshot().extractingEdits.count, 0)

        // Claim again, then fail extraction -> rolls back to .pending with error recorded.
        let claimedAgain = recoveredQueue.claimPendingEdits()
        XCTAssertEqual(claimedAgain.count, 1)
        recoveredQueue.failExtraction(editIDs: [edit.id], error: "network_timeout")

        let afterFail = recoveredQueue.snapshot()
        XCTAssertEqual(afterFail.pendingCount, 1)
        XCTAssertEqual(afterFail.extractingEdits.count, 0)
        XCTAssertEqual(afterFail.lastExtractionError, "network_timeout")
    }

    func testQueueCompleteExtractionMergesFiltersAcceptsAndIgnores() throws {
        let url = makeTempQueueURL()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        let queue = CorrectionPendingQueue(fileURL: url, postsNotifications: false)
        let edit = CapturedCorrectionEdit(
            insertedFragment: "打开 cloud code",
            finalFragment: "打开 Claude Code",
            changedBefore: "cloud code",
            changedAfter: "Claude Code"
        )
        queue.enqueue(edit)
        _ = queue.claimPendingEdits()

        let existingEntries = [
            VocabularyEntry(term: "Douvo", aliases: ["多沃"]),
            VocabularyEntry(term: "Claude Code", aliases: ["cloud code"])
        ]

        // 1. "Douvo" with already-known alias "多沃" -> should be skipped.
        // 2. "Claude Code" with one existing alias + one genuinely NEW alias "克劳德代码" -> should be KEPT with new alias!
        // 3. "Cursor" appears twice (different casing) -> should be merged (aliases unioned, count summed, max confidence).
        // 4. "TempTerm" -> will be ignored later.
        let suggestions = [
            VocabularySuggestion(
                term: "Douvo",
                aliases: ["多沃"],
                reason: "already exists",
                confidence: 0.9
            ),
            VocabularySuggestion(
                term: "Claude Code",
                aliases: ["cloud code", "克劳德代码"],
                reason: "new alias for existing term",
                confidence: 0.85
            ),
            VocabularySuggestion(
                term: "Cursor",
                aliases: ["克瑟"],
                reason: "editor name",
                confidence: 0.7,
                occurrenceCount: 1
            ),
            VocabularySuggestion(
                term: "cursor",
                aliases: ["卡瑟", "克瑟"],
                reason: "duplicate casing",
                confidence: 0.92,
                occurrenceCount: 2
            ),
            VocabularySuggestion(
                term: "TempTerm",
                aliases: ["临时词"],
                reason: "will ignore",
                confidence: 0.6
            )
        ]

        queue.completeExtraction(
            editIDs: [edit.id],
            newSuggestions: suggestions,
            existingEntries: existingEntries,
            summary: "extracted 3 suggestions"
        )

        let snap = queue.snapshot()
        XCTAssertEqual(snap.pendingCount, 0)
        XCTAssertEqual(snap.edits.first?.status, .extracted)
        XCTAssertNil(snap.lastExtractionError)
        XCTAssertEqual(snap.lastExtractionSummary, "extracted 3 suggestions")
        XCTAssertNotNil(snap.lastExtractionAt)

        XCTAssertEqual(snap.suggestions.count, 3)
        XCTAssertNil(snap.suggestions.first(where: { $0.term == "Douvo" }))

        let claudeSuggestion = try XCTUnwrap(snap.suggestions.first(where: { $0.term == "Claude Code" }))
        XCTAssertEqual(claudeSuggestion.aliases, ["克劳德代码"])

        let cursorSuggestion = try XCTUnwrap(snap.suggestions.first(where: { $0.term == "Cursor" }))
        XCTAssertEqual(cursorSuggestion.aliases, ["克瑟", "卡瑟"])
        XCTAssertEqual(cursorSuggestion.occurrenceCount, 3)
        XCTAssertEqual(cursorSuggestion.confidence, 0.92, accuracy: 0.0001)

        // Accept Cursor suggestion with edited aliases.
        let accepted = queue.acceptSuggestion(
            id: cursorSuggestion.id,
            editedTerm: "Cursor IDE",
            editedAliases: ["克瑟", "Cursor IDE", "卡瑟"]
        )
        XCTAssertEqual(accepted?.term, "Cursor IDE")
        XCTAssertEqual(accepted?.aliases, ["克瑟", "卡瑟"])
        XCTAssertNil(queue.snapshot().suggestions.first(where: { $0.id == cursorSuggestion.id }))

        // Ignore TempTerm and verify future extraction skips it.
        let tempSuggestion = try XCTUnwrap(snap.suggestions.first(where: { $0.term == "TempTerm" }))
        queue.ignoreSuggestion(id: tempSuggestion.id)
        XCTAssertTrue(queue.snapshot().ignoredTerms.contains("tempterm"))

        queue.completeExtraction(
            editIDs: [],
            newSuggestions: [
                VocabularySuggestion(term: "TempTerm", aliases: ["新别名"], confidence: 0.99)
            ],
            existingEntries: [],
            summary: "re-extract ignored"
        )
        XCTAssertNil(queue.snapshot().suggestions.first(where: { $0.term.lowercased() == "tempterm" }))
    }

    // MARK: - AutoVocabularySettingsStore Tests

    func testSettingsStoreDefaultsAndThresholdClamping() throws {
        let suiteName = "AutoVocabularySettingsStoreTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        XCTAssertTrue(AutoVocabularySettingsStore.isEnabled(defaults: defaults))
        XCTAssertTrue(AutoVocabularySettingsStore.isAutoExtractEnabled(defaults: defaults))
        XCTAssertEqual(
            AutoVocabularySettingsStore.batchThreshold(defaults: defaults),
            AutoVocabularySettingsStore.defaultBatchThreshold
        )

        AutoVocabularySettingsStore.setEnabled(false, defaults: defaults)
        AutoVocabularySettingsStore.setAutoExtractEnabled(false, defaults: defaults)
        XCTAssertFalse(AutoVocabularySettingsStore.isEnabled(defaults: defaults))
        XCTAssertFalse(AutoVocabularySettingsStore.isAutoExtractEnabled(defaults: defaults))

        AutoVocabularySettingsStore.setBatchThreshold(0, defaults: defaults)
        XCTAssertEqual(
            AutoVocabularySettingsStore.batchThreshold(defaults: defaults),
            AutoVocabularySettingsStore.minBatchThreshold
        )

        AutoVocabularySettingsStore.setBatchThreshold(100, defaults: defaults)
        XCTAssertEqual(
            AutoVocabularySettingsStore.batchThreshold(defaults: defaults),
            AutoVocabularySettingsStore.maxBatchThreshold
        )

        AutoVocabularySettingsStore.setBatchThreshold(9, defaults: defaults)
        XCTAssertEqual(AutoVocabularySettingsStore.batchThreshold(defaults: defaults), 9)
    }

    private func makeTempQueueURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("CorrectionPendingQueueTests-\(UUID().uuidString)", isDirectory: true)
            .appendingPathComponent("auto-vocab-queue.json")
    }
}
