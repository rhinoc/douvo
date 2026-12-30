import Foundation
import XCTest
@testable import Douvo

final class RecentContextLeakGuardTests: XCTestCase {
    private let history = """
    帮我看一下这个版本的发版说明有没有漏掉什么重要改动。
    另外明天下午三点记得把测试报告发到群里。
    """

    func testRejectsCompleteReplacementWithPreviousUtterance() {
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "另外明天下午三点记得把测试报告发到群里。",
                original: "晚上回家顺便买两瓶牛奶",
                recentDictationContext: history
            )
        )
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "另外明天下午三点记得把测试报告发到群里。",
                original: "刚才那个报错好像是空指针导致的",
                recentDictationContext: history
            )
        )
    }

    func testRejectsAppendedPreviousUtterance() {
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "好的没问题，另外明天下午三点记得把测试报告发到群里。",
                original: "好的没问题",
                recentDictationContext: history
            )
        )
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "再看一眼\n另外明天下午三点记得把测试报告发到群里。",
                original: "再看一眼",
                recentDictationContext: history
            )
        )
    }

    func testRejectsShortPreviousUtteranceReplacingUnrelatedSpeech() {
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "明天开会",
                original: "晚上吃拉面",
                recentDictationContext: "明天开会"
            )
        )
    }

    func testRejectsEnglishMultiWordHistoryLeakAndLegacySeparatorFormat() {
        let legacyHistory = "First old message\n---\nPlease remember to send the release report"
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "Please remember to send the release report.",
                original: "open the browser settings",
                recentDictationContext: legacyHistory
            )
        )
    }

    func testRejectsLeakedRecentContextTags() {
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "<recent_context>\n好的\n</recent_context>",
                original: "好的",
                recentDictationContext: history
            )
        )
    }

    func testAllowsIntentionalRepetitionOfPreviousUtterance() {
        XCTAssertTrue(
            LocalLLMPostProcessor.isUsableCorrection(
                "另外明天下午三点记得把测试报告发到群里。",
                original: "另外明天下午三点记得把测试报告发到群里",
                recentDictationContext: history
            )
        )
    }

    func testAllowsSingleTechnicalTermCorrectionFromRecentContext() {
        XCTAssertTrue(
            LocalLLMPostProcessor.isUsableCorrection(
                "Kubernetes 部署失败了。",
                original: "库伯内特斯部署失败了",
                recentDictationContext: "我在配置 Kubernetes 集群"
            )
        )
    }

    func testAllowsSelectionEditPreservingSelectedTextThatOverlapsRecentContext() {
        XCTAssertTrue(
            LocalLLMPostProcessor.isUsableCorrection(
                "另外明天下午三点记得把测试报告发到群里。",
                original: "加上句号",
                recentDictationContext: history,
                selectedText: "另外明天下午三点记得把测试报告发到群里"
            )
        )
    }

    func testTranslationAllowsTranslatedOutputButRejectsVerbatimHistoryLeak() {
        XCTAssertTrue(
            LocalLLMPostProcessor.isUsableCorrection(
                "Buy two bottles of milk on the way home tonight.",
                original: "晚上回家顺便买两瓶牛奶",
                recentDictationContext: history,
                translationLanguage: "English"
            )
        )
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "另外明天下午三点记得把测试报告发到群里。",
                original: "晚上回家顺便买两瓶牛奶",
                recentDictationContext: history,
                translationLanguage: "English"
            )
        )
    }

    func testRejectsParaphrasedHistoryExpansionOfShortUtterance() {
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "再看一眼发版说明，确认是否有遗漏的重要改动。",
                original: "再看一眼",
                recentDictationContext: history
            )
        )
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "好的，明天下午记得把测试报告发群里。",
                original: "好的",
                recentDictationContext: history
            )
        )
    }

    func testAllowsMultiWordTechnicalTermReplacementFromRecentContext() {
        XCTAssertTrue(
            LocalLLMPostProcessor.isUsableCorrection(
                "我在看 Apache Kafka。",
                original: "我在看阿帕奇卡夫卡",
                recentDictationContext: "集群里跑着 Apache Kafka 和 Redis"
            )
        )
        XCTAssertTrue(
            LocalLLMPostProcessor.isUsableCorrection(
                "我看看那个 TranscriptionManager。",
                original: "我看看那个川思克里普申麦内杰",
                recentDictationContext: "我们在重构 TranscriptionManager 的状态机"
            )
        )
    }

    func testRejectsEnvironmentContextEchoUnlessSpokenByUser() {
        let env = "current_time: 2026-12-30 00:00\nfrontmost_app: Cursor\nwindow_title: Douvo"
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "# 当前环境\ncurrent_time: 2026-12-30 00:00\nfrontmost_app: Cursor",
                original: "等会儿再发吧",
                environmentContext: env
            )
        )
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "空指针导致的错误需要检查 `Cursor` 对象初始化，确保在 `window_title` 设置前已创建。",
                original: "刚才那个报错好像是空指针导致的",
                environmentContext: env
            )
        )
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                "<context>\nfrontmost_app: Cursor\n</context>",
                original: "好的",
                environmentContext: env
            )
        )
        XCTAssertTrue(
            LocalLLMPostProcessor.isUsableCorrection(
                "检查一下 frontmost_app: Cursor 这个字段。",
                original: "检查一下 frontmost_app: Cursor 这个字段",
                environmentContext: env
            )
        )
        XCTAssertTrue(
            LocalLLMPostProcessor.isUsableCorrection(
                "检查一下 window_title 这个字段。",
                original: "检查一下 window_title 这个字段",
                environmentContext: env
            )
        )
    }

    func testCleanResponseUnwrapsOuterTranscriptTagsAndRejectsStrayTags() {
        XCTAssertEqual(
            LocalLLMPostProcessor.cleanCorrectionResponse("<transcript>\n晚上回家顺便买两瓶牛奶。\n</transcript>"),
            "晚上回家顺便买两瓶牛奶。"
        )
        XCTAssertFalse(
            LocalLLMPostProcessor.isUsableCorrection(
                LocalLLMPostProcessor.cleanCorrectionResponse("<transcript>第一句</transcript>\n<transcript>第二句</transcript>"),
                original: "第一句"
            )
        )
    }

    func testDefaultUserPromptWrapsRecentDictationContextAndTranscriptInTags() {
        let config = LocalLLMPromptConfiguration(
            systemPromptTemplate: LocalLLMSettingsStore.defaultSystemPrompt,
            userPromptTemplate: LocalLLMSettingsStore.defaultUserPromptTemplate,
            vocabulary: "",
            punctuationStyle: .complete,
            removeFillerWords: false,
            softenEmotionalLanguage: false,
            outputStyle: .original,
            outputStyleStrength: .medium,
            customOutputStyleInstruction: "",
            environmentContext: "",
            userIdentity: "",
            selectedText: "",
            translationLanguage: "",
            recentDictationContext: "上一句内容"
        )
        let prompt = LocalLLMPostProcessor.correctionPrompt(for: "当前内容", configuration: config)
        XCTAssertTrue(prompt.contains("<recent_context>\n上一句内容\n</recent_context>"))
        XCTAssertTrue(prompt.contains("<transcript>\n当前内容\n</transcript>"))
        XCTAssertTrue(LocalLLMPostProcessor.isStaticSystemPromptTemplate(config.systemPromptTemplate))
    }
}
