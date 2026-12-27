import Foundation

final class AndroidASRDisconnectSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var isComplete = true
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func reset() {
        lock.lock()
        isComplete = false
        lock.unlock()
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if isComplete {
                lock.unlock()
                continuation.resume()
            } else {
                waiters.append(continuation)
                lock.unlock()
            }
        }
    }

    func complete() {
        lock.lock()
        guard !isComplete else {
            lock.unlock()
            return
        }
        isComplete = true
        let waiters = waiters
        self.waiters.removeAll()
        lock.unlock()

        waiters.forEach { $0.resume() }
    }
}

final class AndroidASRSessionGate: @unchecked Sendable {
    struct Lease: Equatable, Sendable {
        fileprivate let id: UUID
    }

    private struct Waiter {
        let id: UUID
        let continuation: CheckedContinuation<Lease, Error>
    }

    static let shared = AndroidASRSessionGate()
    static let busyErrorCode = 4

    private let lock = NSLock()
    private var activeLeaseID: UUID?
    private var isClosing = false
    private var waiters: [Waiter] = []

    func acquire() async throws -> Lease {
        try Task.checkCancellation()

        enum FastPathResult {
            case acquired(Lease)
            case busy
            case wait
        }

        let fastPath: FastPathResult = lock.withLock {
            if activeLeaseID == nil {
                let lease = Lease(id: UUID())
                activeLeaseID = lease.id
                isClosing = false
                return .acquired(lease)
            }
            return isClosing ? .wait : .busy
        }

        switch fastPath {
        case .acquired(let lease):
            return lease
        case .busy:
            throw Self.busyError()
        case .wait:
            let waiterID = UUID()
            return try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    enum WaitDecision {
                        case resumeLease(Lease)
                        case resumeError(Error)
                        case enqueued
                    }

                    let decision: WaitDecision = lock.withLock {
                        if Task.isCancelled {
                            return .resumeError(CancellationError())
                        }
                        if activeLeaseID == nil {
                            let lease = Lease(id: UUID())
                            activeLeaseID = lease.id
                            isClosing = false
                            return .resumeLease(lease)
                        }
                        guard isClosing else {
                            return .resumeError(Self.busyError())
                        }
                        waiters.append(Waiter(id: waiterID, continuation: continuation))
                        return .enqueued
                    }

                    switch decision {
                    case .resumeLease(let lease):
                        continuation.resume(returning: lease)
                    case .resumeError(let error):
                        continuation.resume(throwing: error)
                    case .enqueued:
                        break
                    }
                }
            } onCancel: {
                let cancelledWaiter: Waiter? = lock.withLock {
                    guard let index = waiters.firstIndex(where: { $0.id == waiterID }) else {
                        return nil
                    }
                    return waiters.remove(at: index)
                }
                cancelledWaiter?.continuation.resume(throwing: CancellationError())
            }
        }
    }

    func beginClosing(_ lease: Lease) {
        lock.lock()
        defer { lock.unlock() }
        guard activeLeaseID == lease.id else { return }
        isClosing = true
    }

    func resumeAfterClose(_ lease: Lease) {
        let rejectedWaiters: [Waiter] = lock.withLock {
            guard activeLeaseID == lease.id else { return [] }
            isClosing = false
            let pending = waiters
            waiters.removeAll(keepingCapacity: true)
            return pending
        }
        guard !rejectedWaiters.isEmpty else { return }
        let error = Self.busyError()
        for waiter in rejectedWaiters {
            waiter.continuation.resume(throwing: error)
        }
    }

    func release(_ lease: Lease) {
        let outcome: (winner: (Waiter, Lease)?, rejected: [Waiter]) = lock.withLock {
            guard activeLeaseID == lease.id else { return (nil, []) }
            if !waiters.isEmpty {
                let winner = waiters.removeFirst()
                let nextLease = Lease(id: UUID())
                activeLeaseID = nextLease.id
                isClosing = false
                let rejected = waiters
                waiters.removeAll(keepingCapacity: true)
                return ((winner, nextLease), rejected)
            }
            activeLeaseID = nil
            isClosing = false
            return (nil, [])
        }

        if let (winner, nextLease) = outcome.winner {
            winner.continuation.resume(returning: nextLease)
        }
        if !outcome.rejected.isEmpty {
            let error = Self.busyError()
            for waiter in outcome.rejected {
                waiter.continuation.resume(throwing: error)
            }
        }
    }

    private static func busyError() -> NSError {
        NSError(
            domain: "Douvo.AndroidASR",
            code: Self.busyErrorCode,
            userInfo: [
                NSLocalizedDescriptionKey: "Another Android recognition session is still active"
            ]
        )
    }
}

enum AndroidASRSocketCloseAction: Equatable {
    case none
    case sendClose
    case forceTransportShutdown
    case releaseSlot
    case unexpectedClose
}

struct AndroidASRSocketCloseCoordinator {
    private(set) var closeRequested = false
    private(set) var closeAcknowledged = false
    private(set) var forcedTransportShutdown = false
    private(set) var slotReleased = false

    mutating func requestClose(hasTask: Bool) -> AndroidASRSocketCloseAction {
        guard !closeRequested, !slotReleased else { return .none }
        closeRequested = true
        guard hasTask else {
            slotReleased = true
            return .releaseSlot
        }
        return .sendClose
    }

    mutating func receiveCloseAcknowledgement() -> AndroidASRSocketCloseAction {
        guard !slotReleased else { return .none }
        guard closeRequested else {
            slotReleased = true
            return .unexpectedClose
        }
        closeRequested = true
        closeAcknowledged = true
        slotReleased = true
        return .releaseSlot
    }

    mutating func closeAcknowledgementDidTimeOut() -> AndroidASRSocketCloseAction {
        guard closeRequested, !closeAcknowledged, !slotReleased else { return .none }
        forcedTransportShutdown = true
        return .forceTransportShutdown
    }

    mutating func transportDidComplete() -> AndroidASRSocketCloseAction {
        guard !slotReleased else { return .none }
        guard closeRequested else {
            slotReleased = true
            return .unexpectedClose
        }
        guard closeAcknowledged || forcedTransportShutdown else {
            return .none
        }
        slotReleased = true
        return .releaseSlot
    }
}

enum AndroidASRAppKeyAttempt: String, Equatable {
    case primary
    case fallback
}

enum AndroidASRAppKeyFallbackAction: Equatable {
    case reportFailure
    case closeThenRetry
}

struct AndroidASRAppKeyFallbackCoordinator {
    static let fallbackAppKey = DoubaoAndroidClientIdentity.defaultASRAppKey

    private(set) var attempt: AndroidASRAppKeyAttempt = .primary
    private(set) var fallbackUsed = false
    private(set) var triggerStatusCode: Int?
    private var primaryAppKey = ""
    private var retryPending = false
    private var isCancelled = false

    mutating func reset(primaryAppKey: String) {
        attempt = .primary
        fallbackUsed = false
        triggerStatusCode = nil
        self.primaryAppKey = primaryAppKey
        retryPending = false
        isCancelled = false
    }

    mutating func receiveServerError(
        statusCode: Int,
        message: String,
        sessionIsConnecting: Bool,
        hasReceivedRecognitionResult: Bool = false
    ) -> AndroidASRAppKeyFallbackAction {
        guard attempt == .primary else {
            return .reportFailure
        }

        let isRetryableServerError = AndroidASRErrorClassifier.isRetryableServerError(
            statusCode: statusCode,
            message: message
        )
        let shouldRetry: Bool
        if isRetryableServerError {
            // Gateway/backend discovery errors such as 50700000 ("service discovery failure")
            // arrive as SessionFailed right after SessionStarted once audio hits the backend,
            // before any recognition result is produced. Reconnecting on the fallback app key
            // (or a fresh socket if already using it) avoids the broken backend route.
            shouldRetry = !hasReceivedRecognitionResult
        } else {
            shouldRetry = sessionIsConnecting
                && primaryAppKey != Self.fallbackAppKey
                && AndroidASRErrorClassifier.isAppKeyRotationCandidate(
                    statusCode: statusCode,
                    message: message
                )
        }

        guard shouldRetry else {
            return .reportFailure
        }

        retryPending = true
        triggerStatusCode = statusCode
        return .closeThenRetry
    }

    mutating func transportDidRelease(closeAcknowledged: Bool) -> String? {
        guard retryPending, closeAcknowledged, !isCancelled else {
            retryPending = false
            return nil
        }
        retryPending = false
        fallbackUsed = true
        attempt = .fallback
        return Self.fallbackAppKey
    }

    mutating func cancel() {
        retryPending = false
        isCancelled = true
    }

    var isRetryPending: Bool {
        retryPending && !isCancelled
    }

    var canStartFallback: Bool {
        fallbackUsed && attempt == .fallback && !isCancelled
    }
}
