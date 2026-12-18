import Foundation

struct TraceTiming: Sendable {
    let name: String
    let milliseconds: Int
    let metadata: [String: String]

    init(
        name: String,
        milliseconds: Int,
        metadata: [String: String] = [:]
    ) {
        self.name = name
        self.milliseconds = milliseconds
        self.metadata = metadata
    }
}

struct LocalLLMPostprocessResult: Sendable {
    let text: String
    let timings: [TraceTiming]
    let metadata: [String: String]
    let debugInfo: LocalLLMPostprocessDebugInfo
}

struct LocalLLMPostprocessDebugInfo: Sendable {
    let systemPrompt: String?
    let userPrompt: String?
    let rawResponse: String?
    let cleanedResponse: String?
}

struct TranscriptionTraceEventSnapshot: Sendable {
    let name: String
    let elapsedMilliseconds: Int
    let metadata: [String: String]
}

struct TranscriptionTracePayloadSnapshot: Sendable {
    let id: String
    let startedAt: Date
    let outcome: String
    let durationMilliseconds: Int
    let metadata: [String: String]
    let timings: [TraceTiming]
    let events: [TranscriptionTraceEventSnapshot]
}

@MainActor
final class TranscriptionTrace {
    private let id = UUID().uuidString
    private let startedAt = Date()
    private let startedAtUptime = ProcessInfo.processInfo.systemUptime
    private var metadata: [String: String] = [:]
    private var spanStarts: [String: TimeInterval] = [:]
    private var timings: [TraceTiming] = []
    private var events: [TranscriptionTraceEventSnapshot] = []
    private var isFinished = false

    func set(_ key: String, _ value: CustomStringConvertible?) {
        guard let value else { return }
        metadata[key] = String(describing: value)
    }

    func event(
        _ name: String,
        metadata: [String: String] = [:]
    ) {
        guard !isFinished else { return }
        events.append(TranscriptionTraceEventSnapshot(
            name: name,
            elapsedMilliseconds: Self.milliseconds(since: startedAtUptime),
            metadata: metadata
        ))
    }

    func startSpan(_ name: String) {
        guard !isFinished else { return }
        spanStarts[name] = ProcessInfo.processInfo.systemUptime
    }

    func finishSpan(
        _ name: String,
        metadata: [String: String] = [:]
    ) {
        guard !isFinished, let started = spanStarts.removeValue(forKey: name) else { return }
        addTiming(name, milliseconds: Self.milliseconds(since: started), metadata: metadata)
    }

    func addTiming(
        _ name: String,
        milliseconds: Int,
        metadata: [String: String] = [:]
    ) {
        guard !isFinished else { return }
        timings.append(TraceTiming(name: name, milliseconds: milliseconds, metadata: metadata))
    }

    func addTimings(_ timings: [TraceTiming]) {
        for timing in timings {
            addTiming(timing.name, milliseconds: timing.milliseconds, metadata: timing.metadata)
        }
    }

    func finish(
        outcome: String,
        metadata finishMetadata: [String: String] = [:]
    ) {
        finish(outcome: outcome, metadata: finishMetadata, directory: nil)
    }

    func finish(
        outcome: String,
        metadata finishMetadata: [String: String] = [:],
        directory: URL?
    ) {
        guard !isFinished else { return }
        for (name, started) in spanStarts {
            timings.append(TraceTiming(
                name: name,
                milliseconds: Self.milliseconds(since: started),
                metadata: ["unfinished": "true"]
            ))
        }
        spanStarts.removeAll()
        isFinished = true

        var payloadMetadata = metadata
        for (key, value) in finishMetadata {
            payloadMetadata[key] = value
        }

        let snapshot = TranscriptionTracePayloadSnapshot(
            id: id,
            startedAt: startedAt,
            outcome: outcome,
            durationMilliseconds: Self.milliseconds(since: startedAtUptime),
            metadata: payloadMetadata,
            timings: timings,
            events: events
        )

        TraceFileStore.writeAsync(snapshot: snapshot, prefix: "transcription", directory: directory)
    }

    private static func milliseconds(since start: TimeInterval) -> Int {
        Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
    }
}

enum TraceFileStore {
    private final class TimestampGenerator: @unchecked Sendable {
        private let lock = NSLock()
        private var lastTimestamp = ""
        private var sameMillisecondSequence = 0

        func next(for date: Date = Date()) -> String {
            let calendar = Calendar(identifier: .gregorian)
            let components = calendar.dateComponents(
                [.year, .month, .day, .hour, .minute, .second, .nanosecond],
                from: date
            )
            let year = components.year ?? 0
            let month = components.month ?? 0
            let day = components.day ?? 0
            let hour = components.hour ?? 0
            let minute = components.minute ?? 0
            let second = components.second ?? 0
            let millisecond = (components.nanosecond ?? 0) / 1_000_000
            let base = String(
                format: "%04d%02d%02d-%02d%02d%02d-%03d",
                year, month, day, hour, minute, second, millisecond
            )

            lock.lock()
            defer { lock.unlock() }
            if base == lastTimestamp {
                sameMillisecondSequence += 1
                return "\(base)-\(sameMillisecondSequence)"
            }
            lastTimestamp = base
            sameMillisecondSequence = 0
            return base
        }
    }

    private static let maxTraceCount = 10
    private static let ioQueue = DispatchQueue(label: "Douvo.TraceFileStore.io", qos: .utility)
    private static let timestampGenerator = TimestampGenerator()

    // Accessed exclusively on `ioQueue` or via dedicated lock.
    private static let isoFormatterLock = NSLock()
    private nonisolated(unsafe) static let isoFormatter = ISO8601DateFormatter()

    static let directoryURL: URL = {
        let directory = AppLog.directoryURL.appendingPathComponent("Traces", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    static func write(payload: [String: Any], prefix: String) -> URL? {
        write(payload: payload, prefix: prefix, directory: directoryURL)
    }

    static func write(payload: [String: Any], prefix: String, directory: URL) -> URL? {
        guard JSONSerialization.isValidJSONObject(payload),
              let data = try? JSONSerialization.data(
                withJSONObject: payload,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
              ) else {
            return nil
        }

        if directory != directoryURL {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        }
        let fileURL = directory.appendingPathComponent("\(timestamp())-\(prefix).json")
        do {
            try data.write(to: fileURL, options: .atomic)
            pruneOldTraces(in: directory)
            return fileURL
        } catch {
            AppLog.error("Trace file write failed path=\(fileURL.path) error=\(error.localizedDescription)")
            return nil
        }
    }

    static func writeAsync(
        snapshot: TranscriptionTracePayloadSnapshot,
        prefix: String,
        directory: URL? = nil,
        completion: (@Sendable (URL?) -> Void)? = nil
    ) {
        let targetDirectory = directory ?? directoryURL
        ioQueue.async {
            let startedAtISO = isoString(from: snapshot.startedAt)
            let payload: [String: Any] = [
                "trace_id": snapshot.id,
                "type": "transcription",
                "started_at": startedAtISO,
                "outcome": snapshot.outcome,
                "duration_ms": snapshot.durationMilliseconds,
                "metadata": snapshot.metadata,
                "timings": snapshot.timings.map(payloadDictionary(for:)),
                "events": snapshot.events.map(payloadDictionary(for:))
            ]

            let traceURL = write(payload: payload, prefix: prefix, directory: targetDirectory)
            if let traceURL {
                AppLog.info(
                    "TRACE transcription id=\(snapshot.id) outcome=\(snapshot.outcome) duration_ms=\(snapshot.durationMilliseconds) timings=\(snapshot.timings.count) events=\(snapshot.events.count) file=\(traceURL.path)"
                )
            } else {
                AppLog.info(
                    "TRACE transcription id=\(snapshot.id) outcome=\(snapshot.outcome) duration_ms=\(snapshot.durationMilliseconds) timings=\(snapshot.timings.count) events=\(snapshot.events.count) file=none"
                )
            }
            completion?(traceURL)
        }
    }

    static func flushForTesting() {
        ioQueue.sync {}
    }

    static func pruneOldTraces(
        in directory: URL = directoryURL,
        maxCount: Int = maxTraceCount
    ) {
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ).filter { $0.pathExtension.lowercased() == "json" }

            let datedURLs: [(url: URL, modDate: Date)] = urls.map { url in
                let modDate = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return (url, modDate)
            }

            let sorted = datedURLs.sorted { lhs, rhs in
                if lhs.modDate == rhs.modDate {
                    return lhs.url.lastPathComponent > rhs.url.lastPathComponent
                }
                return lhs.modDate > rhs.modDate
            }

            for entry in sorted.dropFirst(maxCount) {
                try FileManager.default.removeItem(at: entry.url)
                AppLog.info("Trace file pruned path=\(entry.url.path)")
            }
        } catch {
            AppLog.error("Trace file prune failed error=\(error.localizedDescription)")
        }
    }

    private static func payloadDictionary(for timing: TraceTiming) -> [String: Any] {
        [
            "name": timing.name,
            "duration_ms": timing.milliseconds,
            "metadata": timing.metadata
        ]
    }

    private static func payloadDictionary(for event: TranscriptionTraceEventSnapshot) -> [String: Any] {
        [
            "name": event.name,
            "at_ms": event.elapsedMilliseconds,
            "metadata": event.metadata
        ]
    }

    private static func isoString(from date: Date) -> String {
        isoFormatterLock.lock()
        defer { isoFormatterLock.unlock() }
        return isoFormatter.string(from: date)
    }

    private static func timestamp(for date: Date = Date()) -> String {
        timestampGenerator.next(for: date)
    }
}
