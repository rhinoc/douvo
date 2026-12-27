import Foundation
import XCTest
@testable import Douvo

final class AndroidASRSessionGateTests: XCTestCase {
    func testDisconnectSignalWaitsUntilConnectionIsReleased() async {
        let signal = AndroidASRDisconnectSignal()
        signal.reset()
        let state = DisconnectWaitState()

        let waiter = Task {
            await signal.wait()
            state.markResumed()
        }

        try? await Task.sleep(for: .milliseconds(10))
        XCTAssertFalse(state.hasResumed)

        signal.complete()
        await waiter.value
        XCTAssertTrue(state.hasResumed)
    }

    func testGateAllowsOnlyOneActiveAndroidSession() async throws {
        let gate = AndroidASRSessionGate()
        let first = try await gate.acquire()

        do {
            _ = try await gate.acquire()
            XCTFail("Expected active session to reject concurrent acquisition")
        } catch {
            let nsError = error as NSError
            XCTAssertEqual(nsError.domain, "Douvo.AndroidASR")
            XCTAssertEqual(nsError.code, AndroidASRSessionGate.busyErrorCode)
        }

        gate.release(first)
        _ = try await gate.acquire()
    }

    func testGateWaitsAsynchronouslyWhilePreviousConnectionIsClosing() async throws {
        let gate = AndroidASRSessionGate()
        let first = try await gate.acquire()
        gate.beginClosing(first)
        let state = DisconnectWaitState()

        let waiter = Task {
            let lease = try await gate.acquire()
            state.markResumed()
            return lease
        }

        try? await Task.sleep(for: .milliseconds(10))
        XCTAssertFalse(state.hasResumed)

        gate.release(first)
        _ = try await waiter.value
        XCTAssertTrue(state.hasResumed)
    }

    func testGateReturnsToBusyStateWhenFallbackReusesLeaseAfterClose() async throws {
        let gate = AndroidASRSessionGate()
        let lease = try await gate.acquire()
        gate.beginClosing(lease)
        gate.resumeAfterClose(lease)

        do {
            _ = try await gate.acquire()
            XCTFail("Expected retained fallback lease to reject another session")
        } catch {
            XCTAssertEqual((error as NSError).code, AndroidASRSessionGate.busyErrorCode)
        }

        gate.release(lease)
    }

    func testCloseAcknowledgementReleasesSlotOnlyAfterAcknowledgement() {
        var coordinator = AndroidASRSocketCloseCoordinator()

        XCTAssertEqual(coordinator.requestClose(hasTask: true), .sendClose)
        XCTAssertFalse(coordinator.slotReleased)
        XCTAssertEqual(coordinator.receiveCloseAcknowledgement(), .releaseSlot)
        XCTAssertTrue(coordinator.closeAcknowledged)
        XCTAssertTrue(coordinator.slotReleased)
        XCTAssertEqual(coordinator.transportDidComplete(), .none)
    }

    func testUnrequestedCloseIsTerminalFailure() {
        var coordinator = AndroidASRSocketCloseCoordinator()

        XCTAssertEqual(coordinator.receiveCloseAcknowledgement(), .unexpectedClose)
        XCTAssertFalse(coordinator.closeRequested)
        XCTAssertTrue(coordinator.slotReleased)
        XCTAssertEqual(coordinator.transportDidComplete(), .none)
    }

    func testCloseTimeoutForcesTransportShutdownBeforeSlotRelease() {
        var coordinator = AndroidASRSocketCloseCoordinator()

        XCTAssertEqual(coordinator.requestClose(hasTask: true), .sendClose)
        XCTAssertEqual(coordinator.closeAcknowledgementDidTimeOut(), .forceTransportShutdown)
        XCTAssertFalse(coordinator.slotReleased)
        XCTAssertEqual(coordinator.transportDidComplete(), .releaseSlot)
        XCTAssertTrue(coordinator.slotReleased)
    }

    func testTransportCompletionBeforeCloseAcknowledgementDoesNotReleaseSlot() {
        var coordinator = AndroidASRSocketCloseCoordinator()

        XCTAssertEqual(coordinator.requestClose(hasTask: true), .sendClose)
        XCTAssertEqual(coordinator.transportDidComplete(), .none)
        XCTAssertFalse(coordinator.slotReleased)
        XCTAssertEqual(coordinator.receiveCloseAcknowledgement(), .releaseSlot)
    }

    func testUnrequestedTransportCompletionIsTerminalFailure() {
        var coordinator = AndroidASRSocketCloseCoordinator()

        XCTAssertEqual(coordinator.transportDidComplete(), .unexpectedClose)
        XCTAssertFalse(coordinator.closeRequested)
        XCTAssertTrue(coordinator.slotReleased)
    }

    func testCloseWithoutTaskReleasesSlotImmediately() {
        var coordinator = AndroidASRSocketCloseCoordinator()

        XCTAssertEqual(coordinator.requestClose(hasTask: false), .releaseSlot)
        XCTAssertTrue(coordinator.slotReleased)
    }

    func testQuotaFallbackStartsOnlyAfterAcknowledgedClose() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: "RTIHIRzbwS")

        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.concurrencyQuotaStatusCode,
                message: "concurrency quota exceeded",
                sessionIsConnecting: true
            ),
            .closeThenRetry
        )
        XCTAssertTrue(coordinator.isRetryPending)
        XCTAssertFalse(coordinator.fallbackUsed)
        XCTAssertEqual(
            coordinator.transportDidRelease(closeAcknowledged: true),
            AndroidASRAppKeyFallbackCoordinator.fallbackAppKey
        )
        XCTAssertFalse(coordinator.isRetryPending)
        XCTAssertTrue(coordinator.fallbackUsed)
        XCTAssertEqual(coordinator.attempt, .fallback)
    }

    func testSessionAuthMissingIdentityTriggersAppKeyFallback() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: "RTIHIRzbwS")

        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.sessionAuthMissingIdentityStatusCode,
                message: "session auth, userID or appID is empty",
                sessionIsConnecting: true
            ),
            .closeThenRetry
        )
        XCTAssertEqual(
            coordinator.transportDidRelease(closeAcknowledged: true),
            AndroidASRAppKeyFallbackCoordinator.fallbackAppKey
        )
        XCTAssertTrue(coordinator.fallbackUsed)
    }

    func testQuotaFallbackDoesNotStartWithoutCloseAcknowledgement() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: "RTIHIRzbwS")
        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.concurrencyQuotaStatusCode,
                message: "concurrency quota exceeded",
                sessionIsConnecting: true
            ),
            .closeThenRetry
        )

        XCTAssertNil(coordinator.transportDidRelease(closeAcknowledged: false))
        XCTAssertFalse(coordinator.fallbackUsed)
    }

    func testQuotaFallbackRunsAtMostOnce() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: "RTIHIRzbwS")
        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.concurrencyQuotaStatusCode,
                message: "concurrency quota exceeded",
                sessionIsConnecting: true
            ),
            .closeThenRetry
        )
        _ = coordinator.transportDidRelease(closeAcknowledged: true)

        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.concurrencyQuotaStatusCode,
                message: "concurrency quota exceeded",
                sessionIsConnecting: true
            ),
            .reportFailure
        )
        XCTAssertNil(coordinator.transportDidRelease(closeAcknowledged: true))
    }

    func testQuotaFallbackSkipsWhenPrimaryAlreadyUsesFallbackKey() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: AndroidASRAppKeyFallbackCoordinator.fallbackAppKey)

        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.concurrencyQuotaStatusCode,
                message: "concurrency quota exceeded",
                sessionIsConnecting: true
            ),
            .reportFailure
        )
    }

    func testQuotaFallbackDoesNotRunAfterSessionHasOpened() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: "RTIHIRzbwS")

        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.concurrencyQuotaStatusCode,
                message: "concurrency quota exceeded",
                sessionIsConnecting: false
            ),
            .reportFailure
        )
    }

    func testNonQuotaServerErrorDoesNotTriggerFallback() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: "RTIHIRzbwS")

        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: 40_000_000,
                message: "no access right",
                sessionIsConnecting: true
            ),
            .reportFailure
        )
    }

    func testQuotaFallbackCanBeCancelledWhileSocketIsClosing() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: "RTIHIRzbwS")
        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.concurrencyQuotaStatusCode,
                message: "concurrency quota exceeded",
                sessionIsConnecting: true
            ),
            .closeThenRetry
        )

        coordinator.cancel()

        XCTAssertFalse(coordinator.isRetryPending)
        XCTAssertNil(coordinator.transportDidRelease(closeAcknowledged: true))
        XCTAssertFalse(coordinator.canStartFallback)
    }

    func testFallbackRetryRemainsPendingWhileOldSocketCloses() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: "RTIHIRzbwS")

        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.concurrencyQuotaStatusCode,
                message: "concurrency quota exceeded",
                sessionIsConnecting: true
            ),
            .closeThenRetry
        )

        XCTAssertTrue(coordinator.isRetryPending)
    }

    func testLateCloseTimeoutDoesNothingAfterAcknowledgement() {
        var coordinator = AndroidASRSocketCloseCoordinator()

        XCTAssertEqual(coordinator.requestClose(hasTask: true), .sendClose)
        XCTAssertEqual(coordinator.receiveCloseAcknowledgement(), .releaseSlot)

        XCTAssertEqual(coordinator.closeAcknowledgementDidTimeOut(), .none)
    }

    func testGracefulShutdownFinishesActiveSessionBeforeDisconnecting() {
        var coordinator = AndroidASRShutdownCoordinator()

        XCTAssertEqual(
            coordinator.requestGracefulShutdown(sessionIsActive: true),
            .finishSession
        )
        XCTAssertTrue(coordinator.isAwaitingSessionFinish)
        XCTAssertEqual(
            coordinator.requestGracefulShutdown(sessionIsActive: true),
            .none
        )
        XCTAssertEqual(coordinator.sessionDidFinish(), .disconnect)
        XCTAssertFalse(coordinator.isAwaitingSessionFinish)
    }

    func testGracefulShutdownFallsBackToDisconnectWhenSessionIsInactive() {
        var coordinator = AndroidASRShutdownCoordinator()

        XCTAssertEqual(
            coordinator.requestGracefulShutdown(sessionIsActive: false),
            .disconnect
        )
        XCTAssertFalse(coordinator.isAwaitingSessionFinish)
    }

    func testGracefulShutdownTimeoutAllowsDisconnect() {
        var coordinator = AndroidASRShutdownCoordinator()

        XCTAssertEqual(
            coordinator.requestGracefulShutdown(sessionIsActive: true),
            .finishSession
        )
        XCTAssertEqual(coordinator.gracefulShutdownDidTimeOut(), .disconnect)
        XCTAssertFalse(coordinator.isAwaitingSessionFinish)
    }

    func testDroppedClientDuringDisconnectRetainsSelfUntilCloseAckAndReleasesGateLease() async throws {
        let gate = AndroidASRSessionGate()
        let sharedSession = SharedWebSocketSession(configuration: .ephemeral)
        defer { sharedSession.invalidateForTesting() }

        let socket = sharedSession.urlSession.webSocketTask(
            with: URL(string: "wss://example.invalid/ws")!
        )
        let firstLease = try await gate.acquire()
        weak var weakClient: DoubaoAndroidASRClient?

        do {
            let client = DoubaoAndroidASRClient(
                sessionGate: gate,
                webSocketSession: sharedSession
            )
            weakClient = client
            client.installActiveSessionForTesting(lease: firstLease, socket: socket, open: true)
            client.disconnect()
        }

        // Client must stay alive after caller drops its reference so SharedWebSocketSession's
        // weak delegate can still receive didCloseWith and release the gate lease.
        XCTAssertNotNil(weakClient)

        let nextLeaseTask = Task {
            try await gate.acquire()
        }
        try? await Task.sleep(for: .milliseconds(10))

        sharedSession.urlSession(
            sharedSession.urlSession,
            webSocketTask: socket,
            didCloseWith: .normalClosure,
            reason: nil
        )

        let secondLease = try await nextLeaseTask.value
        XCTAssertNotEqual(secondLease, firstLease)
        gate.release(secondLease)

        // Once the lease is released, activeLifecycleSelf must clear so there is no retain cycle.
        XCTAssertNil(weakClient)
    }

    func testFinishSessionThenDisconnectMarksGateClosingSoNextAcquireWaitsInsteadOfThrowingBusy() async throws {
        let gate = AndroidASRSessionGate()
        let sharedSession = SharedWebSocketSession(configuration: .ephemeral)
        defer { sharedSession.invalidateForTesting() }

        let socket = sharedSession.urlSession.webSocketTask(
            with: URL(string: "wss://example.invalid/ws")!
        )
        let firstLease = try await gate.acquire()
        weak var weakClient: DoubaoAndroidASRClient?

        do {
            let client = DoubaoAndroidASRClient(
                sessionGate: gate,
                webSocketSession: sharedSession
            )
            weakClient = client
            client.installActiveSessionForTesting(lease: firstLease, socket: socket, open: true)
            client.finishSessionThenDisconnect()
        }

        XCTAssertNotNil(weakClient)

        let nextLeaseTask = Task {
            try await gate.acquire()
        }
        try? await Task.sleep(for: .milliseconds(15))

        // Simulate SessionFinished -> disconnect() -> Close ACK while caller has already moved on.
        weakClient?.disconnect()
        sharedSession.urlSession(
            sharedSession.urlSession,
            webSocketTask: socket,
            didCloseWith: .normalClosure,
            reason: nil
        )

        let secondLease = try await nextLeaseTask.value
        XCTAssertNotEqual(secondLease, firstLease)
        gate.release(secondLease)
        XCTAssertNil(weakClient)
    }

    func testServiceDiscoveryFailureAfterSessionOpenTriggersFallbackBeforeFirstResult() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: "RTIHIRzbwS")

        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.serviceDiscoveryFailureStatusCode,
                message: "read backend response: rpc error: code = 2 desc = service discovery failure",
                sessionIsConnecting: false,
                hasReceivedRecognitionResult: false
            ),
            .closeThenRetry
        )
        XCTAssertEqual(
            coordinator.transportDidRelease(closeAcknowledged: true),
            AndroidASRAppKeyFallbackCoordinator.fallbackAppKey
        )
        XCTAssertTrue(coordinator.fallbackUsed)
        XCTAssertEqual(coordinator.attempt, .fallback)
    }

    func testServiceDiscoveryFailureDoesNotRetryAfterRecognitionResultArrived() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: "RTIHIRzbwS")

        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.serviceDiscoveryFailureStatusCode,
                message: "read backend response: rpc error: code = 2 desc = service discovery failure",
                sessionIsConnecting: false,
                hasReceivedRecognitionResult: true
            ),
            .reportFailure
        )
    }

    func testServiceDiscoveryFailureAllowsSingleReconnectEvenWhenAlreadyOnFallbackKey() {
        var coordinator = AndroidASRAppKeyFallbackCoordinator()
        coordinator.reset(primaryAppKey: AndroidASRAppKeyFallbackCoordinator.fallbackAppKey)

        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.serviceDiscoveryFailureStatusCode,
                message: "read backend response: rpc error: code = 2 desc = service discovery failure",
                sessionIsConnecting: false,
                hasReceivedRecognitionResult: false
            ),
            .closeThenRetry
        )
        XCTAssertEqual(
            coordinator.transportDidRelease(closeAcknowledged: true),
            AndroidASRAppKeyFallbackCoordinator.fallbackAppKey
        )
        XCTAssertEqual(
            coordinator.receiveServerError(
                statusCode: AndroidASRErrorClassifier.serviceDiscoveryFailureStatusCode,
                message: "read backend response: rpc error: code = 2 desc = service discovery failure",
                sessionIsConnecting: false,
                hasReceivedRecognitionResult: false
            ),
            .reportFailure
        )
    }

    func testPostOpenServiceDiscoveryFallbackPreservesSentAndInFlightAudioInOrder() async throws {
        let gate = AndroidASRSessionGate()
        let sharedSession = SharedWebSocketSession(configuration: .ephemeral)
        defer { sharedSession.invalidateForTesting() }

        let socket = sharedSession.urlSession.webSocketTask(
            with: URL(string: "wss://example.invalid/ws")!
        )
        let lease = try await gate.acquire()
        let credentials = DoubaoAndroidCredentials(
            deviceId: "1234567890123456",
            installId: "1234567890123456",
            cdid: "00000000-0000-0000-0000-000000000001",
            openudid: "1234567890abcdef",
            clientudid: "00000000-0000-0000-0000-000000000002",
            token: "RTIHIRzbwS"
        )

        let client = DoubaoAndroidASRClient(
            sessionGate: gate,
            webSocketSession: sharedSession
        )
        var reportedErrors: [Error?] = []
        var openCount = 0
        client.onError = { reportedErrors.append($0) }
        client.onOpen = { openCount += 1 }
        client.installActiveSessionForTesting(
            lease: lease,
            socket: socket,
            open: true,
            credentials: credentials
        )

        let frame1 = Data([0x01, 0x02])
        let frame2 = Data([0x03, 0x04])
        let frame3 = Data([0x05, 0x06])
        client.sendAudio(frame1)
        client.sendAudio(frame2)

        client.handleResponseForTesting(
            AndroidASRResponse(
                type: .error(
                    "read backend response: rpc error: code = 2 desc = service discovery failure",
                    AndroidASRErrorClassifier.serviceDiscoveryFailureStatusCode,
                    ["android_response_message_type": "SessionFailed"]
                )
            )
        )

        // Frame arriving while the failed primary socket is closing must append after replayed frames.
        client.sendAudio(frame3)

        XCTAssertTrue(reportedErrors.isEmpty)
        XCTAssertEqual(client.pendingAudioForTesting, [frame1, frame2, frame3])

        // Clean up and release gate lease without hitting the network.
        client.disconnect()
        sharedSession.urlSession(
            sharedSession.urlSession,
            webSocketTask: socket,
            didCloseWith: .normalClosure,
            reason: nil
        )
        await client.waitUntilDisconnected()
        XCTAssertEqual(openCount, 0)
        let nextLease = try await gate.acquire()
        gate.release(nextLease)
    }

    func testCancelDuringPreConnectBufferingPreventsZombieConnectionAndLeavesGateFree() async throws {
        let gate = AndroidASRSessionGate()
        let sharedSession = SharedWebSocketSession(configuration: .ephemeral)
        defer { sharedSession.invalidateForTesting() }

        let client = DoubaoAndroidASRClient(
            sessionGate: gate,
            webSocketSession: sharedSession
        )
        client.prepareForConnect()
        client.finishSessionThenDisconnect()

        let credentials = DoubaoAndroidCredentials(
            deviceId: "1234567890123456",
            installId: "1234567890123456",
            cdid: "00000000-0000-0000-0000-000000000001",
            openudid: "1234567890abcdef",
            clientudid: "00000000-0000-0000-0000-000000000002",
            token: "testtoken1"
        )

        do {
            try await client.connect(credentials: credentials)
            XCTFail("Expected cancelled pre-connect client to reject connect()")
        } catch is CancellationError {
            // Expected
        }

        let lease = try await gate.acquire()
        gate.release(lease)
    }
}

private final class DisconnectWaitState: @unchecked Sendable {
    private let lock = NSLock()
    private var resumed = false

    var hasResumed: Bool {
        lock.lock()
        defer { lock.unlock() }
        return resumed
    }

    func markResumed() {
        lock.lock()
        resumed = true
        lock.unlock()
    }
}
