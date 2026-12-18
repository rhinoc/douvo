import Foundation

actor PromptSnapshotStore {
    static let shared = PromptSnapshotStore()

    private let baseDirectoryURL: URL?
    private let maxSnapshots: Int
    private var lastSignature: String?
    private var lastSnapshotURL: URL?
    private var lastTimestamp: String?
    private var timestampCollisionCount = 0
    private var pendingWriteTask: Task<Void, Never>?

    private let timestampFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmmss-SSS"
        return formatter
    }()

    init(directoryURL: URL? = nil, maxSnapshots: Int = 10) {
        self.baseDirectoryURL = directoryURL
        self.maxSnapshots = max(1, maxSnapshots)
    }

    private var directoryURL: URL {
        baseDirectoryURL ?? AppLog.directoryURL.appendingPathComponent("PromptSnapshots", isDirectory: true)
    }

    @discardableResult
    func saveIfChanged(systemPrompt: String, userPrompt: String) -> URL? {
        let signature = "\(systemPrompt)\n\u{1E}\n\(userPrompt)"
        guard signature != lastSignature else {
            return lastSnapshotURL
        }
        lastSignature = signature

        let targetDirectory = directoryURL
        let filename = nextFilename()
        let fileURL = targetDirectory.appendingPathComponent(filename)
        lastSnapshotURL = fileURL

        let content = """
        # Effective System Prompt

        \(systemPrompt)

        # Effective User Prompt

        \(userPrompt)
        """
        let limit = maxSnapshots
        let previousTask = pendingWriteTask
        let writeTask = Task.detached(priority: .utility) {
            if let previousTask {
                await previousTask.value
            }
            Self.persistSnapshot(
                content: content,
                to: fileURL,
                directory: targetDirectory,
                maxSnapshots: limit
            )
        }
        pendingWriteTask = writeTask
        return fileURL
    }

    /// Waits for all queued background snapshot writes and pruning to finish.
    /// Useful for deterministic verification in unit tests.
    func flushPendingWrites() async {
        while let task = pendingWriteTask {
            await task.value
            if pendingWriteTask == task {
                pendingWriteTask = nil
                break
            }
        }
    }

    private func nextFilename() -> String {
        let timestamp = timestampFormatter.string(from: Date())
        if timestamp == lastTimestamp {
            timestampCollisionCount += 1
            return "\(timestamp)-\(timestampCollisionCount).txt"
        }
        lastTimestamp = timestamp
        timestampCollisionCount = 0
        return "\(timestamp).txt"
    }

    private static func persistSnapshot(
        content: String,
        to fileURL: URL,
        directory: URL,
        maxSnapshots: Int
    ) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try content.write(to: fileURL, atomically: true, encoding: .utf8)
            pruneSnapshots(in: directory, maxSnapshots: maxSnapshots)
            AppLog.info("Local LLM prompt snapshot saved path=\(fileURL.path)")
        } catch {
            AppLog.error("Local LLM prompt snapshot failed error=\(error.localizedDescription)")
        }
    }

    private static func pruneSnapshots(in directory: URL, maxSnapshots: Int) {
        guard let urls = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }

        let snapshots: [(url: URL, modificationDate: Date)] = urls
            .filter { $0.pathExtension == "txt" }
            .map { url in
                let date = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                return (url, date)
            }
            .sorted { lhs, rhs in
                if lhs.modificationDate != rhs.modificationDate {
                    return lhs.modificationDate > rhs.modificationDate
                }
                return lhs.url.lastPathComponent > rhs.url.lastPathComponent
            }

        for entry in snapshots.dropFirst(maxSnapshots) {
            try? FileManager.default.removeItem(at: entry.url)
        }
    }
}
