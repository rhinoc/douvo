import Foundation

protocol SharedWebSocketTaskDelegate: AnyObject, Sendable {
    func sharedWebSocket(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    )
    func sharedWebSocket(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    )
    func sharedWebSocket(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    )
}

extension SharedWebSocketTaskDelegate {
    func sharedWebSocket(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {}

    func sharedWebSocket(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {}

    func sharedWebSocket(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {}
}

/// Long-lived shared `URLSession` for ASR WebSockets.
///
/// Reuses TLS session tickets and TCP/DNS pools across recordings while routing
/// delegate callbacks by `taskIdentifier` to weak per-task delegates so single-use
/// ASR clients are never retained by the session.
final class SharedWebSocketSession: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    static let shared = SharedWebSocketSession()

    private struct WeakDelegate {
        weak var value: (any SharedWebSocketTaskDelegate)?
    }

    private let lock = NSLock()
    private var delegatesByTaskID: [Int: WeakDelegate] = [:]
    private var _session: URLSession!

    var urlSession: URLSession { _session }

    init(configuration: URLSessionConfiguration = SharedWebSocketSession.defaultConfiguration()) {
        super.init()
        _session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    static func defaultConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.httpMaximumConnectionsPerHost = 6
        return config
    }

    func makeWebSocketTask(
        with request: URLRequest,
        delegate: any SharedWebSocketTaskDelegate
    ) -> URLSessionWebSocketTask {
        let task = _session.webSocketTask(with: request)
        register(delegate: delegate, for: task)
        return task
    }

    func makeWebSocketTask(
        with url: URL,
        delegate: any SharedWebSocketTaskDelegate
    ) -> URLSessionWebSocketTask {
        let task = _session.webSocketTask(with: url)
        register(delegate: delegate, for: task)
        return task
    }

    func register(delegate: any SharedWebSocketTaskDelegate, for task: URLSessionTask) {
        lock.lock()
        delegatesByTaskID[task.taskIdentifier] = WeakDelegate(value: delegate)
        if delegatesByTaskID.count > 16 {
            pruneDeadDelegatesLocked()
        }
        lock.unlock()
    }

    func unregister(task: URLSessionTask) {
        lock.lock()
        delegatesByTaskID.removeValue(forKey: task.taskIdentifier)
        lock.unlock()
    }

    var registeredTaskCount: Int {
        lock.lock()
        defer { lock.unlock() }
        pruneDeadDelegatesLocked()
        return delegatesByTaskID.count
    }

    func invalidateForTesting() {
        lock.lock()
        delegatesByTaskID.removeAll()
        lock.unlock()
        _session.invalidateAndCancel()
    }

    private func delegate(for taskID: Int, remove: Bool = false) -> (any SharedWebSocketTaskDelegate)? {
        lock.lock()
        defer { lock.unlock() }
        let entry = remove
            ? delegatesByTaskID.removeValue(forKey: taskID)
            : delegatesByTaskID[taskID]
        if let delegate = entry?.value {
            return delegate
        }
        if !remove {
            delegatesByTaskID.removeValue(forKey: taskID)
        }
        return nil
    }

    private func pruneDeadDelegatesLocked() {
        delegatesByTaskID = delegatesByTaskID.filter { $0.value.value != nil }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol proto: String?
    ) {
        delegate(for: webSocketTask.taskIdentifier)?
            .sharedWebSocket(session, webSocketTask: webSocketTask, didOpenWithProtocol: proto)
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        delegate(for: webSocketTask.taskIdentifier)?
            .sharedWebSocket(session, webSocketTask: webSocketTask, didCloseWith: closeCode, reason: reason)
    }

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didCompleteWithError error: Error?
    ) {
        delegate(for: task.taskIdentifier, remove: true)?
            .sharedWebSocket(session, task: task, didCompleteWithError: error)
    }
}
