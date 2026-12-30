import Foundation
import XCTest
@testable import Douvo

final class PromptCacheAndPrewarmTests: XCTestCase {
    private func makeConfiguration(
        vocabulary: String = "textarea\nplaceholder\nREADME",
        environmentContext: String = "",
        recentDictationContext: String = "",
        systemPromptTemplate: String = LocalLLMSettingsStore.defaultSystemPrompt,
        userPromptTemplate: String = LocalLLMSettingsStore.defaultUserPromptTemplate
    ) -> LocalLLMPromptConfiguration {
        LocalLLMPromptConfiguration(
            systemPromptTemplate: systemPromptTemplate,
            userPromptTemplate: userPromptTemplate,
            vocabulary: vocabulary,
            punctuationStyle: .complete,
            removeFillerWords: true,
            softenEmotionalLanguage: false,
            outputStyle: .original,
            outputStyleStrength: .medium,
            customOutputStyleInstruction: "",
            environmentContext: environmentContext,
            userIdentity: "macOS Swift developer",
            selectedText: "",
            translationLanguage: "",
            recentDictationContext: recentDictationContext
        )
    }

    func testDefaultSystemPromptRemainsStaticAcrossDynamicPerUtteranceInputs() {
        let firstConfig = makeConfiguration(
            environmentContext: "current_time: 2026-12-18 10:00\nfrontmost_app: Cursor",
            recentDictationContext: "刚刚讨论了音频采集模块"
        )
        let secondConfig = makeConfiguration(
            environmentContext: "current_time: 2026-12-18 10:05\nfrontmost_app: Xcode\nwindow_title: Douvo",
            recentDictationContext: "接下来看看 KV cache 复用"
        )

        let firstInstructions = LocalLLMPostProcessor.correctionInstructions(
            for: "text area 里面 place holder 好像有问题",
            configuration: firstConfig
        )
        let secondInstructions = LocalLLMPostProcessor.correctionInstructions(
            for: "帮我更新下 readmi 点 MD",
            configuration: secondConfig
        )

        XCTAssertEqual(
            firstInstructions,
            secondInstructions,
            "Default system prompt must remain byte-for-byte identical when only transcript candidates, environment context, or recent dictation context change."
        )
        XCTAssertTrue(firstInstructions.contains("# 用户身份"))
        XCTAssertTrue(firstInstructions.contains("用户词库完整列表"))
        XCTAssertFalse(firstInstructions.contains("current_time"))
        XCTAssertFalse(firstInstructions.contains("最近口述上下文"))
        XCTAssertFalse(firstInstructions.contains("text area => textarea"))
    }

    func testDefaultUserPromptCarriesAllDynamicBlocksAndHasNoLeadingNewlinesWhenEmpty() {
        let populatedConfig = makeConfiguration(
            environmentContext: "current_time: 2026-12-18 10:00\nfrontmost_app: Cursor",
            recentDictationContext: "刚刚讨论了音频采集模块"
        )
        let populatedPrompt = LocalLLMPostProcessor.correctionPrompt(
            for: "text area 里面有问题",
            configuration: populatedConfig
        )

        XCTAssertTrue(populatedPrompt.contains("<glossary>\n"))
        XCTAssertTrue(populatedPrompt.contains("text area => textarea"))
        XCTAssertTrue(populatedPrompt.contains("<context>\n"))
        XCTAssertTrue(populatedPrompt.contains("frontmost_app: Cursor"))
        XCTAssertTrue(populatedPrompt.contains("<recent_context>\n"))
        XCTAssertTrue(populatedPrompt.contains("刚刚讨论了音频采集模块"))
        XCTAssertTrue(populatedPrompt.contains("<transcript>\ntext area 里面有问题\n</transcript>"))

        let emptyDynamicConfig = makeConfiguration(
            vocabulary: "",
            environmentContext: "",
            recentDictationContext: ""
        )
        let emptyDynamicPrompt = LocalLLMPostProcessor.correctionPrompt(
            for: "你好世界",
            configuration: emptyDynamicConfig
        )
        XCTAssertTrue(
            emptyDynamicPrompt
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .hasPrefix("<transcript>\n你好世界\n</transcript>")
        )
        XCTAssertFalse(emptyDynamicPrompt.contains("<glossary>"))
        XCTAssertFalse(emptyDynamicPrompt.contains("<context>"))
        XCTAssertFalse(emptyDynamicPrompt.contains("<recent_context>"))

        let dynamicPrefixOnlyConfig = makeConfiguration(
            vocabulary: "",
            environmentContext: "",
            recentDictationContext: "",
            userPromptTemplate: LocalLLMSettingsStore.dynamicContextUserPromptPrefix
        )
        XCTAssertEqual(
            LocalLLMPostProcessor.correctionPrompt(for: "你好世界", configuration: dynamicPrefixOnlyConfig),
            ""
        )
    }

    func testCustomSystemPromptStillSupportsDynamicVariablesForBackwardCompatibility() {
        let customConfig = makeConfiguration(
            environmentContext: "frontmost_app: Notes",
            recentDictationContext: "上一句内容",
            systemPromptTemplate: """
            规则
            {{#if vocabularies}}{{vocabularies}}{{/if}}
            {{#if environment_context}}{{environment_context}}{{/if}}
            {{#if recent_dictation_context}}{{recent_dictation_context}}{{/if}}
            """
        )

        let instructions = LocalLLMPostProcessor.correctionInstructions(
            for: "text area 有问题",
            configuration: customConfig
        )

        XCTAssertTrue(instructions.contains("text area => textarea"))
        XCTAssertTrue(instructions.contains("frontmost_app: Notes"))
        XCTAssertTrue(instructions.contains("上一句内容"))
    }

    func testPrefixCacheSentinelsHaveDisjointLeadingCharacters() {
        XCTAssertNotEqual(
            LocalLLMPostProcessor.prefixSentinelA.first,
            LocalLLMPostProcessor.prefixSentinelB.first,
            "Prefix cache sentinels must start with distinct characters so longestCommonTokenPrefix never absorbs sentinel tokens."
        )
        XCTAssertFalse(LocalLLMPostProcessor.prefixSentinelA.isEmpty)
        XCTAssertFalse(LocalLLMPostProcessor.prefixSentinelB.isEmpty)
    }

    func testLongestCommonTokenPrefix() {
        XCTAssertEqual(
            LocalLLMPostProcessor.longestCommonTokenPrefix([1, 2, 3, 10, 11], [1, 2, 3, 20, 21]),
            [1, 2, 3]
        )
        XCTAssertEqual(
            LocalLLMPostProcessor.longestCommonTokenPrefix([5, 6], [5, 6]),
            [5, 6]
        )
        XCTAssertEqual(
            LocalLLMPostProcessor.longestCommonTokenPrefix([1, 2], [3, 4]),
            []
        )
        XCTAssertEqual(
            LocalLLMPostProcessor.longestCommonTokenPrefix([], [1, 2]),
            []
        )
    }

    func testIsStaticSystemPromptTemplateDetection() {
        XCTAssertTrue(LocalLLMPostProcessor.isStaticSystemPromptTemplate(LocalLLMSettingsStore.defaultSystemPrompt))
        XCTAssertFalse(LocalLLMPostProcessor.isStaticSystemPromptTemplate("Rules\n{{vocabularies}}"))
        XCTAssertFalse(LocalLLMPostProcessor.isStaticSystemPromptTemplate("Rules\n{{#if environment_context}}ctx{{/if}}"))
        XCTAssertFalse(LocalLLMPostProcessor.isStaticSystemPromptTemplate("Rules\n{{#if recent_dictation_context}}recent{{/if}}"))
        XCTAssertFalse(LocalLLMPostProcessor.isStaticSystemPromptTemplate("Rules\n{{original}}"))
    }

    func testPrefixCacheKeyDifferentiatesModelInstructionsAndThinkingMode() {
        let a = LocalLLMPrefixCacheKey(model: .light, instructions: "sys", enableThinking: false)
        let b = LocalLLMPrefixCacheKey(model: .light, instructions: "sys", enableThinking: false)
        let diffModel = LocalLLMPrefixCacheKey(model: .quality, instructions: "sys", enableThinking: false)
        let diffInstructions = LocalLLMPrefixCacheKey(model: .light, instructions: "sys2", enableThinking: false)
        let diffThinking = LocalLLMPrefixCacheKey(model: .light, instructions: "sys", enableThinking: true)

        XCTAssertEqual(a, b)
        XCTAssertNotEqual(a, diffModel)
        XCTAssertNotEqual(a, diffInstructions)
        XCTAssertNotEqual(a, diffThinking)
    }

    func testRemotePrewarmURLValidation() {
        XCTAssertEqual(
            RemoteLLMPostProcessor.prewarmURL(from: " https://api.deepseek.com/v1 ")?.absoluteString,
            "https://api.deepseek.com/v1"
        )
        XCTAssertEqual(
            RemoteLLMPostProcessor.prewarmURL(from: "http://127.0.0.1:8000/v1")?.absoluteString,
            "http://127.0.0.1:8000/v1"
        )
        XCTAssertNil(RemoteLLMPostProcessor.prewarmURL(from: ""))
        XCTAssertNil(RemoteLLMPostProcessor.prewarmURL(from: "ftp://example.com/v1"))
        XCTAssertNil(RemoteLLMPostProcessor.prewarmURL(from: "not a url"))
    }

    func testRemotePrewarmSendsHeadWithoutAuthAndHonorsCooldown() async {
        MockPrewarmURLProtocol.reset()
        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.protocolClasses = [MockPrewarmURLProtocol.self]
        let session = URLSession(configuration: sessionConfig)

        let processor = RemoteLLMPostProcessor()
        let config = RemoteLLMConfiguration(
            provider: .deepseek,
            baseURL: "https://prewarm-test.example.com/v1",
            apiKey: "sk-secret-must-not-be-sent",
            model: "deepseek-chat",
            timeoutSeconds: 10,
            temperature: 0,
            reasoningMode: .disabled
        )

        await processor.prewarmConnection(configuration: config, session: session, now: 100)
        // Within 30s cooldown -> skipped
        await processor.prewarmConnection(configuration: config, session: session, now: 115)
        // Past 30s cooldown -> fires again
        await processor.prewarmConnection(configuration: config, session: session, now: 131)

        let requests = MockPrewarmURLProtocol.recordedRequests()
        XCTAssertEqual(requests.count, 2)
        for request in requests {
            XCTAssertEqual(request.httpMethod, "HEAD")
            XCTAssertEqual(request.url?.absoluteString, "https://prewarm-test.example.com/v1")
            XCTAssertNil(
                request.value(forHTTPHeaderField: "Authorization"),
                "Prewarm HEAD request must never send API keys."
            )
        }
    }
}

private final class PrewarmRequestRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var requests: [URLRequest] = []

    func reset() {
        lock.lock()
        requests.removeAll()
        lock.unlock()
    }

    func append(_ request: URLRequest) {
        lock.lock()
        requests.append(request)
        lock.unlock()
    }

    func snapshot() -> [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return requests
    }
}

private final class MockPrewarmURLProtocol: URLProtocol {
    private static let recorder = PrewarmRequestRecorder()

    static func reset() {
        recorder.reset()
    }

    static func recordedRequests() -> [URLRequest] {
        recorder.snapshot()
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        Self.recorder.append(request)

        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: nil
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
