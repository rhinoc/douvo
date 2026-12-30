import AppKit
import XCTest
@testable import Douvo

final class ClipboardTransactionTests: XCTestCase {
    func testTransactionRestoresAllOriginalPasteboardTypes() throws {
        let pasteboard = try makePasteboard()
        let originalItem = NSPasteboardItem()
        originalItem.setString("原始文本", forType: .string)
        originalItem.setString("<p>原始文本</p>", forType: .html)
        originalItem.setData(Data([0x01, 0x02, 0x03]), forType: .rtf)
        XCTAssertTrue(pasteboard.writeObjects([originalItem]))

        let transaction = try XCTUnwrap(
            ClipboardTransaction.begin(text: "识别结果", in: pasteboard)
        )
        XCTAssertEqual(pasteboard.string(forType: .string), "识别结果")

        XCTAssertTrue(transaction.restoreIfUnchanged(in: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "原始文本")
        XCTAssertEqual(pasteboard.string(forType: .html), "<p>原始文本</p>")
        XCTAssertEqual(pasteboard.data(forType: .rtf), Data([0x01, 0x02, 0x03]))
    }

    func testTransactionDoesNotRestoreAfterUserChangesClipboard() throws {
        let pasteboard = try makePasteboard()
        pasteboard.setString("原始文本", forType: .string)

        let transaction = try XCTUnwrap(
            ClipboardTransaction.begin(text: "识别结果", in: pasteboard)
        )
        pasteboard.setString("用户刚复制的内容", forType: .string)

        XCTAssertFalse(transaction.restoreIfUnchanged(in: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "用户刚复制的内容")
    }

    func testSnapshotRestoreRequiresExpectedChangeCount() throws {
        let pasteboard = try makePasteboard()
        pasteboard.setString("原始文本", forType: .string)
        let snapshot = ClipboardPasteboardSnapshot(from: pasteboard)

        pasteboard.setString("用户内容", forType: .string)

        XCTAssertFalse(
            snapshot.restore(
                to: pasteboard,
                ifChangeCountIs: snapshot.changeCount,
                andStringIs: "原始文本"
            )
        )
        XCTAssertEqual(pasteboard.string(forType: .string), "用户内容")
    }

    @MainActor
    func testOverlappingCopyForPastePreservesOriginalUserClipboardNotPreviousDictation() throws {
        PasteHelper.resetPendingTransactionForTesting()
        defer { PasteHelper.resetPendingTransactionForTesting() }

        let pasteboard = try makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("用户原始剪贴板", forType: .string)

        let first = try XCTUnwrap(PasteHelper.copyForPaste("上次说的话", in: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "上次说的话")

        let second = try XCTUnwrap(PasteHelper.copyForPaste("这次说的话", in: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "这次说的话")
        XCTAssertFalse(PasteHelper.restoreClipboardIfUnchanged(first, in: pasteboard))

        XCTAssertTrue(PasteHelper.restoreClipboardIfUnchanged(second, in: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "用户原始剪贴板")
    }

    @MainActor
    func testSuspendPendingRestoreDefersClipboardMutationAndRestoresAfterResume() throws {
        PasteHelper.resetPendingTransactionForTesting()
        defer { PasteHelper.resetPendingTransactionForTesting() }

        let pasteboard = try makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("用户原始剪贴板", forType: .string)

        let tx = try XCTUnwrap(PasteHelper.copyForPaste("上次说的话", in: pasteboard))
        let changeCountBeforeSuspend = pasteboard.changeCount

        let preservedOriginal = PasteHelper.suspendPendingRestore(in: pasteboard)
        XCTAssertNotNil(preservedOriginal)

        // While suspended (e.g. during SelectedTextReader copy fallback poll),
        // PasteHelper must NOT mutate pasteboard.changeCount.
        XCTAssertFalse(PasteHelper.restoreClipboardIfUnchanged(tx, in: pasteboard))
        XCTAssertEqual(pasteboard.changeCount, changeCountBeforeSuspend)
        XCTAssertEqual(pasteboard.string(forType: .string), "上次说的话")

        // Once resumed without clipboard replacement, the deferred restore runs.
        PasteHelper.resumePendingRestore(didReplaceClipboard: false)
        XCTAssertEqual(pasteboard.string(forType: .string), "用户原始剪贴板")
    }

    @MainActor
    func testSuspendPendingRestorePreservesTrueOriginalWhenSelectionCopyOccurs() throws {
        PasteHelper.resetPendingTransactionForTesting()
        defer { PasteHelper.resetPendingTransactionForTesting() }

        let pasteboard = try makePasteboard()
        pasteboard.clearContents()
        pasteboard.setString("用户原始剪贴板", forType: .string)

        _ = try XCTUnwrap(PasteHelper.copyForPaste("上次说的话", in: pasteboard))
        let preservedOriginal = try XCTUnwrap(PasteHelper.suspendPendingRestore(in: pasteboard))

        // Simulate target app writing selected text to pasteboard after Cmd+C.
        pasteboard.clearContents()
        pasteboard.setString("选中的文本", forType: .string)

        XCTAssertTrue(preservedOriginal.restore(to: pasteboard))
        PasteHelper.resumePendingRestore(didReplaceClipboard: true)
        XCTAssertEqual(pasteboard.string(forType: .string), "用户原始剪贴板")
    }

    private func makePasteboard() throws -> NSPasteboard {
        let name = NSPasteboard.Name("DouvoClipboardTransactionTests.\(UUID().uuidString)")
        return NSPasteboard(name: name)
    }
}
