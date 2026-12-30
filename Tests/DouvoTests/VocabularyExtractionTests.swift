import Foundation
import XCTest
@testable import Douvo

final class VocabularyExtractionTests: XCTestCase {
    private enum MockLLMError: LocalizedError {
        case networkFailure

        var errorDescription: String? {
            "Mock LLM network failure"
        }
    }

    private actor MockVocabularyExtractionLLMClient: VocabularyExtractionLLMClient {
        struct RecordedCall: Sendable {
            let systemPrompt: String
            let userPrompt: String
        }

        private var responses: [Result<String, Error>]
        private var delayNanoseconds: UInt64
        private(set) var calls: [RecordedCall] = []

        init(
            response: Result<String, Error> = .success("{\"items\":[]}"),
            delayNanoseconds: UInt64 = 0
        ) {
            self.responses = [response]
            self.delayNanoseconds = delayNanoseconds
        }

        init(
            responses: [Result<String, Error>],
            delayNanoseconds: UInt64 = 0
        ) {
            self.responses = responses
            self.delayNanoseconds = delayNanoseconds
        }

        func complete(systemPrompt: String, userPrompt: String) async throws -> String {
            calls.append(RecordedCall(systemPrompt: systemPrompt, userPrompt: userPrompt))
            if delayNanoseconds > 0 {
                try await Task.sleep(nanoseconds: delayNanoseconds)
            }
            let next: Result<String, Error>
            if responses.count > 1 {
                next = responses.removeFirst()
            } else {
                next = responses.first ?? .success("{\"items\":[]}")
            }
            return try next.get()
        }

        func callCount() -> Int {
            calls.count
        }

        func lastCall() -> RecordedCall? {
            calls.last
        }
    }

    private func makeIsolatedDefaults() throws -> (UserDefaults, String) {
        let suiteName = "VocabularyExtractionTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        return (defaults, suiteName)
    }

    private func makeTempQueue() -> (CorrectionPendingQueue, URL) {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DouvoVocabExtractionTests-\(UUID().uuidString)", isDirectory: true)
        let fileURL = directory.appendingPathComponent("queue.json")
        let queue = CorrectionPendingQueue(fileURL: fileURL, postsNotifications: false)
        return (queue, directory)
    }

    private func makeEdit(
        id: UUID = UUID(),
        insertedFragment: String,
        finalFragment: String,
        changedBefore: String,
        changedAfter: String,
        appName: String = "Cursor",
        appBundleID: String = "com.todesktop.230313mzl4w4u92",
        source: CorrectionEditSource = .autoObserved,
        createdAt: Date = Date(),
        status: CorrectionEditStatus = .pending
    ) -> CapturedCorrectionEdit {
        CapturedCorrectionEdit(
            id: id,
            insertedFragment: insertedFragment,
            finalFragment: finalFragment,
            changedBefore: changedBefore,
            changedAfter: changedAfter,
            appName: appName,
            appBundleID: appBundleID,
            source: source,
            createdAt: createdAt,
            status: status
        )
    }

    // MARK: - Prompt Generation

    func testUserPromptGroupsDuplicateDiffsAndIncludesCompactExistingVocabulary() {
        let id1 = UUID()
        let id2 = UUID()
        let id3 = UUID()

        let edits = [
            makeEdit(
                id: id1,
                insertedFragment: "打开豆沃",
                finalFragment: "打开Douvo",
                changedBefore: "豆沃",
                changedAfter: "Douvo",
                appName: "Notes"
            ),
            makeEdit(
                id: id2,
                insertedFragment: "我在设置里重新配置了豆沃的快捷键",
                finalFragment: "我在设置里重新配置了Douvo的快捷键",
                changedBefore: "豆沃",
                changedAfter: "douvo",
                appName: "Cursor"
            ),
            makeEdit(
                id: id3,
                insertedFragment: "用 cloud code 写测试",
                finalFragment: "用 Claude Code 写测试",
                changedBefore: "cloud code",
                changedAfter: "Claude Code",
                appName: "Cursor"
            )
        ]

        var existingEntries: [VocabularyEntry] = [
            VocabularyEntry(term: "SwiftUI", aliases: ["swift ui"]),
            VocabularyEntry(term: "MLX")
        ]
        for idx in 1...85 {
            existingEntries.append(VocabularyEntry(term: "ProjectTerm\(idx)"))
        }

        let prompt = VocabularyExtractionPrompt.userPrompt(
            edits: edits,
            existingEntries: existingEntries
        )

        // Duplicate ("豆沃" -> "Douvo") grouped together with count 2 and both source IDs.
        XCTAssertTrue(prompt.contains("3 total, 2 grouped"))
        XCTAssertTrue(prompt.contains(id1.uuidString))
        XCTAssertTrue(prompt.contains(id2.uuidString))
        XCTAssertTrue(prompt.contains(id3.uuidString))
        XCTAssertTrue(prompt.contains("count: 2"))
        XCTAssertTrue(prompt.contains("Notes, Cursor"))
        // Picks the richer context from edit 2 as the representative fragment.
        XCTAssertTrue(prompt.contains("我在设置里重新配置了Douvo的快捷键"))

        // Compact existing vocabulary capped at 80 entries.
        XCTAssertTrue(prompt.contains("SwiftUI (aliases: swift ui)"))
        XCTAssertTrue(prompt.contains("- MLX"))
        XCTAssertTrue(prompt.contains("more omitted"))
        XCTAssertFalse(prompt.contains("ProjectTerm85"))
    }

    func testUserPromptOmitsExistingSectionWhenVocabularyIsEmpty() {
        let edit = makeEdit(
            insertedFragment: "测试都沃",
            finalFragment: "测试Douvo",
            changedBefore: "都沃",
            changedAfter: "Douvo"
        )
        let prompt = VocabularyExtractionPrompt.userPrompt(edits: [edit], existingEntries: [])
        XCTAssertFalse(prompt.contains("Existing vocabulary"))
        XCTAssertTrue(prompt.contains("1 total, 1 grouped"))
    }

    // MARK: - Parser Format Handling

    func testParserHandlesPlainJSONMarkdownFencesThinkBlocksAndEmptyItems() throws {
        let editID = UUID()
        let edits = [
            makeEdit(
                id: editID,
                insertedFragment: "我在用 cloud code 调试",
                finalFragment: "我在用 Claude Code 调试",
                changedBefore: "cloud code",
                changedAfter: "Claude Code"
            )
        ]

        let plainJSON = """
        {"items":[{"term":"Claude Code","aliases":["cloud code"],"reason":"Product name","confidence":0.95,"source_ids":["\(editID.uuidString)"]}]}
        """
        let plainSuggestions = try VocabularyExtractionParser.parseAndValidate(
            response: plainJSON,
            edits: edits,
            existingEntries: [],
            ignoredTerms: []
        )
        XCTAssertEqual(plainSuggestions.count, 1)
        XCTAssertEqual(plainSuggestions[0].term, "Claude Code")
        XCTAssertEqual(plainSuggestions[0].aliases, ["cloud code"])
        XCTAssertEqual(plainSuggestions[0].confidence, 0.95, accuracy: 0.001)
        XCTAssertEqual(plainSuggestions[0].evidenceBefore, "我在用 cloud code 调试")
        XCTAssertEqual(plainSuggestions[0].evidenceAfter, "我在用 Claude Code 调试")

        let fencedJSON = """
        Here are the extracted terms:
        ```json
        {"items":[{"term":"Claude Code","aliases":["cloud code"],"reason":"Product name","confidence":0.9,"sourceIds":["\(editID.uuidString)"]}]}
        ```
        """
        let fencedSuggestions = try VocabularyExtractionParser.parseAndValidate(
            response: fencedJSON,
            edits: edits,
            existingEntries: [],
            ignoredTerms: []
        )
        XCTAssertEqual(fencedSuggestions.count, 1)
        XCTAssertEqual(fencedSuggestions[0].term, "Claude Code")

        let thinkWrappedJSON = """
        <think>
        The user corrected "cloud code" to "Claude Code".
        This is a reusable product name, so include it: {"ignored": true}.
        </think>
        {"items":[{"term":"Claude Code","aliases":["cloud code"],"confidence":0.88,"source_ids":["\(editID.uuidString)"]}]}
        """
        let thinkSuggestions = try VocabularyExtractionParser.parseAndValidate(
            response: thinkWrappedJSON,
            edits: edits,
            existingEntries: [],
            ignoredTerms: []
        )
        XCTAssertEqual(thinkSuggestions.count, 1)
        XCTAssertEqual(thinkSuggestions[0].term, "Claude Code")

        let arrayFallbackJSON = """
        [{"term":"Claude Code","aliases":["cloud code"],"confidence":0.85}]
        """
        let arraySuggestions = try VocabularyExtractionParser.parseAndValidate(
            response: arrayFallbackJSON,
            edits: edits,
            existingEntries: [],
            ignoredTerms: []
        )
        XCTAssertEqual(arraySuggestions.count, 1)
        XCTAssertEqual(arraySuggestions[0].term, "Claude Code")

        let emptySuggestions = try VocabularyExtractionParser.parseAndValidate(
            response: "{\"items\":[]}",
            edits: edits,
            existingEntries: [],
            ignoredTerms: []
        )
        XCTAssertTrue(emptySuggestions.isEmpty)

        XCTAssertThrowsError(
            try VocabularyExtractionParser.parseAndValidate(
                response: "Sorry, I cannot output JSON right now.",
                edits: edits,
                existingEntries: [],
                ignoredTerms: []
            )
        ) { error in
            XCTAssertEqual(error as? VocabularyExtractionError, .invalidJSON)
        }
    }

    // MARK: - Parser Anti-Hallucination & Validation Guards

    func testParserRejectsHallucinatedTermsAndDropsHallucinatedAliases() throws {
        let editID = UUID()
        let edits = [
            makeEdit(
                id: editID,
                insertedFragment: "打开豆沃的设置页",
                finalFragment: "打开Douvo的设置页",
                changedBefore: "豆沃",
                changedAfter: "Douvo"
            )
        ]

        let response = """
        {
          "items": [
            {
              "term": "HallucinatedApp",
              "aliases": ["豆沃"],
              "reason": "Invented term not in edits",
              "confidence": 0.99,
              "source_ids": ["\(editID.uuidString)"]
            },
            {
              "term": "Douvo",
              "aliases": ["豆沃", "totally_fake_alias", "豆", "Douvo"],
              "reason": "App name",
              "confidence": 0.92,
              "source_ids": ["\(editID.uuidString)"]
            }
          ]
        }
        """

        let suggestions = try VocabularyExtractionParser.parseAndValidate(
            response: response,
            edits: edits,
            existingEntries: [],
            ignoredTerms: []
        )

        XCTAssertEqual(suggestions.count, 1)
        XCTAssertEqual(suggestions[0].term, "Douvo")
        // Hallucinated alias, 1-char alias, and self-alias are all dropped; valid alias preserved.
        XCTAssertEqual(suggestions[0].aliases, ["豆沃"])
    }

    func testParserRejectsURLsNumbersSingleCharsLongSentencesPathsAndIgnoredTerms() throws {
        let edits = [
            makeEdit(
                insertedFragment: "访问 http://old.test 和 www.old.test 还有 12345 还有 ~/old/path 还有 Sources/Old/File.swift",
                finalFragment: "访问 https://example.com/docs 和 www.example.com 还有 2026-12-29 还有 ~/Library/Douvo 还有 Sources/Douvo/App.swift 还有 user@example.com",
                changedBefore: "old",
                changedAfter: "https://example.com/docs"
            ),
            makeEdit(
                insertedFragment: "单字 x 和 词 以及 this is way too many words in a single extracted sentence and CI CD and IgnoredTerm",
                finalFragment: "单字 A 和 词 以及 this is way too many words in a single extracted sentence and CI/CD and IgnoredTerm and ValidTerm",
                changedBefore: "old phrase",
                changedAfter: "ValidTerm"
            )
        ]

        let response = """
        {
          "items": [
            {"term": "https://example.com/docs", "confidence": 0.9},
            {"term": "www.example.com", "confidence": 0.9},
            {"term": "user@example.com", "confidence": 0.9},
            {"term": "2026-12-29", "confidence": 0.9},
            {"term": "~/Library/Douvo", "confidence": 0.9},
            {"term": "Sources/Douvo/App.swift", "confidence": 0.9},
            {"term": "A", "confidence": 0.9},
            {"term": "词", "confidence": 0.9},
            {"term": "this is way too many words in a single extracted sentence", "confidence": 0.9},
            {"term": "IgnoredTerm", "confidence": 0.9},
            {"term": "CI/CD", "aliases": ["CI CD"], "confidence": 0.85},
            {"term": "ValidTerm", "aliases": ["old phrase"], "confidence": 0.91}
          ]
        }
        """

        let suggestions = try VocabularyExtractionParser.parseAndValidate(
            response: response,
            edits: edits,
            existingEntries: [],
            ignoredTerms: ["ignoredterm"]
        )

        XCTAssertEqual(suggestions.map(\.term), ["ValidTerm", "CI/CD"])
        XCTAssertEqual(suggestions[0].aliases, ["old phrase"])
        XCTAssertEqual(suggestions[1].aliases, ["CI CD"])
    }

    func testParserSkipsKnownTermsWithoutNewAliasesButKeepsKnownTermsWithNewAlias() throws {
        let edit1 = makeEdit(
            insertedFragment: "继续使用都沃语音输入",
            finalFragment: "继续使用Douvo语音输入",
            changedBefore: "都沃",
            changedAfter: "Douvo"
        )
        let edit2 = makeEdit(
            insertedFragment: "我把豆沃更新了",
            finalFragment: "我把Douvo更新了",
            changedBefore: "豆沃",
            changedAfter: "Douvo"
        )
        let edit3 = makeEdit(
            insertedFragment: "今天用了 swift ui 写界面",
            finalFragment: "今天用了 SwiftUI 写界面",
            changedBefore: "swift ui",
            changedAfter: "SwiftUI"
        )

        let existing = [
            VocabularyEntry(term: "Douvo", aliases: ["都沃"]),
            VocabularyEntry(term: "SwiftUI", aliases: ["swift ui"])
        ]

        let response = """
        {
          "items": [
            {
              "term": "douvo",
              "aliases": ["都沃"],
              "confidence": 0.8,
              "source_ids": ["\(edit1.id.uuidString)"]
            },
            {
              "term": "Douvo",
              "aliases": ["豆沃"],
              "confidence": 0.92,
              "source_ids": ["\(edit2.id.uuidString)"]
            },
            {
              "term": "SwiftUI",
              "aliases": ["swift ui"],
              "confidence": 0.95,
              "source_ids": ["\(edit3.id.uuidString)"]
            }
          ]
        }
        """

        let suggestions = try VocabularyExtractionParser.parseAndValidate(
            response: response,
            edits: [edit1, edit2, edit3],
            existingEntries: existing,
            ignoredTerms: []
        )

        // SwiftUI already has "swift ui" -> skipped.
        // Douvo deduplicated across both items, "都沃" already known -> only brand-new alias "豆沃" kept.
        XCTAssertEqual(suggestions.count, 1)
        XCTAssertEqual(suggestions[0].term, "Douvo")
        XCTAssertEqual(suggestions[0].aliases, ["豆沃"])
        XCTAssertEqual(suggestions[0].occurrenceCount, 2)
        XCTAssertEqual(suggestions[0].confidence, 0.92, accuracy: 0.001)
    }

    // MARK: - Coordinator Manual Extraction & Rollback

    func testCoordinatorManualExtractPersistsSuggestionsAndMarksEditsExtracted() async throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let (queue, tempDir) = makeTempQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let edit = makeEdit(
            insertedFragment: "帮我检查一下豆沃的日志",
            finalFragment: "帮我检查一下Douvo的日志",
            changedBefore: "豆沃",
            changedAfter: "Douvo"
        )
        XCTAssertTrue(queue.enqueue(edit))

        let mockResponse = """
        {"items":[{"term":"Douvo","aliases":["豆沃"],"reason":"App name","confidence":0.93,"source_ids":["\(edit.id.uuidString)"]}]}
        """
        let client = MockVocabularyExtractionLLMClient(response: .success(mockResponse))
        let coordinator = VocabularyExtractionCoordinator(
            queue: queue,
            llmClient: client,
            existingEntriesProvider: { [] },
            settingsSuiteName: suiteName,
            autoTriggerDelayNanoseconds: 20_000_000
        )

        let outcome = await coordinator.extractNow(trigger: .manual)

        XCTAssertTrue(outcome.succeeded)
        XCTAssertEqual(outcome.processedEditCount, 1)
        XCTAssertEqual(outcome.addedSuggestionCount, 1)
        XCTAssertNil(outcome.skippedReason)
        XCTAssertNil(outcome.errorDescription)

        let callCount = await client.callCount()
        XCTAssertEqual(callCount, 1)

        let snapshot = queue.snapshot()
        XCTAssertEqual(snapshot.pendingCount, 0)
        XCTAssertEqual(snapshot.edits.first?.status, .extracted)
        XCTAssertEqual(snapshot.recentLearned.count, 1)
        XCTAssertEqual(snapshot.recentLearned.first?.term, "Douvo")
        XCTAssertEqual(snapshot.recentLearned.first?.aliases, ["豆沃"])
        XCTAssertNil(snapshot.lastExtractionError)
        XCTAssertNotNil(snapshot.lastExtractionSummary)

        let storedEntries = VocabularyStore.entries(defaults: defaults)
        XCTAssertEqual(storedEntries.count, 1)
        XCTAssertEqual(storedEntries.first?.term, "Douvo")
        XCTAssertEqual(storedEntries.first?.aliases, ["豆沃"])
        XCTAssertEqual(storedEntries.first?.source, .autoLearned)

        let isExtracting = await coordinator.currentIsExtracting()
        XCTAssertFalse(isExtracting)

        // Subsequent manual trigger with no pending edits skips cleanly.
        let secondOutcome = await coordinator.extractNow(trigger: .manual)
        XCTAssertTrue(secondOutcome.succeeded)
        XCTAssertEqual(secondOutcome.skippedReason, "no_pending_edits")
    }

    func testCoordinatorRollsBackEditsWhenLLMThrowsOrReturnsMalformedJSON() async throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let (queue, tempDir) = makeTempQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let edit = makeEdit(
            insertedFragment: "用 cloud code 跑测试",
            finalFragment: "用 Claude Code 跑测试",
            changedBefore: "cloud code",
            changedAfter: "Claude Code"
        )
        XCTAssertTrue(queue.enqueue(edit))

        // Case 1: LLM throws an error
        let failingClient = MockVocabularyExtractionLLMClient(response: .failure(MockLLMError.networkFailure))
        let failingCoordinator = VocabularyExtractionCoordinator(
            queue: queue,
            llmClient: failingClient,
            existingEntriesProvider: { [] },
            settingsSuiteName: suiteName,
            autoTriggerDelayNanoseconds: 20_000_000
        )

        let failureOutcome = await failingCoordinator.extractNow(trigger: .manual)
        XCTAssertFalse(failureOutcome.succeeded)
        XCTAssertEqual(failureOutcome.processedEditCount, 0)
        XCTAssertNotNil(failureOutcome.errorDescription)

        let afterThrowSnapshot = queue.snapshot()
        XCTAssertEqual(afterThrowSnapshot.pendingCount, 1)
        XCTAssertEqual(afterThrowSnapshot.edits.first?.status, .pending)
        XCTAssertTrue(afterThrowSnapshot.suggestions.isEmpty)
        XCTAssertEqual(afterThrowSnapshot.lastExtractionError, MockLLMError.networkFailure.errorDescription)

        // Case 2: LLM returns malformed JSON
        let badJSONClient = MockVocabularyExtractionLLMClient(response: .success("not valid json {"))
        let badJSONCoordinator = VocabularyExtractionCoordinator(
            queue: queue,
            llmClient: badJSONClient,
            existingEntriesProvider: { [] },
            settingsSuiteName: suiteName,
            autoTriggerDelayNanoseconds: 20_000_000
        )

        let badJSONOutcome = await badJSONCoordinator.extractNow(trigger: .manual)
        XCTAssertFalse(badJSONOutcome.succeeded)
        XCTAssertEqual(badJSONOutcome.processedEditCount, 0)
        XCTAssertEqual(
            badJSONOutcome.errorDescription,
            VocabularyExtractionError.invalidJSON.errorDescription
        )

        let afterBadJSONSnapshot = queue.snapshot()
        XCTAssertEqual(afterBadJSONSnapshot.pendingCount, 1)
        XCTAssertEqual(afterBadJSONSnapshot.edits.first?.status, .pending)
        XCTAssertEqual(
            afterBadJSONSnapshot.lastExtractionError,
            VocabularyExtractionError.invalidJSON.errorDescription
        )
    }

    func testCoordinatorSkipsConcurrentExtractionWhileAlreadyExtracting() async throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let (queue, tempDir) = makeTempQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let edit = makeEdit(
            insertedFragment: "打开豆沃",
            finalFragment: "打开Douvo",
            changedBefore: "豆沃",
            changedAfter: "Douvo"
        )
        XCTAssertTrue(queue.enqueue(edit))

        let slowClient = MockVocabularyExtractionLLMClient(
            response: .success("{\"items\":[{\"term\":\"Douvo\",\"aliases\":[\"豆沃\"]}]}"),
            delayNanoseconds: 150_000_000
        )
        let coordinator = VocabularyExtractionCoordinator(
            queue: queue,
            llmClient: slowClient,
            existingEntriesProvider: { [] },
            settingsSuiteName: suiteName
        )

        async let first = coordinator.extractNow(trigger: .manual)
        try await Task.sleep(nanoseconds: 30_000_000)
        let second = await coordinator.extractNow(trigger: .manual)
        let firstResult = await first

        XCTAssertEqual(second.skippedReason, "already_extracting")
        XCTAssertTrue(firstResult.succeeded)
        XCTAssertEqual(firstResult.processedEditCount, 1)
    }

    // MARK: - Auto-Trigger Scheduling

    func testScheduleAutoExtractionRespectsThresholdIdleStateAndDebounce() async throws {
        let (defaults, suiteName) = try makeIsolatedDefaults()
        defer { defaults.removePersistentDomain(forName: suiteName) }

        AutoVocabularySettingsStore.setAutoExtractEnabled(true, defaults: defaults)
        AutoVocabularySettingsStore.setBatchThreshold(3, defaults: defaults)

        let (queue, tempDir) = makeTempQueue()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let edit1 = makeEdit(
            insertedFragment: "第一个豆沃修改",
            finalFragment: "第一个Douvo修改",
            changedBefore: "豆沃",
            changedAfter: "Douvo"
        )
        let edit2 = makeEdit(
            insertedFragment: "第二个豆沃修改",
            finalFragment: "第二个Douvo修改",
            changedBefore: "豆沃",
            changedAfter: "Douvo"
        )
        let edit3 = makeEdit(
            insertedFragment: "第三个豆沃修改",
            finalFragment: "第三个Douvo修改",
            changedBefore: "豆沃",
            changedAfter: "Douvo"
        )

        let client = MockVocabularyExtractionLLMClient(
            response: .success("{\"items\":[{\"term\":\"Douvo\",\"aliases\":[\"豆沃\"],\"confidence\":0.9}]}")
        )
        let coordinator = VocabularyExtractionCoordinator(
            queue: queue,
            llmClient: client,
            existingEntriesProvider: { [] },
            settingsSuiteName: suiteName,
            autoTriggerDelayNanoseconds: 40_000_000
        )

        // 1. Below threshold (2 < 3): must NOT trigger.
        XCTAssertTrue(queue.enqueue(edit1))
        XCTAssertTrue(queue.enqueue(edit2))
        await coordinator.scheduleAutoExtractionIfReady { true }
        try await Task.sleep(nanoseconds: 100_000_000)
        var calls = await client.callCount()
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(queue.snapshot().pendingCount, 2)

        // 2. At threshold (3 >= 3), but system is NOT idle: must NOT trigger.
        XCTAssertTrue(queue.enqueue(edit3))
        await coordinator.scheduleAutoExtractionIfReady { false }
        try await Task.sleep(nanoseconds: 100_000_000)
        calls = await client.callCount()
        XCTAssertEqual(calls, 0)
        XCTAssertEqual(queue.snapshot().pendingCount, 3)

        // 3. Auto-extract disabled: must NOT trigger even when idle & above threshold.
        AutoVocabularySettingsStore.setAutoExtractEnabled(false, defaults: defaults)
        await coordinator.scheduleAutoExtractionIfReady { true }
        try await Task.sleep(nanoseconds: 100_000_000)
        calls = await client.callCount()
        XCTAssertEqual(calls, 0)

        // 4. Re-enable auto-extract and fire twice rapidly while idle: debounces into 1 LLM call.
        AutoVocabularySettingsStore.setAutoExtractEnabled(true, defaults: defaults)
        await coordinator.scheduleAutoExtractionIfReady { true }
        await coordinator.scheduleAutoExtractionIfReady { true }
        try await Task.sleep(nanoseconds: 150_000_000)

        calls = await client.callCount()
        XCTAssertEqual(calls, 1)
        let finalSnapshot = queue.snapshot()
        XCTAssertEqual(finalSnapshot.pendingCount, 0)
        XCTAssertEqual(finalSnapshot.recentLearned.count, 1)
        XCTAssertEqual(finalSnapshot.recentLearned.first?.term, "Douvo")
        XCTAssertEqual(finalSnapshot.recentLearned.first?.aliases, ["豆沃"])

        let storedEntries = VocabularyStore.entries(defaults: defaults)
        XCTAssertEqual(storedEntries.count, 1)
        XCTAssertEqual(storedEntries.first?.term, "Douvo")
        XCTAssertEqual(storedEntries.first?.aliases, ["豆沃"])
        XCTAssertEqual(storedEntries.first?.source, .autoLearned)
    }

    func testParserDropsLowConfidenceItemsForAutoLearn() throws {
        let edit = makeEdit(
            insertedFragment: "看看豆沃配置",
            finalFragment: "看看Douvo配置",
            changedBefore: "豆沃",
            changedAfter: "Douvo"
        )
        let response = """
        {"items":[{"term":"Douvo","aliases":["豆沃"],"reason":"uncertain","confidence":0.4}]}
        """

        let items = try VocabularyExtractionParser.parseAndValidate(
            response: response,
            edits: [edit],
            existingEntries: [],
            ignoredTerms: []
        )

        XCTAssertTrue(items.isEmpty)
    }

    // MARK: - RemoteLLMPostProcessor.completeRaw

    func testRemoteLLMCompleteRawThrowsNotConfiguredWhenMissingCredentials() async {
        let emptyConfig = RemoteLLMConfiguration(
            provider: .custom,
            baseURL: "",
            apiKey: "",
            model: "",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .disabled
        )

        do {
            _ = try await RemoteLLMPostProcessor.shared.completeRaw(
                instructions: "System",
                userPrompt: "User",
                configuration: emptyConfig,
                maxTokens: 64
            )
            XCTFail("Expected RemoteLLMError.notConfigured")
        } catch let error as RemoteLLMError {
            if case .notConfigured = error {
                XCTAssertNotNil(error.errorDescription)
            } else {
                XCTFail("Unexpected RemoteLLMError: \(error)")
            }
        } catch {
            XCTFail("Unexpected error: \(error)")
        }
    }
}
