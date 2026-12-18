import Foundation

enum TranscriptHistoryStore {
    private static let key = "transcriptHistory"
    private static let persistenceQueue = DispatchQueue(label: "Douvo.TranscriptHistoryStore", qos: .utility)
    static let maxCount = 20

    private final class DefaultsBox: @unchecked Sendable {
        let defaults: UserDefaults

        init(_ defaults: UserDefaults) {
            self.defaults = defaults
        }
    }

    static func load(defaults: UserDefaults = .standard) -> [String] {
        let entries = defaults.stringArray(forKey: key) ?? []
        return Array(entries.suffix(maxCount))
    }

    static func appending(_ text: String, to existingEntries: [String]) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Array(existingEntries.suffix(maxCount))
        }
        var entries = existingEntries
        entries.append(trimmed)
        return Array(entries.suffix(maxCount))
    }

    static func saveAsync(_ entries: [String], defaults: UserDefaults = .standard) {
        let bounded = Array(entries.suffix(maxCount))
        let box = DefaultsBox(defaults)
        persistenceQueue.async {
            box.defaults.set(bounded, forKey: key)
        }
    }

    @discardableResult
    static func recordAsync(
        _ text: String,
        into existingEntries: [String],
        defaults: UserDefaults = .standard
    ) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return Array(existingEntries.suffix(maxCount))
        }
        let updated = appending(trimmed, to: existingEntries)
        saveAsync(updated, defaults: defaults)
        return updated
    }

    @discardableResult
    static func record(_ text: String, defaults: UserDefaults = .standard) -> [String] {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return load(defaults: defaults) }

        let entries = appending(trimmed, to: load(defaults: defaults))
        defaults.set(entries, forKey: key)
        return entries
    }

    static func flushForTesting() {
        persistenceQueue.sync {}
    }
}
