import XCTest
@testable import Douvo

final class TextSpacingFormatterTests: XCTestCase {
    func testBasicCJKLatinAndDigitSpacing() {
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "如果不分层，就是一个英伟达模型厂和usage的关系。"),
            "如果不分层，就是一个英伟达模型厂和 usage 的关系。"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "得继续跟进一下prompt。"),
            "得继续跟进一下 prompt。"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "我的prompt有62 tokens，我很喜欢"),
            "我的 prompt 有 62 tokens，我很喜欢"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "PR我看了，Qwen3-ASR的效果很稳，H100上跑CI里挂了。"),
            "PR 我看了，Qwen3-ASR 的效果很稳，H100 上跑 CI 里挂了。"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "SGLang Omni这边测了2万行，花了1000刀，5月8号下午2点半发版。"),
            "SGLang Omni 这边测了 2 万行，花了 1000 刀，5 月 8 号下午 2 点半发版。"
        )
    }

    func testNumericTechSuffixesAndCurrencyPrefixes() {
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "吞吐提升了50%左右，延迟降到25ms，温度25℃左右。"),
            "吞吐提升了 50% 左右，延迟降到 25ms，温度 25℃ 左右。"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "用C++写内核，C#写工具，吞吐3x提升，支持2K分辨率。"),
            "用 C++ 写内核，C# 写工具，吞吐 3x 提升，支持 2K 分辨率。"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "花了$100买书，原价¥99元。"),
            "花了 $100 买书，原价 ¥99 元。"
        )
    }

    func testDoesNotSpaceCJKPunctuationOrDoubleSpace() {
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "这个PR，我看过了。（SGLang）《Qwen3》“Speculative”都没问题。"),
            "这个 PR，我看过了。（SGLang）《Qwen3》“Speculative”都没问题。"
        )
        let alreadySpaced = "我的 prompt 有 62 tokens，吞吐提升了 50% 左右。"
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: alreadySpaced),
            alreadySpaced
        )
    }

    func testProtectsURLsEmailsFilePathsAndCode() {
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "打开https://example.com/v2/path看下，还有https://zh.wikipedia.org/wiki/中文页面"),
            "打开 https://example.com/v2/path 看下，还有 https://zh.wikipedia.org/wiki/中文页面"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "发邮件给dev.team+1@example.com确认一下"),
            "发邮件给 dev.team+1@example.com 确认一下"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "文件路径/Users/rhinoc/桌面/报告2026.pdf在这里，也可以看~/Documents/笔记v2.md吧"),
            "文件路径 /Users/rhinoc/桌面/报告2026.pdf 在这里，也可以看 ~/Documents/笔记v2.md 吧"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "打开/Users/rhinoc/Desktop看看，然后跑./scripts/run.sh的输出"),
            "打开 /Users/rhinoc/Desktop 看看，然后跑 ./scripts/run.sh 的输出"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "看一下run.sh的输出和`测试Qwen3代码`以及\n```swift\nlet 版本v1 = \"中文Qwen3\"\n```\n完成。"),
            "看一下 run.sh 的输出和`测试Qwen3代码`以及\n```swift\nlet 版本v1 = \"中文Qwen3\"\n```\n完成。"
        )
    }

    func testPreservesNewlinesListsPureLanguagesAndJapanese() {
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "1. 检查PR\n2. 跑swift test"),
            "1. 检查 PR\n2. 跑 swift test"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "Plain English text with 123 numbers."),
            "Plain English text with 123 numbers."
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "纯中文一两年时间三言两语。"),
            "纯中文一两年时间三言两语。"
        )
        XCTAssertEqual(
            TextSpacingFormatter.applyCJKLatinSpacing(to: "日本語のGPT4テスト結果です。"),
            "日本語のGPT4テスト結果です。"
        )
    }

    func testOutputFormattingIntegrationWithPunctuationAndToggle() {
        XCTAssertEqual(
            LocalLLMPostProcessor.applyCorrectionOutputFormatting(
                to: "用Qwen3，跑了50%。",
                punctuationStyle: .spaces,
                cjkLatinSpacing: true
            ),
            "用 Qwen3 跑了 50%"
        )
        XCTAssertEqual(
            LocalLLMPostProcessor.applyCorrectionOutputFormatting(
                to: "跟进一下prompt。",
                punctuationStyle: .omitFinal,
                cjkLatinSpacing: true
            ),
            "跟进一下 prompt"
        )
        XCTAssertEqual(
            LocalLLMPostProcessor.applyCorrectionOutputFormatting(
                to: "跟进一下prompt。",
                punctuationStyle: .omitFinal,
                cjkLatinSpacing: false
            ),
            "跟进一下prompt"
        )
        XCTAssertEqual(
            IncrementalOutputJoiner.join(
                ["用Qwen3", "的效果很好。"],
                punctuationStyle: .complete,
                cjkLatinSpacing: true
            ),
            "用 Qwen3 的效果很好。"
        )
    }

    func testExplicitAliasesRunBeforeCJKLatinSpacingWhenAIDisabled() {
        XCTAssertEqual(
            LocalLLMPostProcessor.applyDisabledOutputFormatting(
                to: "C加加代码，用千问跑50%左右。",
                vocabulary: """
                C加加 => C++
                千问 => Qwen
                """,
                punctuationStyle: .complete,
                cjkLatinSpacing: true
            ),
            "C++ 代码，用 Qwen 跑 50% 左右。"
        )
        XCTAssertEqual(
            LocalLLMPostProcessor.applyDisabledOutputFormatting(
                to: "C加加代码。",
                vocabulary: "C加加 => C++",
                punctuationStyle: .omitFinal,
                cjkLatinSpacing: true
            ),
            "C++ 代码"
        )
    }
}
