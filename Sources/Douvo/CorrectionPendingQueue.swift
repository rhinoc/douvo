import Foundation

extension Notification.Name {
    static let douvoAutoVocabularyQueueDidChange = Notification.Name("douvo.autoVocabularyQueueDidChange")
}

struct VocabularySuggestion: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var term: String
    var aliases: [String]
    var reason: String
    var confidence: Double
    var evidenceBefore: String
    var evidenceAfter: String
    var occurrenceCount: Int
    var createdAt: Date

    init(
        id: UUID = UUID(),
        term: String,
        aliases: [String] = [],
        reason: String = "",
        confidence: Double = 0.0,
        evidenceBefore: String = "",
        evidenceAfter: String = "",
        occurrenceCount: Int = 1,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.term = term
        self.aliases = aliases
        self.reason = reason
        self.confidence = confidence
        self.evidenceBefore = evidenceBefore
        self.evidenceAfter = evidenceAfter
        self.occurrenceCount = occurrenceCount
        self.createdAt = createdAt
    }
}

struct AutoVocabularyQueueSnapshot: Codable, Equatable, Sendable {
    var edits: [CapturedCorrectionEdit]
    var suggestions: [VocabularySuggestion]
    var recentLearned: [VocabularySuggestion]
    var ignoredTerms: [String]
    var lastExtractionAt: Date?
    var lastExtractionError: String?
    var lastExtractionSummary: String?

    init(
        edits: [CapturedCorrectionEdit] = [],
        suggestions: [VocabularySuggestion] = [],
        recentLearned: [VocabularySuggestion] = [],
        ignoredTerms: [String] = [],
        lastExtractionAt: Date? = nil,
        lastExtractionError: String? = nil,
        lastExtractionSummary: String? = nil
    ) {
        self.edits = edits
        self.suggestions = suggestions
        self.recentLearned = recentLearned
        self.ignoredTerms = ignoredTerms
        self.lastExtractionAt = lastExtractionAt
        self.lastExtractionError = lastExtractionError
        self.lastExtractionSummary = lastExtractionSummary
    }

    private enum CodingKeys: String, CodingKey {
        case edits
        case suggestions
        case recentLearned
        case ignoredTerms
        case lastExtractionAt
        case lastExtractionError
        case lastExtractionSummary
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        edits = try container.decodeIfPresent([CapturedCorrectionEdit].self, forKey: .edits) ?? []
        suggestions = try container.decodeIfPresent([VocabularySuggestion].self, forKey: .suggestions) ?? []
        recentLearned = try container.decodeIfPresent([VocabularySuggestion].self, forKey: .recentLearned) ?? []
        ignoredTerms = try container.decodeIfPresent([String].self, forKey: .ignoredTerms) ?? []
        lastExtractionAt = try container.decodeIfPresent(Date.self, forKey: .lastExtractionAt)
        lastExtractionError = try container.decodeIfPresent(String.self, forKey: .lastExtractionError)
        lastExtractionSummary = try container.decodeIfPresent(String.self, forKey: .lastExtractionSummary)
    }

    var pendingEdits: [CapturedCorrectionEdit] {
        edits.filter { $0.status == .pending }
    }

    var extractingEdits: [CapturedCorrectionEdit] {
        edits.filter { $0.status == .extracting }
    }

    var pendingCount: Int {
        edits.reduce(0) { $0 + ($1.status == .pending ? 1 : 0) }
    }
}

final class CorrectionPendingQueue: @unchecked Sendable {
    static let shared = CorrectionPendingQueue()
    static let defaultMaxEdits = 60
    static let defaultMaxSuggestions = 50

    static var defaultFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
                "Library/Application Support",
                isDirectory: true
            )
        return base
            .appendingPathComponent("Douvo", isDirectory: true)
            .appendingPathComponent("auto-vocab-queue.json")
    }

    private let lock = NSLock()
    private let fileURL: URL
    private let maxEdits: Int
    private let maxSuggestions: Int
    private let postsNotifications: Bool
    private var state: AutoVocabularyQueueSnapshot

    init(
        fileURL: URL? = nil,
        maxEdits: Int = defaultMaxEdits,
        maxSuggestions: Int = defaultMaxSuggestions,
        postsNotifications: Bool = true
    ) {
        self.fileURL = fileURL ?? Self.defaultFileURL
        self.maxEdits = max(1, maxEdits)
        self.maxSuggestions = max(1, maxSuggestions)
        self.postsNotifications = postsNotifications
        self.state = Self.loadFromDisk(at: self.fileURL)

        var recoveredCount = 0
        for index in state.edits.indices where state.edits[index].status == .extracting {
            state.edits[index].status = .pending
            recoveredCount += 1
        }
        if recoveredCount > 0 {
            AppLog.info("CorrectionPendingQueue recovered interrupted edits count=\(recoveredCount)")
            Self.persistToDisk(state, at: self.fileURL)
        }
    }

    func snapshot() -> AutoVocabularyQueueSnapshot {
        lock.withLock { state }
    }

    @discardableResult
    func enqueue(_ edit: CapturedCorrectionEdit) -> Bool {
        let inserted: Bool = lock.withLock {
            let beforeKey = edit.changedBefore.lowercased()
            let afterKey = edit.changedAfter.lowercased()

            if let existingIndex = state.edits.firstIndex(where: { existing in
                existing.status == .pending
                    && existing.changedBefore.lowercased() == beforeKey
                    && existing.changedAfter.lowercased() == afterKey
                    && existing.finalFragment == edit.finalFragment
            }) {
                state.edits[existingIndex].createdAt = edit.createdAt
                Self.persistToDisk(state, at: fileURL)
                return false
            }

            state.edits.append(edit)
            pruneEditsLocked()
            Self.persistToDisk(state, at: fileURL)
            return true
        }

        notifyIfNeeded()
        return inserted
    }

    func claimPendingEdits() -> [CapturedCorrectionEdit] {
        let claimed: [CapturedCorrectionEdit] = lock.withLock {
            var claimedEdits: [CapturedCorrectionEdit] = []
            for index in state.edits.indices where state.edits[index].status == .pending {
                state.edits[index].status = .extracting
                claimedEdits.append(state.edits[index])
            }
            guard !claimedEdits.isEmpty else { return [] }
            Self.persistToDisk(state, at: fileURL)
            return claimedEdits
        }

        if !claimed.isEmpty {
            notifyIfNeeded()
        }
        return claimed
    }

    func completeExtraction(
        editIDs: [UUID],
        newSuggestions: [VocabularySuggestion],
        existingEntries: [VocabularyEntry],
        summary: String
    ) {
        lock.withLock {
            let idSet = Set(editIDs)
            for index in state.edits.indices where idSet.contains(state.edits[index].id) {
                state.edits[index].status = .extracted
            }

            state.lastExtractionAt = Date()
            state.lastExtractionError = nil
            state.lastExtractionSummary = summary

            let ignoredKeys = Set(
                state.ignoredTerms
                    .map { VocabularyEntry.normalizeKey($0) }
                    .filter { !$0.isEmpty }
            )

            var existingAliasKeysByTermKey: [String: Set<String>] = [:]
            for entry in existingEntries {
                let key = entry.normalizedKey
                guard !key.isEmpty else { continue }
                var aliasKeys = existingAliasKeysByTermKey[key] ?? []
                for alias in entry.aliases {
                    let aliasKey = VocabularyEntry.normalizeKey(alias)
                    if !aliasKey.isEmpty {
                        aliasKeys.insert(aliasKey)
                    }
                }
                existingAliasKeysByTermKey[key] = aliasKeys
            }

            for rawSuggestion in newSuggestions {
                let cleanedTerm = rawSuggestion.term.trimmingCharacters(in: .whitespacesAndNewlines)
                let termKey = VocabularyEntry.normalizeKey(cleanedTerm)
                guard !cleanedTerm.isEmpty, !termKey.isEmpty else { continue }
                guard !ignoredKeys.contains(termKey) else { continue }

                let normalizedAliases = Self.normalizedAliases(rawSuggestion.aliases, excludingTermKey: termKey)

                let effectiveAliases: [String]
                if let existingAliasKeys = existingAliasKeysByTermKey[termKey] {
                    let genuinelyNewAliases = normalizedAliases.filter {
                        !existingAliasKeys.contains(VocabularyEntry.normalizeKey($0))
                    }
                    guard !genuinelyNewAliases.isEmpty else {
                        continue
                    }
                    effectiveAliases = genuinelyNewAliases
                } else {
                    effectiveAliases = normalizedAliases
                }

                let sanitizedCount = max(1, rawSuggestion.occurrenceCount)
                if let existingIndex = state.suggestions.firstIndex(where: {
                    VocabularyEntry.normalizeKey($0.term) == termKey
                }) {
                    var merged = state.suggestions[existingIndex]
                    merged.aliases = Self.normalizedAliases(
                        merged.aliases + effectiveAliases,
                        excludingTermKey: termKey
                    )
                    merged.occurrenceCount += sanitizedCount
                    merged.confidence = max(merged.confidence, rawSuggestion.confidence)
                    if merged.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       !rawSuggestion.reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    {
                        merged.reason = rawSuggestion.reason
                    }
                    if merged.evidenceBefore.isEmpty && !rawSuggestion.evidenceBefore.isEmpty {
                        merged.evidenceBefore = rawSuggestion.evidenceBefore
                    }
                    if merged.evidenceAfter.isEmpty && !rawSuggestion.evidenceAfter.isEmpty {
                        merged.evidenceAfter = rawSuggestion.evidenceAfter
                    }
                    state.suggestions[existingIndex] = merged
                } else {
                    let candidate = VocabularySuggestion(
                        id: rawSuggestion.id,
                        term: cleanedTerm,
                        aliases: effectiveAliases,
                        reason: rawSuggestion.reason,
                        confidence: rawSuggestion.confidence,
                        evidenceBefore: rawSuggestion.evidenceBefore,
                        evidenceAfter: rawSuggestion.evidenceAfter,
                        occurrenceCount: sanitizedCount,
                        createdAt: rawSuggestion.createdAt
                    )
                    state.suggestions.append(candidate)
                }
            }

            pruneSuggestionsLocked()
            Self.persistToDisk(state, at: fileURL)
        }

        notifyIfNeeded()
    }

    func failExtraction(editIDs: [UUID], error: String) {
        lock.withLock {
            let idSet = Set(editIDs)
            for index in state.edits.indices
                where idSet.contains(state.edits[index].id) && state.edits[index].status == .extracting
            {
                state.edits[index].status = .pending
            }
            state.lastExtractionError = error
            Self.persistToDisk(state, at: fileURL)
        }

        notifyIfNeeded()
    }

    @discardableResult
    func acceptSuggestion(
        id: UUID,
        editedTerm: String? = nil,
        editedAliases: [String]? = nil
    ) -> (term: String, aliases: [String])? {
        let accepted: (term: String, aliases: [String])? = lock.withLock {
            guard let index = state.suggestions.firstIndex(where: { $0.id == id }) else {
                return nil
            }
            let suggestion = state.suggestions[index]
            let finalTerm = (editedTerm ?? suggestion.term).trimmingCharacters(in: .whitespacesAndNewlines)
            let termKey = VocabularyEntry.normalizeKey(finalTerm)
            guard !finalTerm.isEmpty, !termKey.isEmpty else {
                return nil
            }
            let finalAliases = Self.normalizedAliases(
                editedAliases ?? suggestion.aliases,
                excludingTermKey: termKey
            )
            state.suggestions.remove(at: index)
            Self.persistToDisk(state, at: fileURL)
            return (term: finalTerm, aliases: finalAliases)
        }

        if accepted != nil {
            notifyIfNeeded()
        }
        return accepted
    }

    func recordAutoLearnedExtraction(
        editIDs: [UUID],
        learnedItems: [VocabularySuggestion],
        summary: String
    ) {
        lock.withLock {
            let idSet = Set(editIDs)
            for index in state.edits.indices where idSet.contains(state.edits[index].id) {
                state.edits[index].status = .extracted
            }

            state.lastExtractionAt = Date()
            state.lastExtractionError = nil
            state.lastExtractionSummary = summary

            for item in learnedItems {
                let cleanedTerm = item.term.trimmingCharacters(in: .whitespacesAndNewlines)
                let termKey = VocabularyEntry.normalizeKey(cleanedTerm)
                guard !cleanedTerm.isEmpty, !termKey.isEmpty else { continue }
                let normalizedAliases = Self.normalizedAliases(item.aliases, excludingTermKey: termKey)

                if let existingIndex = state.recentLearned.firstIndex(where: {
                    VocabularyEntry.normalizeKey($0.term) == termKey
                }) {
                    var merged = state.recentLearned[existingIndex]
                    merged.aliases = Self.normalizedAliases(
                        merged.aliases + normalizedAliases,
                        excludingTermKey: termKey
                    )
                    merged.occurrenceCount += max(1, item.occurrenceCount)
                    merged.confidence = max(merged.confidence, item.confidence)
                    merged.createdAt = Date()
                    state.recentLearned[existingIndex] = merged
                } else {
                    state.recentLearned.append(
                        VocabularySuggestion(
                            id: item.id,
                            term: cleanedTerm,
                            aliases: normalizedAliases,
                            reason: item.reason,
                            confidence: item.confidence,
                            evidenceBefore: item.evidenceBefore,
                            evidenceAfter: item.evidenceAfter,
                            occurrenceCount: max(1, item.occurrenceCount),
                            createdAt: item.createdAt
                        )
                    )
                }
            }

            if state.recentLearned.count > maxSuggestions {
                state.recentLearned.removeFirst(state.recentLearned.count - maxSuggestions)
            }
            Self.persistToDisk(state, at: fileURL)
        }

        notifyIfNeeded()
    }

    func addIgnoredTerm(_ term: String) {
        let key = VocabularyEntry.normalizeKey(term)
        guard !key.isEmpty else { return }

        let changed: Bool = lock.withLock {
            var didChange = false
            if !state.ignoredTerms.contains(where: { VocabularyEntry.normalizeKey($0) == key }) {
                state.ignoredTerms.append(key)
                didChange = true
            }
            let prevRecentCount = state.recentLearned.count
            state.recentLearned.removeAll { VocabularyEntry.normalizeKey($0.term) == key }
            if state.recentLearned.count != prevRecentCount {
                didChange = true
            }
            let prevSuggestionCount = state.suggestions.count
            state.suggestions.removeAll { VocabularyEntry.normalizeKey($0.term) == key }
            if state.suggestions.count != prevSuggestionCount {
                didChange = true
            }
            if didChange {
                Self.persistToDisk(state, at: fileURL)
            }
            return didChange
        }

        if changed {
            notifyIfNeeded()
        }
    }

    func removeIgnoredTerm(_ term: String) {
        let key = VocabularyEntry.normalizeKey(term)
        guard !key.isEmpty else { return }

        let changed: Bool = lock.withLock {
            let before = state.ignoredTerms.count
            state.ignoredTerms.removeAll { VocabularyEntry.normalizeKey($0) == key }
            guard state.ignoredTerms.count != before else { return false }
            Self.persistToDisk(state, at: fileURL)
            return true
        }

        if changed {
            notifyIfNeeded()
        }
    }

    func clearRecentLearned() {
        let changed: Bool = lock.withLock {
            guard !state.recentLearned.isEmpty else { return false }
            state.recentLearned.removeAll()
            Self.persistToDisk(state, at: fileURL)
            return true
        }

        if changed {
            notifyIfNeeded()
        }
    }

    func ignoreSuggestion(id: UUID) {
        let changed: Bool = lock.withLock {
            guard let index = state.suggestions.firstIndex(where: { $0.id == id }) else {
                return false
            }
            let removed = state.suggestions.remove(at: index)
            let key = VocabularyEntry.normalizeKey(removed.term)
            if !key.isEmpty && !state.ignoredTerms.contains(where: { VocabularyEntry.normalizeKey($0) == key }) {
                state.ignoredTerms.append(key)
            }
            Self.persistToDisk(state, at: fileURL)
            return true
        }

        if changed {
            notifyIfNeeded()
        }
    }

    func deleteEdit(id: UUID) {
        let changed: Bool = lock.withLock {
            let beforeCount = state.edits.count
            state.edits.removeAll { $0.id == id }
            guard state.edits.count != beforeCount else { return false }
            Self.persistToDisk(state, at: fileURL)
            return true
        }

        if changed {
            notifyIfNeeded()
        }
    }

    func clearPendingEdits() {
        let changed: Bool = lock.withLock {
            let beforeCount = state.edits.count
            state.edits.removeAll { $0.status == .pending }
            guard state.edits.count != beforeCount else { return false }
            Self.persistToDisk(state, at: fileURL)
            return true
        }

        if changed {
            notifyIfNeeded()
        }
    }

    func clearSuggestions() {
        let changed: Bool = lock.withLock {
            guard !state.suggestions.isEmpty else { return false }
            state.suggestions.removeAll()
            Self.persistToDisk(state, at: fileURL)
            return true
        }

        if changed {
            notifyIfNeeded()
        }
    }

    func clearIgnoredTerms() {
        let changed: Bool = lock.withLock {
            guard !state.ignoredTerms.isEmpty else { return false }
            state.ignoredTerms.removeAll()
            Self.persistToDisk(state, at: fileURL)
            return true
        }

        if changed {
            notifyIfNeeded()
        }
    }

    private func pruneEditsLocked() {
        while state.edits.count > maxEdits {
            if let oldestCompletedIndex = oldestIndex(matching: {
                $0.status == .extracted || $0.status == .skipped
            }) {
                state.edits.remove(at: oldestCompletedIndex)
            } else if let oldestPendingIndex = oldestIndex(matching: {
                $0.status == .pending
            }) {
                state.edits.remove(at: oldestPendingIndex)
            } else if let oldestAnyIndex = oldestIndex(matching: { _ in true }) {
                state.edits.remove(at: oldestAnyIndex)
            } else {
                break
            }
        }
    }

    private func oldestIndex(matching predicate: (CapturedCorrectionEdit) -> Bool) -> Int? {
        var bestIndex: Int?
        var bestDate: Date?
        for (index, edit) in state.edits.enumerated() where predicate(edit) {
            if let currentBest = bestDate {
                if edit.createdAt < currentBest {
                    bestDate = edit.createdAt
                    bestIndex = index
                }
            } else {
                bestDate = edit.createdAt
                bestIndex = index
            }
        }
        return bestIndex
    }

    private func pruneSuggestionsLocked() {
        while state.suggestions.count > maxSuggestions {
            var oldestIndex = 0
            for index in 1..<state.suggestions.count {
                if state.suggestions[index].createdAt < state.suggestions[oldestIndex].createdAt {
                    oldestIndex = index
                }
            }
            state.suggestions.remove(at: oldestIndex)
        }
    }

    private func notifyIfNeeded() {
        guard postsNotifications else { return }
        NotificationCenter.default.post(name: .douvoAutoVocabularyQueueDidChange, object: self)
    }

    private static func normalizedAliases(_ aliases: [String], excludingTermKey termKey: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for alias in aliases {
            let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = VocabularyEntry.normalizeKey(trimmed)
            guard !key.isEmpty, key != termKey, !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(trimmed)
        }
        return result
    }

    private static func loadFromDisk(at url: URL) -> AutoVocabularyQueueSnapshot {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return AutoVocabularyQueueSnapshot()
        }
        do {
            let data = try Data(contentsOf: url)
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            return try decoder.decode(AutoVocabularyQueueSnapshot.self, from: data)
        } catch {
            AppLog.error("CorrectionPendingQueue load failed error=\(error.localizedDescription)")
            return AutoVocabularyQueueSnapshot()
        }
    }

    private static func persistToDisk(_ snapshot: AutoVocabularyQueueSnapshot, at url: URL) {
        do {
            let directory = url.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {
            AppLog.error("CorrectionPendingQueue persist failed error=\(error.localizedDescription)")
        }
    }
}
