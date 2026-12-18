import AppKit
import ApplicationServices
import Foundation
import XCTest
@testable import Douvo

final class PerfPasteAXIOBenchTests: XCTestCase {
    // MARK: - 1. Bounded Clipboard Snapshot

    func testClipboardSnapshotSkipsFilePromisesAndRedundantTIFFWhenPNGPresent() {
        let promisedURLType = NSPasteboard.PasteboardType("com.apple.pasteboard.promised-file-url")
        let promisedMetaType = NSPasteboard.PasteboardType("com.apple.NSFilePromiseItemMetaData")
        let legacyPromiseType = NSPasteboard.PasteboardType("NSFilesPromisePboardType")

        let typesWithPNG: Set<NSPasteboard.PasteboardType> = [.string, .png, .tiff, promisedURLType, promisedMetaType, legacyPromiseType]
        XCTAssertTrue(ClipboardPasteboardSnapshot.shouldSkipType(promisedURLType, itemTypes: typesWithPNG))
        XCTAssertTrue(ClipboardPasteboardSnapshot.shouldSkipType(promisedMetaType, itemTypes: typesWithPNG))
        XCTAssertTrue(ClipboardPasteboardSnapshot.shouldSkipType(legacyPromiseType, itemTypes: typesWithPNG))
        XCTAssertTrue(ClipboardPasteboardSnapshot.shouldSkipType(.tiff, itemTypes: typesWithPNG))
        XCTAssertFalse(ClipboardPasteboardSnapshot.shouldSkipType(.png, itemTypes: typesWithPNG))
        XCTAssertFalse(ClipboardPasteboardSnapshot.shouldSkipType(.string, itemTypes: typesWithPNG))

        // Without PNG, TIFF should NOT be skipped automatically.
        let typesWithoutPNG: Set<NSPasteboard.PasteboardType> = [.string, .tiff]
        XCTAssertFalse(ClipboardPasteboardSnapshot.shouldSkipType(.tiff, itemTypes: typesWithoutPNG))

        let pasteboard = makePasteboard()
        let item = NSPasteboardItem()
        let pngPayload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let tiffPayload = Data(repeating: 0xAA, count: 1024)
        item.setString("screenshot caption", forType: .string)
        item.setData(pngPayload, forType: .png)
        item.setData(tiffPayload, forType: .tiff)
        item.setString("file:///tmp/promised.png", forType: promisedURLType)
        XCTAssertTrue(pasteboard.writeObjects([item]))

        let snapshot = ClipboardPasteboardSnapshot(from: pasteboard)
        XCTAssertTrue(snapshot.wasTruncated)
        XCTAssertEqual(snapshot.skippedTypeCount, 2)
        XCTAssertEqual(snapshot.itemCount, 1)
        // Only the string + PNG bytes should be stored; the 1024-byte TIFF and promised URL were skipped.
        XCTAssertEqual(snapshot.totalBytes, "screenshot caption".utf8.count + pngPayload.count)

        pasteboard.clearContents()
        pasteboard.setString("dictated text", forType: .string)
        XCTAssertTrue(snapshot.restore(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "screenshot caption")
        XCTAssertEqual(pasteboard.data(forType: .png), pngPayload)
        XCTAssertNotEqual(pasteboard.data(forType: .tiff), tiffPayload)
        XCTAssertNil(pasteboard.string(forType: promisedURLType))
    }

    func testClipboardSnapshotEnforcesPerTypeAndTotalByteBudgetsWhilePreservingPriorityTypes() {
        let pasteboard = makePasteboard()
        let heavyCustomType = NSPasteboard.PasteboardType("com.example.heavy-blob")
        let item = NSPasteboardItem()
        // Add heavy type BEFORE string/html to verify priority ordering preserves text representations.
        item.setData(Data(repeating: 0x7F, count: 4096), forType: heavyCustomType)
        item.setString("preserved text", forType: .string)
        item.setString("<b>preserved</b>", forType: .html)
        XCTAssertTrue(pasteboard.writeObjects([item]))

        let snapshot = ClipboardPasteboardSnapshot(
            from: pasteboard,
            maxBytesPerType: 1024,
            maxTotalBytes: 2048
        )
        XCTAssertTrue(snapshot.wasTruncated)
        XCTAssertEqual(snapshot.skippedTypeCount, 1)
        XCTAssertLessThanOrEqual(snapshot.totalBytes, 2048)

        pasteboard.clearContents()
        XCTAssertTrue(snapshot.restore(to: pasteboard))
        XCTAssertEqual(pasteboard.string(forType: .string), "preserved text")
        XCTAssertEqual(pasteboard.string(forType: .html), "<b>preserved</b>")
        XCTAssertNil(pasteboard.data(forType: heavyCustomType))
    }

    func testClipboardSnapshotEnforcesTotalByteBudgetAcrossItems() {
        let pasteboard = makePasteboard()
        let item1 = NSPasteboardItem()
        item1.setData(Data(repeating: 0x01, count: 600), forType: NSPasteboard.PasteboardType("com.example.chunk1"))
        let item2 = NSPasteboardItem()
        item2.setData(Data(repeating: 0x02, count: 600), forType: NSPasteboard.PasteboardType("com.example.chunk2"))
        XCTAssertTrue(pasteboard.writeObjects([item1, item2]))

        let snapshot = ClipboardPasteboardSnapshot(
            from: pasteboard,
            maxBytesPerType: 800,
            maxTotalBytes: 1000
        )
        XCTAssertTrue(snapshot.wasTruncated)
        XCTAssertEqual(snapshot.itemCount, 1)
        XCTAssertEqual(snapshot.totalBytes, 600)
    }

    // MARK: - 2. AX Focus Check, Direct AX Insertion & PasteHelper Timing

    @MainActor
    func testPasteHelperTimingConstantsAndDirectAXCandidateRoles() {
        XCTAssertEqual(PasteHelper.pasteKeyDelay, 0.01, accuracy: 0.0001)
        XCTAssertEqual(PasteHelper.earlyRestoreCheckDelay, 0.20, accuracy: 0.0001)
        XCTAssertLessThan(PasteHelper.restoreDelay, 0.75)

        XCTAssertTrue(PasteHelper.isDirectAXInsertCandidate(role: "AXTextArea", subrole: "unknown"))
        XCTAssertTrue(PasteHelper.isDirectAXInsertCandidate(role: "AXTextField", subrole: "AXSearchField"))
        XCTAssertTrue(PasteHelper.isDirectAXInsertCandidate(role: "AXComboBox", subrole: "unknown"))
        XCTAssertFalse(PasteHelper.isDirectAXInsertCandidate(role: "AXTextField", subrole: "AXSecureTextField"))
        XCTAssertFalse(PasteHelper.isDirectAXInsertCandidate(role: "AXWebArea", subrole: "unknown"))
        XCTAssertFalse(PasteHelper.isDirectAXInsertCandidate(role: "AXGroup", subrole: "unknown"))
        XCTAssertFalse(PasteHelper.isDirectAXInsertCandidate(role: "AXButton", subrole: "unknown"))
    }

    @MainActor
    func testVerifyDirectAXInsertionLogic() {
        // Normal insert at cursor.
        XCTAssertTrue(
            PasteHelper.verifyDirectAXInsertion(
                insertedUTF16Length: 5,
                before: AXTextMetrics(characterCount: 10, selectedRange: AXTextRange(location: 10, length: 0)),
                after: AXTextMetrics(characterCount: 15, selectedRange: AXTextRange(location: 15, length: 0))
            )
        )

        // Replace selection with different length.
        XCTAssertTrue(
            PasteHelper.verifyDirectAXInsertion(
                insertedUTF16Length: 2,
                before: AXTextMetrics(characterCount: 10, selectedRange: AXTextRange(location: 2, length: 4)),
                after: AXTextMetrics(characterCount: 8, selectedRange: AXTextRange(location: 4, length: 0))
            )
        )

        // Replace selection with exact same length (char count unchanged, range collapsed/moved).
        XCTAssertTrue(
            PasteHelper.verifyDirectAXInsertion(
                insertedUTF16Length: 4,
                before: AXTextMetrics(characterCount: 10, selectedRange: AXTextRange(location: 2, length: 4)),
                after: AXTextMetrics(characterCount: 10, selectedRange: AXTextRange(location: 6, length: 0))
            )
        )

        // Silent no-op from Electron/unsupported control: MUST return false to trigger Cmd+V fallback.
        XCTAssertFalse(
            PasteHelper.verifyDirectAXInsertion(
                insertedUTF16Length: 4,
                before: AXTextMetrics(characterCount: 10, selectedRange: AXTextRange(location: 2, length: 4)),
                after: AXTextMetrics(characterCount: 10, selectedRange: AXTextRange(location: 2, length: 4))
            )
        )

        // Range-only verification (no characterCount reported).
        XCTAssertTrue(
            PasteHelper.verifyDirectAXInsertion(
                insertedUTF16Length: 3,
                before: AXTextMetrics(characterCount: nil, selectedRange: AXTextRange(location: 5, length: 0)),
                after: AXTextMetrics(characterCount: nil, selectedRange: AXTextRange(location: 8, length: 0))
            )
        )
        XCTAssertFalse(
            PasteHelper.verifyDirectAXInsertion(
                insertedUTF16Length: 3,
                before: AXTextMetrics(characterCount: nil, selectedRange: AXTextRange(location: 5, length: 0)),
                after: AXTextMetrics(characterCount: nil, selectedRange: AXTextRange(location: 5, length: 0))
            )
        )
    }

    func testTextInsertionFailureCheckMetricsDidChange() {
        let before = AXTextMetrics(characterCount: 20, selectedRange: AXTextRange(location: 5, length: 3))
        XCTAssertEqual(
            TextInsertionFailureCheck.metricsDidChange(
                before: before,
                after: AXTextMetrics(characterCount: 25, selectedRange: AXTextRange(location: 13, length: 0))
            ),
            true
        )
        XCTAssertEqual(
            TextInsertionFailureCheck.metricsDidChange(
                before: before,
                after: AXTextMetrics(characterCount: 20, selectedRange: AXTextRange(location: 8, length: 0))
            ),
            true
        )
        XCTAssertEqual(
            TextInsertionFailureCheck.metricsDidChange(before: before, after: before),
            false
        )
        XCTAssertNil(
            TextInsertionFailureCheck.metricsDidChange(
                before: AXTextMetrics(characterCount: nil, selectedRange: nil),
                after: AXTextMetrics(characterCount: nil, selectedRange: nil)
            )
        )
    }

    func testEditableTargetTraceMetadataTracksLightweightCharCountWithoutFullValue() {
        let element = AXUIElementCreateSystemWide()
        let target = TextInputFocusCheck.EditableTarget(
            pid: getpid(),
            element: element,
            previousValue: nil,
            role: "AXTextArea",
            subrole: "unknown",
            previousCharacterCount: 120_000,
            previousSelectedRange: AXTextRange(location: 42, length: 0)
        )
        let metadata = TextInputFocusCheck.Result.textInput(target).traceMetadata
        XCTAssertEqual(metadata["result"], "text_input")
        XCTAssertEqual(metadata["role"], "AXTextArea")
        XCTAssertEqual(metadata["has_text_value"], "false")
        XCTAssertEqual(metadata["has_char_count"], "true")
    }

    // MARK: - 3. PromptEnvironmentContext Time Formatting Parity

    func testPromptEnvironmentContextTimeFormattingMatchesDateFormatterAcrossTimeZones() throws {
        let timeZones = [
            try XCTUnwrap(TimeZone(identifier: "UTC")),
            try XCTUnwrap(TimeZone(identifier: "Asia/Shanghai")),
            try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        ]
        // 7 consecutive days covering Sunday..Saturday plus a leap day.
        let baseTimestamp: TimeInterval = 1_767_225_600 // 2026-01-01 00:00:00 UTC
        let sampleDates = (0..<7).map { Date(timeIntervalSince1970: baseTimestamp + Double($0) * 86_400 + 3_780) }
            + [Date(timeIntervalSince1970: 1_709_251_140)] // 2024-02-29 23:59:00 UTC

        for timeZone in timeZones {
            let dateFormatter = DateFormatter()
            dateFormatter.locale = Locale(identifier: "en_US_POSIX")
            dateFormatter.timeZone = timeZone
            dateFormatter.dateFormat = "yyyy-MM-dd HH:mm"

            let weekdayFormatter = DateFormatter()
            weekdayFormatter.locale = Locale(identifier: "en_US_POSIX")
            weekdayFormatter.timeZone = timeZone
            weekdayFormatter.dateFormat = "EEEE"

            for date in sampleDates {
                let actual = PromptEnvironmentContext.formatCurrentTimeLines(for: date, timeZone: timeZone)
                let expected = [
                    "current_time: \(dateFormatter.string(from: date))",
                    "weekday: \(weekdayFormatter.string(from: date))",
                    "timezone: \(timeZone.identifier)"
                ]
                XCTAssertEqual(actual, expected)
            }
        }
    }

    // MARK: - 4. SelectedTextReader Fast Guards & Async API

    @MainActor
    func testSelectedTextReaderNonSelectableRolesAndNilSnapshot() async {
        XCTAssertTrue(SelectedTextReader.isNonSelectableRole("AXButton"))
        XCTAssertTrue(SelectedTextReader.isNonSelectableRole("AXCheckBox"))
        XCTAssertTrue(SelectedTextReader.isNonSelectableRole("AXMenuItem"))
        XCTAssertTrue(SelectedTextReader.isNonSelectableRole("AXSlider"))
        XCTAssertTrue(SelectedTextReader.isNonSelectableRole("AXImage"))

        XCTAssertFalse(SelectedTextReader.isNonSelectableRole("AXTextArea"))
        XCTAssertFalse(SelectedTextReader.isNonSelectableRole("AXTextField"))
        XCTAssertFalse(SelectedTextReader.isNonSelectableRole("AXWebArea"))
        XCTAssertFalse(SelectedTextReader.isNonSelectableRole("AXGroup"))
        XCTAssertFalse(SelectedTextReader.isNonSelectableRole("AXStaticText"))

        XCTAssertEqual(SelectedTextReader.currentSelection(from: nil), .none)
        let asyncResult = await SelectedTextReader.currentSelectionAsync(from: nil)
        XCTAssertEqual(asyncResult, .none)
    }

    // MARK: - 5. Non-Blocking Async RecentAudioRecorder

    func testRecentAudioRecorderBuffersAndWritesValidWAVAsynchronously() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let recorder = try XCTUnwrap(RecentAudioRecorder.start(in: tempDir))
        // Append 40 chunks of 1000 bytes (40,000 bytes > 16 KB flush threshold, plus trailing partial buffer).
        var expectedPayload = Data()
        for chunkIndex in 0..<40 {
            let chunk = Data(repeating: UInt8(chunkIndex & 0xFF), count: 1000)
            expectedPayload.append(chunk)
            recorder.append(chunk)
        }

        let returnedURL = try XCTUnwrap(recorder.finish())
        // Repeated finish must return nil and be a no-op.
        XCTAssertNil(recorder.finish())
        // Appends after finish must be ignored.
        recorder.append(Data(repeating: 0xEE, count: 512))

        RecentAudioRecorder.flushIOForTesting()

        let fileData = try Data(contentsOf: returnedURL)
        XCTAssertEqual(fileData.count, 44 + expectedPayload.count)
        XCTAssertEqual(String(data: fileData.subdata(in: 0..<4), encoding: .ascii), "RIFF")
        XCTAssertEqual(readUInt32LE(fileData, offset: 4), UInt32(36 + expectedPayload.count))
        XCTAssertEqual(String(data: fileData.subdata(in: 8..<12), encoding: .ascii), "WAVE")
        XCTAssertEqual(String(data: fileData.subdata(in: 36..<40), encoding: .ascii), "data")
        XCTAssertEqual(readUInt32LE(fileData, offset: 40), UInt32(expectedPayload.count))
        XCTAssertEqual(fileData.subdata(in: 44..<fileData.count), expectedPayload)
    }

    func testRecentAudioRecorderDiscardsEmptyRecording() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let recorder = try XCTUnwrap(RecentAudioRecorder.start(in: tempDir))
        XCTAssertNil(recorder.finish())
        RecentAudioRecorder.flushIOForTesting()

        let contents = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
        XCTAssertTrue(contents.isEmpty)
    }

    func testRecentAudioRecorderPrunesOldRecordingsKeepingNewest() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let now = Date()
        for index in 0..<14 {
            let url = tempDir.appendingPathComponent(String(format: "rec-%02d.wav", index))
            try Data([0x00]).write(to: url)
            let modDate = now.addingTimeInterval(Double(index) * 10)
            try FileManager.default.setAttributes([.modificationDate: modDate], ofItemAtPath: url.path)
        }

        RecentAudioRecorder.pruneOldRecordings(in: tempDir, maxCount: 10)

        let remaining = try FileManager.default
            .contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
            .map(\.lastPathComponent)
            .sorted()
        XCTAssertEqual(remaining, (4..<14).map { String(format: "rec-%02d.wav", $0) })
    }

    // MARK: - 6. Async Background TranscriptionTrace

    @MainActor
    func testTranscriptionTracePersistsValidReplayableJSONAsynchronously() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let trace = TranscriptionTrace()
        trace.set("raw_text", "hello world")
        trace.set("corrected_text", "Hello, world.")
        trace.startSpan("paste.enqueue")
        trace.event("recording.completed", metadata: ["source": "unit_test"])
        trace.finishSpan("paste.enqueue", metadata: ["paste_outcome": "enqueued_paste"])
        trace.finish(outcome: "completed", metadata: ["final_chars": "13"], directory: tempDir)

        TraceFileStore.flushForTesting()

        let files = try FileManager.default.contentsOfDirectory(at: tempDir, includingPropertiesForKeys: nil)
        XCTAssertEqual(files.count, 1)
        let traceURL = try XCTUnwrap(files.first)
        let loaded = try TranscriptionTraceSnapshot.load(from: traceURL)
        XCTAssertEqual(loaded.outcome, "completed")
        XCTAssertEqual(loaded.rawText, "hello world")
        XCTAssertEqual(loaded.correctedText, "Hello, world.")
    }

    // MARK: - 7. Zero-Overhead AppLogWriter & TranscriptHistoryStore & Login Observation

    func testAppLogWriterTracksSizeAndRotatesWithoutPerLineStat() throws {
        let tempDir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let logURL = tempDir.appendingPathComponent("douvo.log")
        let writer = AppLogWriter(directoryURL: tempDir, fileURL: logURL, maxFileBytes: 256)

        for index in 0..<20 {
            writer.write(level: "INFO", message: "log entry number \(index) with enough bytes to trigger rotation")
        }
        writer.flush()

        XCTAssertTrue(FileManager.default.fileExists(atPath: logURL.path))
        let rotated1 = tempDir.appendingPathComponent("douvo.1.log")
        XCTAssertTrue(FileManager.default.fileExists(atPath: rotated1.path))
        let currentSize = try FileManager.default.attributesOfItem(atPath: logURL.path)[.size] as? NSNumber
        XCTAssertLessThanOrEqual(currentSize?.uint64Value ?? .max, 256)
    }

    func testTranscriptHistoryStoreRecordAsyncUpdatesImmediatelyAndPersistsAsynchronously() throws {
        let suiteName = "PerfPasteAXIOBenchTests.History.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        var inMemory: [String] = []
        for index in 1...25 {
            inMemory = TranscriptHistoryStore.recordAsync("  entry \(index) \n", into: inMemory, defaults: defaults)
        }
        XCTAssertEqual(inMemory, (6...25).map { "entry \($0)" })

        // Empty text is ignored.
        let unchanged = TranscriptHistoryStore.recordAsync("   \n ", into: inMemory, defaults: defaults)
        XCTAssertEqual(unchanged, inMemory)

        TranscriptHistoryStore.flushForTesting()
        XCTAssertEqual(TranscriptHistoryStore.load(defaults: defaults), inMemory)
    }

    @MainActor
    func testObserveLoginStatusDropInitialSkipsFirstEmission() {
        let appState = AppState.shared
        let original = appState.loginStatus
        defer { appState.loginStatus = original }
        appState.loginStatus = .notLoggedIn

        var received: [LoginStatus] = []
        let cancellable = AppDelegate.observeLoginStatus(appState, dropInitial: true) { status in
            received.append(status)
        }

        XCTAssertEqual(received, [])
        appState.loginStatus = .loggedIn
        XCTAssertEqual(received, [.loggedIn])
        withExtendedLifetime(cancellable) {}
    }

    // MARK: - Helpers

    private func makePasteboard() -> NSPasteboard {
        NSPasteboard(name: NSPasteboard.Name("PerfPasteAXIOBenchTests.\(UUID().uuidString)"))
    }

    private func makeTempDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("DouvoPerfTrack1Tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func readUInt32LE(_ data: Data, offset: Int) -> UInt32 {
        UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }
}
