import Dispatch
import Foundation
import MLX

enum MLXMemoryPressureLevel: String, Sendable, Equatable {
    case warning
    case critical
}

enum MLXMemoryPressureAction: Equatable, Sendable {
    case ignore
    case unloadNow
    case scheduleUnload(afterSeconds: TimeInterval)
}

enum MLXMemoryPressurePolicy {
    static let defaultIdleThresholdSeconds: TimeInterval = 60
    static let minimumScheduledDelaySeconds: TimeInterval = 5

    static func action(
        isLoaded: Bool,
        isBusy: Bool,
        idleSeconds: TimeInterval?,
        thresholdSeconds: TimeInterval = defaultIdleThresholdSeconds
    ) -> MLXMemoryPressureAction {
        guard isLoaded, !isBusy else {
            return .ignore
        }
        guard let idleSeconds else {
            return .scheduleUnload(afterSeconds: max(minimumScheduledDelaySeconds, thresholdSeconds))
        }
        if idleSeconds >= thresholdSeconds {
            return .unloadNow
        }
        let remaining = max(minimumScheduledDelaySeconds, thresholdSeconds - idleSeconds)
        return .scheduleUnload(afterSeconds: remaining)
    }
}

/// Coordinates process-wide MLX cache bounds and macOS kernel memory-pressure unloading
/// across both `LocalASREngine` and `LocalLLMPostProcessor`.
final class MLXMemoryCoordinator: @unchecked Sendable {
    static let shared = MLXMemoryCoordinator()

    static let defaultCacheLimitBytes = 512 * 1024 * 1024

    private let lock = NSLock()
    private var didConfigureCacheLimit = false
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var lastPressureHandledAt: TimeInterval = 0
    private static let minimumPressureEventIntervalSeconds: TimeInterval = 10

    private init() {}

    /// Bounds MLX's freed-buffer cache (default 512 MB) and ensures macOS memory-pressure
    /// monitoring is active. Safe to call repeatedly from both ASR and LLM paths.
    func configureCacheLimitIfNeeded(reason: String) {
        let shouldConfigure = lock.withLock { () -> Bool in
            if didConfigureCacheLimit { return false }
            didConfigureCacheLimit = true
            return true
        }
        if shouldConfigure {
            Memory.cacheLimit = min(Memory.cacheLimit, Self.defaultCacheLimitBytes)
            let snapshot = Memory.snapshot()
            AppLog.info(
                "MLX memory limit configured reason=\(reason) "
                    + "cache_limit_bytes=\(Memory.cacheLimit) "
                    + "active_bytes=\(snapshot.activeMemory) "
                    + "cache_bytes=\(snapshot.cacheMemory)"
            )
        }
        startMonitoringIfNeeded()
    }

    func startMonitoringIfNeeded() {
        lock.withLock {
            guard memoryPressureSource == nil else { return }
            let source = DispatchSource.makeMemoryPressureSource(
                eventMask: [.warning, .critical],
                queue: DispatchQueue.global(qos: .utility)
            )
            source.setEventHandler { [weak self] in
                guard let self else { return }
                let event = source.data
                let level: MLXMemoryPressureLevel = event.contains(.critical) ? .critical : .warning
                self.handleMemoryPressure(level: level)
            }
            source.resume()
            memoryPressureSource = source
            AppLog.info("MLX memory pressure monitor started")
        }
    }

    func handleMemoryPressure(level: MLXMemoryPressureLevel) {
        let now = ProcessInfo.processInfo.systemUptime
        let shouldHandle = lock.withLock { () -> Bool in
            if now - lastPressureHandledAt < Self.minimumPressureEventIntervalSeconds && level != .critical {
                return false
            }
            lastPressureHandledAt = now
            return true
        }
        guard shouldHandle else { return }

        let before = Memory.snapshot()
        Memory.clearCache()
        let after = Memory.snapshot()
        AppLog.info(
            "MLX memory pressure level=\(level.rawValue) "
                + "active_bytes=\(after.activeMemory) "
                + "cache_before_bytes=\(before.cacheMemory) "
                + "cache_after_bytes=\(after.cacheMemory)"
        )

        let threshold = MLXMemoryPressurePolicy.defaultIdleThresholdSeconds
        Task.detached(priority: .utility) {
            await LocalASREngine.shared.handleMemoryPressure(
                level: level,
                idleThresholdSeconds: threshold
            )
            await LocalLLMPostProcessor.shared.handleMemoryPressure(
                level: level,
                idleThresholdSeconds: threshold
            )
        }
    }
}
