import Foundation

enum AppLog {
    private static let writer = AppLogWriter(
        directoryURL: directoryURL,
        fileURL: fileURL
    )

    static let directoryURL: URL = {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        let directory = base.appendingPathComponent("Logs/Douvo", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }()

    static let fileURL: URL = directoryURL.appendingPathComponent("douvo.log")

    static func info(_ message: String) {
        write(level: "INFO", message: message)
    }

    static func error(_ message: String) {
        write(level: "ERROR", message: message)
    }

    static func flushForTesting() {
        writer.flush()
    }

    private static func write(level: String, message: String) {
        writer.write(level: level, message: message)
    }
}

final class AppLogWriter: @unchecked Sendable {
    // 单个日志文件上限为 1 MB，超出后触发轮转
    static let defaultMaxFileBytes: UInt64 = 1 * 1024 * 1024
    private static let maxArchivedFiles = 3

    private let directoryURL: URL
    private let fileURL: URL
    private let maxFileBytes: UInt64
    private let queue = DispatchQueue(label: "Douvo.AppLogWriter", qos: .utility)
    private let formatter = ISO8601DateFormatter()
    private var handle: FileHandle?
    private var currentFileSize: UInt64 = 0
    private var isUsingFallbackHandle = false
    private var directoryPrepared = false

    init(
        directoryURL: URL,
        fileURL: URL,
        maxFileBytes: UInt64 = defaultMaxFileBytes
    ) {
        self.directoryURL = directoryURL
        self.fileURL = fileURL
        self.maxFileBytes = maxFileBytes
    }

    func write(level: String, message: String) {
        queue.async { [self] in
            let timestamp = formatter.string(from: Date())
            let line = "\(timestamp) [\(level)] \(message)\n"
            #if DEBUG
            print(line, terminator: "")
            #endif

            guard let data = line.data(using: .utf8) else { return }
            do {
                var activeHandle = logHandle()
                if !isUsingFallbackHandle,
                   currentFileSize > 0,
                   currentFileSize + UInt64(data.count) > maxFileBytes {
                    closeHandle()
                    rotateFiles()
                    activeHandle = logHandle()
                }
                try activeHandle.write(contentsOf: data)
                if !isUsingFallbackHandle {
                    currentFileSize += UInt64(data.count)
                }
            } catch {
                closeHandle()
            }
        }
    }

    func flush() {
        queue.sync {}
    }

    private func logHandle() -> FileHandle {
        if let handle {
            return handle
        }

        if !directoryPrepared {
            try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
            directoryPrepared = true
        }

        if !FileManager.default.fileExists(atPath: fileURL.path) {
            FileManager.default.createFile(atPath: fileURL.path, contents: nil)
        }

        if let handle = try? FileHandle(forWritingTo: fileURL) {
            let endOffset = (try? handle.seekToEnd()) ?? 0
            self.handle = handle
            currentFileSize = endOffset
            isUsingFallbackHandle = false
            return handle
        }

        let fallback = FileHandle.standardError
        handle = fallback
        currentFileSize = 0
        isUsingFallbackHandle = true
        return fallback
    }

    private func rotateFiles() {
        let fileManager = FileManager.default

        for index in stride(from: Self.maxArchivedFiles, through: 1, by: -1) {
            let sourceURL = rotatedFileURL(index)
            guard fileManager.fileExists(atPath: sourceURL.path) else { continue }

            if index == Self.maxArchivedFiles {
                try? fileManager.removeItem(at: sourceURL)
            } else {
                let destinationURL = rotatedFileURL(index + 1)
                try? fileManager.removeItem(at: destinationURL)
                try? fileManager.moveItem(at: sourceURL, to: destinationURL)
            }
        }

        currentFileSize = 0
        guard fileManager.fileExists(atPath: fileURL.path) else {
            fileManager.createFile(atPath: fileURL.path, contents: nil)
            return
        }

        if let data = tailData(from: fileURL) {
            try? data.write(to: rotatedFileURL(1), options: .atomic)
        }
        try? fileManager.removeItem(at: fileURL)
        fileManager.createFile(atPath: fileURL.path, contents: nil)
    }

    private func rotatedFileURL(_ index: Int) -> URL {
        directoryURL.appendingPathComponent("douvo.\(index).log")
    }

    private func tailData(from url: URL) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }

        do {
            let size = try handle.seekToEnd()
            let readSize = min(size, maxFileBytes)
            try handle.seek(toOffset: size - readSize)
            return try handle.read(upToCount: Int(readSize)) ?? Data()
        } catch {
            return nil
        }
    }

    private func closeHandle() {
        guard let handle, !isUsingFallbackHandle else {
            self.handle = nil
            currentFileSize = 0
            isUsingFallbackHandle = false
            return
        }
        try? handle.close()
        self.handle = nil
        currentFileSize = 0
        isUsingFallbackHandle = false
    }
}
