import Foundation
import XCTest
@testable import Douvo

final class IncrementalRevisionTests: XCTestCase {
    private func makePromptConfiguration(
        punctuationStyle: PunctuationStyle = .complete
    ) -> LocalLLMPromptConfiguration {
        LocalLLMPromptConfiguration(
            systemPromptTemplate: LocalLLMSettingsStore.defaultSystemPrompt,
            userPromptTemplate: LocalLLMSettingsStore.defaultUserPromptTemplate,
            vocabulary: "textarea\nREADME",
            punctuationStyle: punctuationStyle,
            removeFillerWords: true,
            softenEmotionalLanguage: false,
            outputStyle: .original,
            outputStyleStrength: .medium,
            customOutputStyleInstruction: "",
            environmentContext: "",
            userIdentity: "",
            selectedText: "",
            translationLanguage: "",
            recentDictationContext: ""
        )
    }

    func testProviderEligibilityCoversChatterflyWebAndAndroidButExcludesBageshuo() {
        XCTAssertTrue(ASRProvider.chatterfly.supportsIncrementalRevision)
        XCTAssertTrue(ASRProvider.web.supportsIncrementalRevision)
        XCTAssertTrue(ASRProvider.android.supportsIncrementalRevision)
        XCTAssertFalse(ASRProvider.bageshuo.supportsIncrementalRevision)
    }

    func testChunkerHoldsBeforeActivationAndSplitsAtSentenceBoundariesWithNativeStablePrefix() {
        let policy = IncrementalRevisionPolicy(
            activationSeconds: 45,
            minChunkChars: 20,
            maxChunkChars: 80,
            clauseFallbackChars: 50,
            tailSafetyChars: 10,
            requiredStableUpdates: 3
        )
        var chunker = IncrementalTranscriptChunker(policy: policy)

        let sentence1 = "今天我们先讨论语音输入延迟优化的核心问题。"
        let sentence2 = "第二步是验证 README.md 和版本号 3.14 的切分边界。"
        let incompleteTail = "接下来我们再看一下没有说完的半句"

        // Before 45s activation threshold, nothing should be emitted.
        let early = chunker.ingest(
            fullText: sentence1 + sentence2 + incompleteTail,
            nativeStablePrefix: sentence1 + sentence2 + incompleteTail,
            elapsedSeconds: 30
        )
        XCTAssertTrue(early.isEmpty)
        XCTAssertTrue(chunker.committedRawText.isEmpty)

        // At 45s, emit completed sentences while holding back the incomplete trailing sentence.
        let active = chunker.ingest(
            fullText: sentence1 + sentence2 + incompleteTail,
            nativeStablePrefix: sentence1 + sentence2 + incompleteTail,
            elapsedSeconds: 46
        )
        XCTAssertEqual(active.joined(), sentence1 + sentence2)
        XCTAssertEqual(chunker.committedRawText, sentence1 + sentence2)
        // Confirm README.md and 3.14 were NOT split mid-token
        XCTAssertTrue(active.contains { $0.contains("README.md") && $0.contains("3.14") })
    }

    func testGenericClientSideStabilityTrackingWorksWithoutNativeStablePrefix() {
        let policy = IncrementalRevisionPolicy(
            activationSeconds: 45,
            minChunkChars: 18,
            maxChunkChars: 80,
            clauseFallbackChars: 50,
            tailSafetyChars: 12,
            requiredStableUpdates: 3
        )
        var chunker = IncrementalTranscriptChunker(policy: policy)

        let s1 = "第一段已经稳定下来的完整句子在这里结束。"
        let tail1 = "这是尾巴还在变化一"
        let tail2 = "这是尾巴还在变化一二三四五六"
        let tail3 = "这是尾巴还在变化一二三四五六七八九十"

        // Update 1: baseline snapshot (no common prefix yet)
        XCTAssertEqual(chunker.ingest(fullText: s1 + tail1, nativeStablePrefix: nil, elapsedSeconds: 46), [])
        // Update 2: stable count = 1
        XCTAssertEqual(chunker.ingest(fullText: s1 + tail2, nativeStablePrefix: nil, elapsedSeconds: 47), [])
        // Update 3: stable count = 2
        XCTAssertEqual(chunker.ingest(fullText: s1 + tail2 + "继续", nativeStablePrefix: nil, elapsedSeconds: 48), [])
        // Update 4: stable count = 3 -> s1 is safely past tailSafetyChars and confirmed stable!
        let emitted = chunker.ingest(fullText: s1 + tail3, nativeStablePrefix: nil, elapsedSeconds: 49)
        XCTAssertEqual(emitted, [s1])
        XCTAssertEqual(chunker.committedRawText, s1)
    }

    func testChunkerFlagsPrefixRegressionWhenSpokenPrefixIsRewrittenMidRecording() {
        let policy = IncrementalRevisionPolicy(
            activationSeconds: 10,
            minChunkChars: 15,
            maxChunkChars: 80,
            clauseFallbackChars: 50,
            tailSafetyChars: 5,
            requiredStableUpdates: 2
        )
        var chunker = IncrementalTranscriptChunker(policy: policy)

        let s1 = "前面这段已经提交给多轮润色了。"
        let emitted = chunker.ingest(
            fullText: s1 + "后面还在继续说话",
            nativeStablePrefix: s1,
            elapsedSeconds: 12
        )
        XCTAssertEqual(emitted, [s1])
        XCTAssertFalse(chunker.hasPrefixRegression)

        // ASR unexpectedly rewrites a spoken word inside the committed prefix.
        let afterRegression = chunker.ingest(
            fullText: "前面这段已经改成别的词了。后面还在继续说话",
            nativeStablePrefix: "前面这段已经改成别的词了。",
            elapsedSeconds: 15
        )
        XCTAssertTrue(afterRegression.isEmpty)
        XCTAssertTrue(chunker.hasPrefixRegression)
    }

    func testAlignerHandlesExactMatchTwoPassPunctuationShiftAndSpokenWordMismatch() {
        // 1. Exact prefix match
        let exact = IncrementalTranscriptAligner.align(
            coveredPrefix: "第一句话结束了。",
            in: "第一句话结束了。这是最后补充的尾巴"
        )
        XCTAssertEqual(exact, .init(tailText: "这是最后补充的尾巴", exactPrefixMatch: true))

        // 2. Punctuation/whitespace/case shift (e.g. Android force_asr_twopass)
        let loose = IncrementalTranscriptAligner.align(
            coveredPrefix: "今天先看 readme 点 md 然后讨论缓存",
            in: "今天先看 README 点 MD，然后讨论缓存。最后再看测试结果"
        )
        XCTAssertEqual(loose, .init(tailText: "最后再看测试结果", exactPrefixMatch: false))

        // 3. Real spoken word changed by two-pass -> must return nil for safe fallback
        let mismatch = IncrementalTranscriptAligner.align(
            coveredPrefix: "会议改到周三下午四点。",
            in: "会议改到周四下午四点。请大家准时参加。"
        )
        XCTAssertNil(mismatch)
    }

    func testOutputJoinerHandlesCJKAndEnglishAndOmitFinalPunctuation() {
        XCTAssertEqual(
            IncrementalOutputJoiner.join(["第一句整理完成。", "第二句接着说。"], punctuationStyle: .complete),
            "第一句整理完成。第二句接着说。"
        )
        XCTAssertEqual(
            IncrementalOutputJoiner.join(["First sentence.", "Second sentence."], punctuationStyle: .complete),
            "First sentence. Second sentence."
        )
        // .omitFinal preserves internal period and only removes final trailing punctuation
        XCTAssertEqual(
            IncrementalOutputJoiner.join(["第一句整理完成。", "第二句接着说。"], punctuationStyle: .omitFinal),
            "第一句整理完成。第二句接着说"
        )
        XCTAssertEqual(
            IncrementalOutputJoiner.join(["第一句", "第二句"], punctuationStyle: .spaces),
            "第一句 第二句"
        )
    }

    func testCoordinatorShortDictationFallsBackWithoutCallingLLM() async {
        let client = MockIncrementalTurnClient()
        let coordinator = IncrementalRevisionCoordinator(
            turnClient: client,
            promptConfiguration: makePromptConfiguration(),
            policy: .default
        )

        await coordinator.handleUpdate(
            fullText: "这是一段十秒的短语音测试内容。",
            nativeStablePrefix: "这是一段十秒的短语音测试内容。",
            elapsedSeconds: 10
        )

        let outcome = await coordinator.finalize(finalRawText: "这是一段十秒的短语音测试内容。")
        switch outcome {
        case .fallback(let reason, let backgroundTurns):
            XCTAssertEqual(reason, "not_triggered")
            XCTAssertEqual(backgroundTurns, 0)
        case .completed:
            XCTFail("Short dictation under activation threshold should not trigger incremental turns.")
        }
        let callCount = await client.callCount
        XCTAssertEqual(callCount, 0)
    }

    func testCoordinatorRevisesBackgroundChunksAndOnlyRevisesTailAtStop() async {
        let client = MockIncrementalTurnClient()
        let policy = IncrementalRevisionPolicy(
            activationSeconds: 45,
            minChunkChars: 18,
            maxChunkChars: 80,
            clauseFallbackChars: 50,
            tailSafetyChars: 10,
            requiredStableUpdates: 2
        )
        let coordinator = IncrementalRevisionCoordinator(
            turnClient: client,
            promptConfiguration: makePromptConfiguration(punctuationStyle: .omitFinal),
            policy: policy
        )

        let chunk1 = "第一段在说话过程中已经稳定定稿并可以提交了。"
        let chunk2 = "第二段在停录前也完成了后台多轮润色处理。"
        let tail = "最后尾巴只有几个字"

        await coordinator.handleUpdate(
            fullText: chunk1 + "继续说",
            nativeStablePrefix: chunk1,
            elapsedSeconds: 46
        )
        await coordinator.handleUpdate(
            fullText: chunk1 + chunk2 + "最后尾巴",
            nativeStablePrefix: chunk1 + chunk2,
            elapsedSeconds: 52
        )

        // Simulate Android two-pass changing punctuation in chunk1/chunk2 while keeping spoken words identical
        let finalFromTwoPass = "第一段在说话过程中，已经稳定定稿并可以提交了！第二段在停录前也完成了后台多轮润色处理。" + tail
        let outcome = await coordinator.finalize(finalRawText: finalFromTwoPass)

        switch outcome {
        case .completed(let result):
            XCTAssertEqual(result.metadata["incremental_enabled"], "true")
            XCTAssertEqual(result.metadata["incremental_outcome"], "completed")
            XCTAssertEqual(result.metadata["incremental_turns"], "3")
            XCTAssertEqual(result.metadata["incremental_background_turns"], "2")
            XCTAssertEqual(result.metadata["incremental_exact_prefix_match"], "false")
            XCTAssertEqual(result.text, chunk1 + chunk2 + tail)
        case .fallback(let reason, _):
            XCTFail("Expected incremental completion, got fallback: \(reason)")
        }

        let chunksSeen = await client.receivedChunks
        XCTAssertEqual(chunksSeen, [chunk1, chunk2, tail])
        let released = await client.wasReleased
        XCTAssertTrue(released)
    }

    func testCoordinatorFallsBackWhenTwoPassChangesEarlierSpokenWords() async {
        let client = MockIncrementalTurnClient()
        let policy = IncrementalRevisionPolicy(
            activationSeconds: 45,
            minChunkChars: 15,
            maxChunkChars: 80,
            clauseFallbackChars: 50,
            tailSafetyChars: 5,
            requiredStableUpdates: 2
        )
        let coordinator = IncrementalRevisionCoordinator(
            turnClient: client,
            promptConfiguration: makePromptConfiguration(),
            policy: policy
        )

        let chunk1 = "这次会议先定在周三下午三点准时开始。"
        await coordinator.handleUpdate(
            fullText: chunk1 + "然后大家一起过方案",
            nativeStablePrefix: chunk1,
            elapsedSeconds: 48
        )

        // Two-pass corrected "周三" -> "周四" in the already-revised prefix -> must fall back
        let outcome = await coordinator.finalize(finalRawText: "这次会议先定在周四下午三点准时开始。然后大家一起过方案。")
        switch outcome {
        case .fallback(let reason, _):
            XCTAssertEqual(reason, "prefix_mismatch")
        case .completed:
            XCTFail("Expected prefix_mismatch fallback when spoken words changed.")
        }
        let released = await client.wasReleased
        XCTAssertTrue(released)
    }

    func testCoordinatorFallsBackCleanlyWhenBackgroundTurnFails() async {
        let client = MockIncrementalTurnClient(shouldFail: true)
        let policy = IncrementalRevisionPolicy(
            activationSeconds: 45,
            minChunkChars: 15,
            maxChunkChars: 80,
            clauseFallbackChars: 50,
            tailSafetyChars: 5,
            requiredStableUpdates: 2
        )
        let coordinator = IncrementalRevisionCoordinator(
            turnClient: client,
            promptConfiguration: makePromptConfiguration(),
            policy: policy
        )

        let chunk1 = "这段文本触发后台润色但模型报错。"
        await coordinator.handleUpdate(
            fullText: chunk1 + "尾巴",
            nativeStablePrefix: chunk1,
            elapsedSeconds: 50
        )

        let outcome = await coordinator.finalize(finalRawText: chunk1 + "尾巴")
        switch outcome {
        case .fallback(let reason, _):
            XCTAssertEqual(reason, "background_turn_failed")
        case .completed:
            XCTFail("Expected fallback after background turn failure.")
        }
    }

    func testRemoteIncrementalTurnClientAccumulatesMultiTurnMessagesAndSkipsFailedTurns() async throws {
        MockIncrementalRemoteURLProtocol.reset()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockIncrementalRemoteURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        let remoteConfig = RemoteLLMConfiguration(
            provider: .deepseek,
            baseURL: "https://incremental-test.example.com/v1",
            apiKey: "sk-test",
            model: "deepseek-chat",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .disabled
        )
        let client = RemoteLLMIncrementalTurnClient(configuration: remoteConfig, session: session)
        let profile = LocalLLMGenerationProfile.currentCorrection(for: "sample")

        // Turn 1 succeeds
        MockIncrementalRemoteURLProtocol.enqueue(statusCode: 200, content: "第一段整理好了。")
        let out1 = try await client.reviseTurn(
            chunk: "第一段原始文本",
            isFirstTurn: true,
            instructions: "SYSTEM_PROMPT",
            userPrompt: "USER_TURN_1",
            generationProfile: profile
        )
        XCTAssertEqual(out1, "第一段整理好了。")

        // Turn 2 fails (HTTP 500) -> must NOT pollute history
        MockIncrementalRemoteURLProtocol.enqueue(statusCode: 500, content: "server error")
        do {
            _ = try await client.reviseTurn(
                chunk: "失败的一段",
                isFirstTurn: false,
                instructions: "SYSTEM_PROMPT",
                userPrompt: "USER_TURN_FAIL",
                generationProfile: profile
            )
            XCTFail("Expected HTTP 500 error")
        } catch {
            // expected
        }

        // Turn 3 succeeds -> should only contain [system, user1, assistant1, user3]
        MockIncrementalRemoteURLProtocol.enqueue(statusCode: 200, content: "第二段整理好了。")
        let out3 = try await client.reviseTurn(
            chunk: "第二段原始文本",
            isFirstTurn: false,
            instructions: "SYSTEM_PROMPT",
            userPrompt: "USER_TURN_2",
            generationProfile: profile
        )
        XCTAssertEqual(out3, "第二段整理好了。")

        let payloads = MockIncrementalRemoteURLProtocol.recordedBodies()
        XCTAssertEqual(payloads.count, 3)

        let turn1Messages = payloads[0]["messages"] as? [[String: String]]
        XCTAssertEqual(turn1Messages?.map { $0["role"] ?? "" }, ["system", "user"])
        XCTAssertEqual(turn1Messages?.map { $0["content"] ?? "" }, ["SYSTEM_PROMPT", "USER_TURN_1"])

        let turn3Messages = payloads[2]["messages"] as? [[String: String]]
        XCTAssertEqual(turn3Messages?.map { $0["role"] ?? "" }, ["system", "user", "assistant", "user"])
        XCTAssertEqual(
            turn3Messages?.map { $0["content"] ?? "" },
            ["SYSTEM_PROMPT", "USER_TURN_1", "第一段整理好了。", "USER_TURN_2"]
        )
    }
}

private actor MockIncrementalTurnClient: IncrementalRevisionTurnClient {
    nonisolated let backendName = "mock"
    nonisolated let modelName = "mock-model"

    private let shouldFail: Bool
    private(set) var receivedChunks: [String] = []
    private(set) var wasReleased = false

    var callCount: Int { receivedChunks.count }

    init(shouldFail: Bool = false) {
        self.shouldFail = shouldFail
    }

    func reviseTurn(
        chunk: String,
        isFirstTurn: Bool,
        instructions: String,
        userPrompt: String,
        generationProfile: LocalLLMGenerationProfile
    ) async throws -> String {
        receivedChunks.append(chunk)
        if shouldFail {
            throw NSError(domain: "MockError", code: 1)
        }
        return chunk
    }

    func release() async {
        wasReleased = true
    }
}

private final class MockIncrementalRemoteRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var queued: [(statusCode: Int, content: String)] = []
    private var bodies: [[String: Any]] = []

    func reset() {
        lock.lock()
        queued.removeAll()
        bodies.removeAll()
        lock.unlock()
    }

    func enqueue(statusCode: Int, content: String) {
        lock.lock()
        queued.append((statusCode, content))
        lock.unlock()
    }

    func recordAndDequeue(bodyData: Data?) -> (statusCode: Int, content: String) {
        lock.lock()
        defer { lock.unlock() }
        if let bodyData,
           let obj = try? JSONSerialization.jsonObject(with: bodyData) as? [String: Any] {
            bodies.append(obj)
        }
        if queued.isEmpty {
            return (200, "ok")
        }
        return queued.removeFirst()
    }

    func snapshotBodies() -> [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return bodies
    }
}

private final class MockIncrementalRemoteURLProtocol: URLProtocol {
    private static let recorder = MockIncrementalRemoteRecorder()

    static func reset() { recorder.reset() }
    static func enqueue(statusCode: Int, content: String) { recorder.enqueue(statusCode: statusCode, content: content) }
    static func recordedBodies() -> [[String: Any]] { recorder.snapshotBodies() }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let bodyData = Self.readBody(from: request)
        let next = Self.recorder.recordAndDequeue(bodyData: bodyData)
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: next.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        let responseData: Data
        if (200..<300).contains(next.statusCode) {
            let payload: [String: Any] = [
                "choices": [
                    ["message": ["content": next.content]]
                ]
            ]
            responseData = (try? JSONSerialization.data(withJSONObject: payload)) ?? Data()
        } else {
            responseData = Data(next.content.utf8)
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: responseData)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBody(from request: URLRequest) -> Data? {
        if let data = request.httpBody {
            return data
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}
