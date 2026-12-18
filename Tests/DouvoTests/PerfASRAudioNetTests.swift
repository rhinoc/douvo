import CommonCrypto
import CoreGraphics
import Foundation
import Security
import XCTest
@testable import Douvo

final class PerfASRAudioNetTests: XCTestCase {
    // MARK: - 1. HotkeyManager Non-Blocking CGEventTap Dispatch

    func testHotkeyEventDispatchesAsynchronouslyWithoutBlockingEventTap() throws {
        let holdKey = HotkeyShortcut.regularShortcut(for: 96) // F5
        let manager = HotkeyManager(
            toggleShortcut: nil,
            holdShortcut: holdKey,
            translationShortcut: nil,
            persistShortcuts: false
        )

        let received = expectation(description: "Hold recording started dispatched asynchronously")
        let syncFlag = AtomicBoolBox()
        var receivedEvent: HotkeyManager.HotkeyEvent?
        manager.onHotkeyEvent = { event in
            syncFlag.setTrue()
            receivedEvent = event
            received.fulfill()
        }

        let keyDown = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 96, keyDown: true))
        let result = manager.handleEvent(type: .keyDown, event: keyDown)

        // Event is consumed, AND callback must NOT have executed synchronously inside the tap.
        XCTAssertNil(result)
        XCTAssertFalse(syncFlag.value, "Hotkey callback must never run synchronously inside CGEventTap callback")

        wait(for: [received], timeout: 1.0)
        XCTAssertEqual(receivedEvent, .holdRecordingStarted)
    }

    func testHotkeyEscapeCancelDispatchesOnceAndConsumesAutorepeat() throws {
        let manager = HotkeyManager(
            toggleShortcut: nil,
            holdShortcut: nil,
            translationShortcut: nil,
            persistShortcuts: false
        )
        manager.setEscapeHandlingEnabled(true)

        let received = expectation(description: "Escape cancel dispatched")
        let countBox = AtomicIntBox()
        manager.onHotkeyEvent = { event in
            if event == .cancel {
                if countBox.incrementAndGet() == 1 {
                    received.fulfill()
                }
            }
        }

        let escDown = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        XCTAssertNil(manager.handleEvent(type: .keyDown, event: escDown))

        let escRepeat = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 53, keyDown: true))
        escRepeat.setIntegerValueField(.keyboardEventAutorepeat, value: 1)
        XCTAssertNil(manager.handleEvent(type: .keyDown, event: escRepeat))

        wait(for: [received], timeout: 1.0)
        // Drain main queue to verify autorepeat did not enqueue a second cancel.
        let drained = expectation(description: "Main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 1.0)
        XCTAssertEqual(countBox.value, 1)
    }

    func testHotkeyToggleModifierSuppressedWhenOtherKeyPressed() throws {
        let manager = HotkeyManager(
            toggleShortcut: .defaultShortcut, // Right Option (keyCode 61)
            holdShortcut: nil,
            translationShortcut: nil,
            persistShortcuts: false
        )

        let fired = AtomicBoolBox()
        manager.onHotkeyEvent = { _ in fired.setTrue() }

        let modDown = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 61, keyDown: true))
        modDown.type = .flagsChanged
        modDown.flags = .maskAlternate
        XCTAssertNil(manager.handleEvent(type: .flagsChanged, event: modDown))

        let otherKey = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true))
        _ = manager.handleEvent(type: .keyDown, event: otherKey)

        let modUp = try XCTUnwrap(CGEvent(keyboardEventSource: nil, virtualKey: 61, keyDown: false))
        modUp.type = .flagsChanged
        modUp.flags = []
        XCTAssertNil(manager.handleEvent(type: .flagsChanged, event: modUp))

        let drained = expectation(description: "Main queue drained")
        DispatchQueue.main.async { drained.fulfill() }
        wait(for: [drained], timeout: 1.0)
        XCTAssertFalse(fired.value)
    }

    // MARK: - 2. Audio Hot Path (In-Place Conditioner, Fused RMS+Bands, Cursor Buffers, Opus Reuse)

    func testAudioInputConditionerInPlaceMatchesAllocatingProcess() {
        var reference = AudioInputConditioner()
        var inPlace = AudioInputConditioner()

        var samples: [Float] = (0..<512).map { index in
            if index == 17 { return .nan }
            if index == 42 { return .infinity }
            return 0.25 + sinf(Float(index) * 0.15) * 0.9
        }
        let expected = reference.process(samples)
        inPlace.processInPlace(&samples)

        XCTAssertEqual(samples, expected)
    }

    func testAudioBandAnalyzerFusedRMSMatchesSeparateCalculation() {
        var analyzerA = AudioBandAnalyzer()
        var analyzerB = AudioBandAnalyzer()
        let samples: [Float] = (0..<512).map { index in
            sinf(Float(index) * 0.08) * 0.3 + sinf(Float(index) * 0.5) * 0.15
        }

        let expectedBands = analyzerA.analyze(samples)
        let expectedRMS = sqrtf(samples.reduce(Float(0)) { $0 + $1 * $1 } / Float(samples.count))
        let fused = samples.withUnsafeBufferPointer { analyzerB.analyzeWithRMS($0) }

        XCTAssertEqual(fused.bands, expectedBands)
        XCTAssertEqual(fused.rms, expectedRMS, accuracy: 1e-6)
    }

    func testFloatSampleCursorBufferConsumesExactFramesAndCompacts() {
        var buffer = FloatSampleCursorBuffer()
        var emittedFrames: [[Float]] = []

        let chunkSize = 512
        let totalChunks = 30 // 15,360 samples = exact 48 frames of 320 samples
        for chunkIndex in 0..<totalChunks {
            let chunk: [Float] = (0..<chunkSize).map { Float(chunkIndex * chunkSize + $0) }
            chunk.withUnsafeBufferPointer { ptr in
                buffer.append(ptr)
            }
            buffer.consumeFrames(ofSize: 320) { frame in
                emittedFrames.append(Array(frame))
            }
        }

        XCTAssertEqual(emittedFrames.count, 48)
        XCTAssertEqual(buffer.count, 0)
        XCTAssertEqual(emittedFrames.first?.first, 0)
        XCTAssertEqual(emittedFrames.first?.last, 319)
        XCTAssertEqual(emittedFrames.last?.first, Float(47 * 320))
        XCTAssertEqual(emittedFrames.last?.last, Float(48 * 320 - 1))
    }

    func testByteCursorBufferPopsExactPacketsAndPadsRemainder() {
        var buffer = ByteCursorBuffer()
        buffer.append(Data([1, 2, 3]))
        buffer.append(Data([4, 5, 6, 7]))
        XCTAssertEqual(buffer.count, 7)

        XCTAssertEqual(buffer.popPacket(byteCount: 4), Data([1, 2, 3, 4]))
        XCTAssertEqual(buffer.count, 3)
        XCTAssertNil(buffer.popPacket(byteCount: 4))
        XCTAssertEqual(buffer.popRemainder(paddedTo: 4), Data([5, 6, 7, 0]))
        XCTAssertTrue(buffer.isEmpty)
        XCTAssertNil(buffer.popRemainder(paddedTo: 4))
    }

    func testOpusPacketEncoderReusesScratchBuffersAcrossFramesAndReset() throws {
        let encoder = try OpusPacketEncoder()
        let frame: [Float] = (0..<OpusPacketEncoder.frameSampleCount).map {
            sinf(Float($0) * 0.25) * 0.4
        }

        let packet1 = try encoder.encode(frame)
        let packet2 = try encoder.encode(frame)
        encoder.reset()
        let packet3 = try frame.withUnsafeBufferPointer { try encoder.encode($0) }

        XCTAssertFalse(packet1.isEmpty)
        XCTAssertFalse(packet2.isEmpty)
        XCTAssertFalse(packet3.isEmpty)
    }

    func testAudioDeviceManagerCacheGenerationIncrementsOnInvalidate() {
        let before = AudioDeviceManager.cacheGeneration
        AudioDeviceManager.invalidateCache()
        let after = AudioDeviceManager.cacheGeneration
        XCTAssertNotEqual(before, after)
    }

    // MARK: - 3. TranscriptionSession Direct Metering & Throttler

    func testAudioMeterThrottlerRateLimitsWithoutBlocking() {
        let clock = FakeClockBox(now: 10.0)
        let throttler = AudioMeterThrottler(minInterval: 1.0 / 30.0) { clock.now }

        XCTAssertTrue(throttler.shouldDeliver())
        clock.now = 10.010
        XCTAssertFalse(throttler.shouldDeliver())
        clock.now = 10.034
        XCTAssertTrue(throttler.shouldDeliver())
        throttler.reset()
        XCTAssertTrue(throttler.shouldDeliver())
    }

    func testTranscriptionSessionAcceptsReusableAudioCaptureAndDirectMeterCallback() {
        let capture = AudioCaptureManager()
        let receivedSample = AtomicBox<AudioMeterSample?>(nil)
        let eventReceived = AtomicBoolBox()

        let session = TranscriptionSession(
            selection: ASRProviderSelection([.web]),
            audioCapture: capture,
            onAudioMeter: { sample in
                receivedSample.set(sample)
            },
            onEvent: { event in
                if case .audioLevel = event {
                    eventReceived.setTrue()
                }
            }
        )
        _ = session

        let bands = AudioBandLevels(low: 0.4, mid: 0.6, high: 0.2)
        capture.onAudioMeter?(0.55, bands, -28.0)

        // Direct callback executes immediately on the audio callback thread without an actor hop.
        XCTAssertEqual(receivedSample.get(), AudioMeterSample(level: 0.55, bands: bands, decibels: -28.0))
        XCTAssertFalse(eventReceived.value)
    }

    // MARK: - 4. SharedWebSocketSession Routing & Weak Retention

    func testSharedWebSocketSessionRoutesByTaskIDAndDoesNotRetainDelegate() {
        let sharedSession = SharedWebSocketSession(configuration: .ephemeral)
        defer { sharedSession.invalidateForTesting() }

        let url = URL(string: "wss://example.com/asr")!
        var delegateA: SpyWebSocketDelegate? = SpyWebSocketDelegate()
        let delegateB = SpyWebSocketDelegate()

        let taskA = sharedSession.makeWebSocketTask(with: url, delegate: delegateA!)
        let taskB = sharedSession.makeWebSocketTask(with: url, delegate: delegateB)
        XCTAssertEqual(sharedSession.registeredTaskCount, 2)

        sharedSession.urlSession(sharedSession.urlSession, webSocketTask: taskA, didOpenWithProtocol: "v1")
        XCTAssertEqual(delegateA?.openCount, 1)
        XCTAssertEqual(delegateB.openCount, 0)

        sharedSession.urlSession(sharedSession.urlSession, webSocketTask: taskB, didCloseWith: .normalClosure, reason: nil)
        XCTAssertEqual(delegateA?.closeCount, 0)
        XCTAssertEqual(delegateB.closeCount, 1)

        // Completion auto-unregisters taskB.
        sharedSession.urlSession(sharedSession.urlSession, task: taskB, didCompleteWithError: nil)
        XCTAssertEqual(delegateB.completeCount, 1)
        XCTAssertEqual(sharedSession.registeredTaskCount, 1)

        // Releasing delegateA must deallocate it (weak router retains no client).
        weak let weakA = delegateA
        delegateA = nil
        XCTAssertNil(weakA)
        XCTAssertEqual(sharedSession.registeredTaskCount, 0)
    }

    // MARK: - 5. Doubao Web Clean Close During Finishing Emits onFinish Immediately

    func testDoubaoASRClientCleanCloseDuringFinishingEmitsOnFinishOnce() {
        let client = DoubaoASRClient()
        let finishCount = AtomicIntBox()
        let errorCount = AtomicIntBox()
        client.onFinish = { _ = finishCount.incrementAndGet() }
        client.onError = { _ in _ = errorCount.incrementAndGet() }

        client.setStateForTesting(state: .finishing, finishRequested: true)
        client.handleWebSocketClosed(closeCode: .normalClosure, reason: nil)

        XCTAssertEqual(finishCount.value, 1)
        XCTAssertEqual(errorCount.value, 0)

        // A subsequent receive close error must not double-emit onFinish or emit onError.
        let enotconn = NSError(domain: NSPOSIXErrorDomain, code: 57)
        client.handleReceiveFailure(enotconn)
        XCTAssertEqual(finishCount.value, 1)
        XCTAssertEqual(errorCount.value, 0)
    }

    func testDoubaoASRClientExpectedReceiveCloseDuringFinishingEmitsOnFinish() {
        let client = DoubaoASRClient()
        let finishCount = AtomicIntBox()
        let errorCount = AtomicIntBox()
        client.onFinish = { _ = finishCount.incrementAndGet() }
        client.onError = { _ in _ = errorCount.incrementAndGet() }

        client.setStateForTesting(state: .finishing, finishRequested: true)
        client.handleReceiveFailure(NSError(domain: NSPOSIXErrorDomain, code: 57))

        XCTAssertEqual(finishCount.value, 1)
        XCTAssertEqual(errorCount.value, 0)
    }

    func testDoubaoASRClientCloseWhileOpenDoesNotEmitOnFinish() {
        let client = DoubaoASRClient()
        let finishCount = AtomicIntBox()
        client.onFinish = { _ = finishCount.incrementAndGet() }

        client.setStateForTesting(state: .open, finishRequested: false)
        client.handleWebSocketClosed(closeCode: .normalClosure, reason: nil)

        XCTAssertEqual(finishCount.value, 0)
    }

    // MARK: - 6. AndroidASRSessionGate Continuation Wake, Cancellation & Protobuf

    func testAndroidSessionGateWakesImmediatelyOnRelease() async throws {
        let gate = AndroidASRSessionGate()
        let first = try await gate.acquire()
        gate.beginClosing(first)

        let waiterStarted = expectation(description: "Waiter entered acquire")
        let waiter = Task {
            waiterStarted.fulfill()
            return try await gate.acquire()
        }

        await fulfillment(of: [waiterStarted], timeout: 1.0)
        try await Task.sleep(for: .milliseconds(5))

        let releaseTime = ContinuousClock.now
        gate.release(first)
        let second = try await waiter.value
        let elapsed = releaseTime.duration(to: .now)

        XCTAssertNotEqual(first, second)
        // Old 20ms sleep loop would average ~10–20ms; continuation wake should be near-instant.
        XCTAssertLessThan(elapsed, .milliseconds(15))
        gate.release(second)
    }

    func testAndroidSessionGateCancellationWakesWaiterPromptly() async throws {
        let gate = AndroidASRSessionGate()
        let first = try await gate.acquire()
        gate.beginClosing(first)

        let waiter = Task {
            try await gate.acquire()
        }
        try await Task.sleep(for: .milliseconds(5))
        waiter.cancel()

        do {
            _ = try await waiter.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // Expected
        }

        // Gate remains healthy for subsequent acquisitions after release.
        gate.release(first)
        let next = try await gate.acquire()
        gate.release(next)
    }

    func testAndroidSessionGateResumeAfterCloseRejectsQueuedWaiter() async throws {
        let gate = AndroidASRSessionGate()
        let first = try await gate.acquire()
        gate.beginClosing(first)

        let waiter = Task {
            try await gate.acquire()
        }
        try await Task.sleep(for: .milliseconds(5))
        gate.resumeAfterClose(first)

        do {
            _ = try await waiter.value
            XCTFail("Expected busy error when fallback resumes previous lease")
        } catch {
            XCTAssertEqual((error as NSError).code, AndroidASRSessionGate.busyErrorCode)
        }
        gate.release(first)
    }

    func testAndroidProtobufRequestAndErrorMetadataFormatting() {
        let payload = AndroidASRProtobuf.request(
            appKey: "key123",
            methodName: "TaskRequest",
            payload: #"{"extra":{}}"#,
            audioData: Data([0xAA, 0xBB]),
            requestID: "req-1",
            frameState: 3
        )
        XCTAssertGreaterThan(payload.count, 20)

        // Verify SessionFailed response still formats sorted fields & unknown fields > 63.
        var errorFrame = Data()
        appendProtoString("SessionFailed", fieldNumber: 4, to: &errorFrame)
        appendProtoVarint(40_200_011, fieldNumber: 5, to: &errorFrame)
        appendProtoString("quota", fieldNumber: 6, to: &errorFrame)
        appendProtoVarint(1, fieldNumber: 70, to: &errorFrame)

        let parsed = AndroidASRProtobuf.parseResponse(errorFrame)
        guard case .error(let message, let code, let metadata) = parsed.type else {
            return XCTFail("Expected error response")
        }
        XCTAssertEqual(message, "quota")
        XCTAssertEqual(code, 40_200_011)
        XCTAssertEqual(metadata["android_response_fields"], "4,5,6,70")
        XCTAssertEqual(metadata["android_response_unknown_fields"], "70")
    }

    func testAndroidTranscriptAssemblerSlidingWindowOverlapWithoutCharArrayAllocations() {
        var assembler = AndroidASRTranscriptAssembler()
        let first = ASRRecognitionResult.android(
            text: "今天我们一起测试语音识别",
            kind: "interim",
            segmentCount: 1,
            isFinal: false,
            metadata: [:],
            segments: [
                ASRRecognitionSegment(
                    id: "start:0",
                    text: "今天我们一起测试语音识别",
                    index: 0,
                    startTime: 0,
                    endTime: 2000,
                    isFinal: false
                )
            ]
        )
        _ = assembler.update(with: first)

        let second = ASRRecognitionResult.android(
            text: "测试语音识别的速度优化",
            kind: "final",
            segmentCount: 1,
            isFinal: true,
            metadata: [:],
            segments: [
                ASRRecognitionSegment(
                    id: "start:500",
                    text: "测试语音识别的速度优化",
                    index: 0,
                    startTime: 500,
                    endTime: 3000,
                    isFinal: true
                )
            ]
        )
        let merged = assembler.update(with: second)
        XCTAssertEqual(merged.text, "今天我们一起测试语音识别的速度优化")
    }

    func testPersonalLexiconPrepareForRecordingIsNonBlockingForEmptyAndCachedWords() throws {
        let suiteName = "PerfASRAudioNetTests.Lexicon.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let credentials = DoubaoAndroidCredentials(
            deviceId: "dev-cache-test",
            installId: "inst-1",
            cdid: "cdid-1",
            openudid: "open-1",
            clientudid: "client-1",
            token: "tok-1"
        )

        XCTAssertFalse(
            DoubaoAndroidPersonalLexiconSynchronizer.shared.prepareForRecording(
                vocabulary: "   \n ",
                credentials: credentials,
                defaults: defaults
            )
        )

        DoubaoAndroidPersonalLexicon.markUploaded(
            words: ["Douvo", "SwiftUI"],
            deviceID: credentials.deviceId,
            defaults: defaults
        )
        XCTAssertTrue(
            DoubaoAndroidPersonalLexiconSynchronizer.shared.prepareForRecording(
                vocabulary: "Douvo\nSwiftUI",
                credentials: credentials,
                defaults: defaults
            )
        )
    }

    // MARK: - 7. BageshuoASRParamsStore Memory Cache Invalidation

    func testBageshuoParamsMemoryCacheHitsAndInvalidatesOnStampChangeAndClear() {
        let cache = BageshuoParamsMemoryCache()
        let loadCount = AtomicIntBox()
        let paramsV1 = BageshuoASRParams(
            cookies: ["DICT_UT": "v1"],
            cookieExpiresAt: ["DICT_UT": Date().addingTimeInterval(3600)],
            typelessUser: "user-1"
        )
        let paramsV2 = BageshuoASRParams(
            cookies: ["DICT_UT": "v2"],
            cookieExpiresAt: ["DICT_UT": Date().addingTimeInterval(3600)],
            typelessUser: "user-1"
        )

        let stamp1 = FileContentStamp(exists: true, modificationDate: Date(timeIntervalSince1970: 1000), fileSize: 100)
        let key1 = BageshuoParamsMemoryCache.Key(
            storedFileStamp: stamp1,
            installedStoreStamp: FileContentStamp(exists: false, modificationDate: nil, fileSize: nil),
            binaryCookiesStamp: FileContentStamp(exists: false, modificationDate: nil, fileSize: nil),
            credentialSourceRawValue: "douvo-webview",
            completedInitialImport: true
        )

        let first = cache.load(key: key1) {
            _ = loadCount.incrementAndGet()
            return paramsV1
        }
        let second = cache.load(key: key1) {
            _ = loadCount.incrementAndGet()
            return paramsV2
        }
        XCTAssertEqual(first?.cookies["DICT_UT"], "v1")
        XCTAssertEqual(second?.cookies["DICT_UT"], "v1")
        XCTAssertEqual(loadCount.value, 1)

        // Modified mtime invalidates cache automatically.
        let stamp2 = FileContentStamp(exists: true, modificationDate: Date(timeIntervalSince1970: 2000), fileSize: 102)
        let key2 = BageshuoParamsMemoryCache.Key(
            storedFileStamp: stamp2,
            installedStoreStamp: key1.installedStoreStamp,
            binaryCookiesStamp: key1.binaryCookiesStamp,
            credentialSourceRawValue: key1.credentialSourceRawValue,
            completedInitialImport: key1.completedInitialImport
        )
        let third = cache.load(key: key2) {
            _ = loadCount.incrementAndGet()
            return paramsV2
        }
        XCTAssertEqual(third?.cookies["DICT_UT"], "v2")
        XCTAssertEqual(loadCount.value, 2)

        // Explicit invalidate forces reload even with unchanged key.
        cache.invalidate()
        _ = cache.load(key: key2) {
            _ = loadCount.incrementAndGet()
            return paramsV2
        }
        XCTAssertEqual(loadCount.value, 3)

        // Expired cached cookies are not served stale.
        let futureDate = Date().addingTimeInterval(7200)
        _ = cache.load(key: key2, now: futureDate) {
            _ = loadCount.incrementAndGet()
            return paramsV2
        }
        XCTAssertEqual(loadCount.value, 4)
    }

    // MARK: - 8. Chatterfly SecKey & accs.dat Mtime Cache

    func testChatterflyCryptoCachesSecKeyAcrossEncryptions() throws {
        let key1 = try ChatterflyCrypto.cachedPublicKey(base64: ChatterflyCrypto.asrRSAPublicKeyBase64)
        let key2 = try ChatterflyCrypto.cachedPublicKey(base64: ChatterflyCrypto.asrRSAPublicKeyBase64)
        XCTAssertTrue(CFEqual(key1, key2))
        XCTAssertGreaterThanOrEqual(ChatterflyCrypto.cachedPublicKeyCount, 1)

        let material = try ChatterflyCrypto.encryptASRConfiguration(Data(#"{"ok":true}"#.utf8))
        XCTAssertEqual(material.encryptedKey.count, 512)
    }

    func testChatterflyNativeIdentityCacheCachesByMtimeAndInvalidates() throws {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("douvo-chatterfly-cache-\(UUID().uuidString).dat")
        defer {
            try? FileManager.default.removeItem(at: url)
            ChatterflyNativeIdentityCache.invalidate()
        }

        func writeAccs(token: String, userID: String, mtime: Date) throws {
            let archive = try NSKeyedArchiver.archivedData(
                withRootObject: ["kCurrentUserToken": token, "gYBLoginInfoUserId": userID],
                requiringSecureCoding: false
            )
            let encrypted = try ChatterflyCrypto.aes(
                archive,
                key: Data("vc8v7vghw7v278vn2v8239vh29vh890m".utf8),
                iv: Data("aqkeezgxijvlm2op".utf8),
                operation: CCOperation(kCCEncrypt)
            ).base64EncodedData()
            try encrypted.write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: mtime], ofItemAtPath: url.path)
        }

        ChatterflyNativeIdentityCache.invalidate()
        try writeAccs(token: "tok-1", userID: "uid-1", mtime: Date(timeIntervalSince1970: 1_700_000_000))

        let missBefore = ChatterflyNativeIdentityCache.cacheMissCountForTesting
        XCTAssertEqual(ChatterflyNativeIdentityCache.currentAccessToken(at: url), "tok-1")
        XCTAssertEqual(ChatterflyNativeIdentityCache.currentUserID(at: url), "uid-1")
        // Second call (for userID) hits the same cached entry!
        XCTAssertEqual(ChatterflyNativeIdentityCache.cacheMissCountForTesting, missBefore + 1)

        // Update file with a new mtime -> cache detects change and reloads.
        try writeAccs(token: "tok-2", userID: "uid-2", mtime: Date(timeIntervalSince1970: 1_700_000_100))
        XCTAssertEqual(ChatterflyNativeIdentityCache.currentAccessToken(at: url), "tok-2")
        XCTAssertEqual(ChatterflyNativeIdentityCache.currentUserID(at: url), "uid-2")
        XCTAssertEqual(ChatterflyNativeIdentityCache.cacheMissCountForTesting, missBefore + 2)

        // Explicit invalidate forces reload on next read.
        ChatterflyNativeIdentityCache.invalidate()
        XCTAssertEqual(ChatterflyNativeIdentityCache.currentAccessToken(at: url), "tok-2")
        XCTAssertEqual(ChatterflyNativeIdentityCache.cacheMissCountForTesting, missBefore + 3)
    }

    // MARK: - Helpers

    private func appendProtoString(_ value: String, fieldNumber: Int, to data: inout Data) {
        let bytes = Data(value.utf8)
        appendProtoRawVarint(UInt64(fieldNumber << 3 | 2), to: &data)
        appendProtoRawVarint(UInt64(bytes.count), to: &data)
        data.append(bytes)
    }

    private func appendProtoVarint(_ value: UInt64, fieldNumber: Int, to data: inout Data) {
        appendProtoRawVarint(UInt64(fieldNumber << 3), to: &data)
        appendProtoRawVarint(value, to: &data)
    }

    private func appendProtoRawVarint(_ value: UInt64, to data: inout Data) {
        var value = value
        while value >= 0x80 {
            data.append(UInt8(value & 0x7f) | 0x80)
            value >>= 7
        }
        data.append(UInt8(value))
    }
}

private final class SpyWebSocketDelegate: SharedWebSocketTaskDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var _openCount = 0
    private var _closeCount = 0
    private var _completeCount = 0

    var openCount: Int { lock.withLock { _openCount } }
    var closeCount: Int { lock.withLock { _closeCount } }
    var completeCount: Int { lock.withLock { _completeCount } }

    func sharedWebSocket(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        lock.withLock { _openCount += 1 }
    }

    func sharedWebSocket(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        lock.withLock { _closeCount += 1 }
    }

    func sharedWebSocket(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        lock.withLock { _completeCount += 1 }
    }
}

private final class AtomicBoolBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = false

    var value: Bool { lock.withLock { _value } }

    func setTrue() {
        lock.withLock { _value = true }
    }
}

private final class AtomicIntBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value = 0

    var value: Int { lock.withLock { _value } }

    func incrementAndGet() -> Int {
        lock.withLock {
            _value += 1
            return _value
        }
    }
}

private final class AtomicBox<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: T

    init(_ value: T) {
        self.storage = value
    }

    func get() -> T {
        lock.withLock { storage }
    }

    func set(_ value: T) {
        lock.withLock { storage = value }
    }
}

private final class FakeClockBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: TimeInterval

    init(now: TimeInterval) {
        self._now = now
    }

    var now: TimeInterval {
        get { lock.withLock { _now } }
        set { lock.withLock { _now = newValue } }
    }
}
