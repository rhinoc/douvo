import Foundation

enum AutoVocabularySettingsStore {
    private enum Key {
        static let enabled = "autoVocabulary.enabled"
        static let autoExtractEnabled = "autoVocabulary.autoExtractEnabled"
        static let batchThreshold = "autoVocabulary.batchThreshold"
    }

    static let defaultBatchThreshold = 5
    static let minBatchThreshold = 2
    static let maxBatchThreshold = 20

    static var enabled: Bool {
        get { isEnabled(defaults: .standard) }
        set { setEnabled(newValue, defaults: .standard) }
    }

    static var autoExtractEnabled: Bool {
        get { isAutoExtractEnabled(defaults: .standard) }
        set { setAutoExtractEnabled(newValue, defaults: .standard) }
    }

    static var batchThreshold: Int {
        get { batchThreshold(defaults: .standard) }
        set { setBatchThreshold(newValue, defaults: .standard) }
    }

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: Key.enabled) != nil else {
            return true
        }
        return defaults.bool(forKey: Key.enabled)
    }

    static func setEnabled(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: Key.enabled)
    }

    static func isAutoExtractEnabled(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: Key.autoExtractEnabled) != nil else {
            return true
        }
        return defaults.bool(forKey: Key.autoExtractEnabled)
    }

    static func setAutoExtractEnabled(_ value: Bool, defaults: UserDefaults = .standard) {
        defaults.set(value, forKey: Key.autoExtractEnabled)
    }

    static func batchThreshold(defaults: UserDefaults = .standard) -> Int {
        guard defaults.object(forKey: Key.batchThreshold) != nil else {
            return defaultBatchThreshold
        }
        return clampBatchThreshold(defaults.integer(forKey: Key.batchThreshold))
    }

    static func setBatchThreshold(_ value: Int, defaults: UserDefaults = .standard) {
        defaults.set(clampBatchThreshold(value), forKey: Key.batchThreshold)
    }

    private static func clampBatchThreshold(_ value: Int) -> Int {
        min(max(value, minBatchThreshold), maxBatchThreshold)
    }
}
