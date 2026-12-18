import Foundation

final class RecentAudioRecorder: @unchecked Sendable {
    private static let sampleRate = 16_000
    private static let channelCount = 1
    private static let bitsPerSample = 16
    private static let maxRecordingCount = 10
    private static let flushThresholdBytes = 16 * 1024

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

    private static let ioQueue = DispatchQueue(label: "Douvo.RecentAudioRecorder.io", qos: .utility)
    private static let timestampGenerator = TimestampGenerator()

    private let lock = NSLock()
    private let fileURL: URL
    private let targetDirectoryURL: URL
    private var pendingBuffer = Data()
    private var totalAppendedByteCount = 0
    private var isFinished = false

    // Accessed exclusively on `ioQueue`.
    private var handle: FileHandle?
    private var writtenByteCount = 0
    private var openFailed = false

    static let directoryURL: URL = AppLog.directoryURL.appendingPathComponent("Recordings", isDirectory: true)

    static func start() -> RecentAudioRecorder? {
        start(in: directoryURL)
    }

    static func start(in directory: URL) -> RecentAudioRecorder? {
        let url = directory.appendingPathComponent("\(filenameTimestamp()).wav")
        let recorder = RecentAudioRecorder(fileURL: url, directoryURL: directory)
        ioQueue.async {
            recorder.openFileOnIOQueue()
        }
        return recorder
    }

    func append(_ pcm: Data) {
        guard !pcm.isEmpty else { return }

        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return
        }
        totalAppendedByteCount += pcm.count
        pendingBuffer.append(pcm)
        if pendingBuffer.count >= Self.flushThresholdBytes {
            let chunk = pendingBuffer
            pendingBuffer = Data()
            pendingBuffer.reserveCapacity(Self.flushThresholdBytes)
            Self.ioQueue.async { [self] in
                writeChunkOnIOQueue(chunk)
            }
        }
        lock.unlock()
    }

    func finish() -> URL? {
        lock.lock()
        guard !isFinished else {
            lock.unlock()
            return nil
        }
        isFinished = true
        let trailingChunk = pendingBuffer
        pendingBuffer = Data()
        let byteCount = totalAppendedByteCount
        Self.ioQueue.async { [self] in
            finalizeOnIOQueue(trailingChunk: trailingChunk, hadAudio: byteCount > 0)
        }
        lock.unlock()

        return byteCount > 0 ? fileURL : nil
    }

    static func flushIOForTesting() {
        ioQueue.sync {}
    }

    private init(fileURL: URL, directoryURL: URL) {
        self.fileURL = fileURL
        self.targetDirectoryURL = directoryURL
        pendingBuffer.reserveCapacity(Self.flushThresholdBytes)
    }

    private func openFileOnIOQueue() {
        do {
            try FileManager.default.createDirectory(at: targetDirectoryURL, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: fileURL.path, contents: Self.wavHeader(dataByteCount: 0))
            let openedHandle = try FileHandle(forUpdating: fileURL)
            try openedHandle.seekToEnd()
            handle = openedHandle
            AppLog.info("Audio debug recording started path=\(fileURL.path)")
        } catch {
            openFailed = true
            AppLog.error("Audio debug recording start failed error=\(error.localizedDescription)")
        }
    }

    private func writeChunkOnIOQueue(_ chunk: Data) {
        guard !openFailed, let handle, !chunk.isEmpty else { return }
        do {
            try handle.write(contentsOf: chunk)
            writtenByteCount += chunk.count
        } catch {
            AppLog.error("Audio debug recording write failed error=\(error.localizedDescription)")
        }
    }

    private func finalizeOnIOQueue(trailingChunk: Data, hadAudio: Bool) {
        guard hadAudio else {
            try? handle?.close()
            handle = nil
            try? FileManager.default.removeItem(at: fileURL)
            AppLog.info("Audio debug recording discarded empty path=\(fileURL.path)")
            return
        }

        guard !openFailed, let activeHandle = handle else {
            handle = nil
            return
        }

        do {
            if !trailingChunk.isEmpty {
                try activeHandle.write(contentsOf: trailingChunk)
                writtenByteCount += trailingChunk.count
            }

            if writtenByteCount == 0 {
                try activeHandle.close()
                handle = nil
                try? FileManager.default.removeItem(at: fileURL)
                AppLog.info("Audio debug recording discarded empty path=\(fileURL.path)")
                return
            }

            try activeHandle.seek(toOffset: 0)
            try activeHandle.write(contentsOf: Self.wavHeader(dataByteCount: writtenByteCount))
            try activeHandle.close()
            handle = nil
            Self.pruneOldRecordings(in: targetDirectoryURL)
            AppLog.info("Audio debug recording saved path=\(fileURL.path) bytes=\(writtenByteCount)")
        } catch {
            try? activeHandle.close()
            handle = nil
            AppLog.error("Audio debug recording finish failed path=\(fileURL.path) error=\(error.localizedDescription)")
        }
    }

    private static func filenameTimestamp(for date: Date = Date()) -> String {
        timestampGenerator.next(for: date)
    }

    static func pruneOldRecordings(
        in directory: URL = directoryURL,
        maxCount: Int = maxRecordingCount
    ) {
        do {
            let urls = try FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ).filter { $0.pathExtension.lowercased() == "wav" }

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
                AppLog.info("Audio debug recording pruned path=\(entry.url.path)")
            }
        } catch {
            AppLog.error("Audio debug recording prune failed error=\(error.localizedDescription)")
        }
    }

    private static func wavHeader(dataByteCount: Int) -> Data {
        let byteRate = sampleRate * channelCount * bitsPerSample / 8
        let blockAlign = channelCount * bitsPerSample / 8
        let chunkSize = 36 + dataByteCount

        var data = Data()
        data.append(contentsOf: [0x52, 0x49, 0x46, 0x46]) // RIFF
        data.appendUInt32LE(UInt32(chunkSize))
        data.append(contentsOf: [0x57, 0x41, 0x56, 0x45]) // WAVE
        data.append(contentsOf: [0x66, 0x6d, 0x74, 0x20]) // fmt
        data.appendUInt32LE(16)
        data.appendUInt16LE(1)
        data.appendUInt16LE(UInt16(channelCount))
        data.appendUInt32LE(UInt32(sampleRate))
        data.appendUInt32LE(UInt32(byteRate))
        data.appendUInt16LE(UInt16(blockAlign))
        data.appendUInt16LE(UInt16(bitsPerSample))
        data.append(contentsOf: [0x64, 0x61, 0x74, 0x61]) // data
        data.appendUInt32LE(UInt32(dataByteCount))
        return data
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xff))
        append(UInt8((value >> 8) & 0xff))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xff))
        append(UInt8((value >> 8) & 0xff))
        append(UInt8((value >> 16) & 0xff))
        append(UInt8((value >> 24) & 0xff))
    }
}
