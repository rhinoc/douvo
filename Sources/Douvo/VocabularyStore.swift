import Foundation

extension Notification.Name {
    static let douvoVocabularyDidChange = Notification.Name("douvo.vocabularyDidChange")
}

enum VocabularyEntrySource: String, Codable, Sendable, Equatable {
    case manual
    case autoLearned
    case imported
}

struct VocabularyEntry: Codable, Hashable, Identifiable, Sendable {
    var term: String
    var aliases: [String]
    var source: VocabularyEntrySource
    var createdAt: Date
    var updatedAt: Date

    var id: String { normalizedKey }

    var normalizedKey: String { Self.normalizeKey(term) }

    var serializedLine: String {
        if aliases.isEmpty {
            return term
        }
        return "\(term) <= \(aliases.joined(separator: ", "))"
    }

    init(
        term: String,
        aliases: [String] = [],
        source: VocabularyEntrySource = .manual,
        createdAt: Date = Date(),
        updatedAt: Date = Date()
    ) {
        var cleanedTerm = term.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanedTerm.hasPrefix("- ") {
            cleanedTerm = String(cleanedTerm.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        self.term = cleanedTerm
        self.aliases = Self.normalizedAliases(aliases, excludingTerm: cleanedTerm)
        self.source = source
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    static func normalizeKey(_ value: String) -> String {
        value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    static func normalizedAliases(_ aliases: [String], excludingTerm term: String) -> [String] {
        let termKey = normalizeKey(term)
        var seen = Set<String>()
        var result: [String] = []
        for alias in aliases {
            let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let key = normalizeKey(trimmed)
            guard key != termKey, !seen.contains(key) else { continue }
            seen.insert(key)
            result.append(trimmed)
        }
        return result
    }

    private static let aliasSeparators = CharacterSet(charactersIn: ",，、;；")

    static func parseLine(
        _ line: String,
        defaultSource: VocabularyEntrySource = .manual
    ) -> VocabularyEntry? {
        var cleaned = line.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("-") {
            cleaned = String(cleaned.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        guard !cleaned.isEmpty else { return nil }

        let term: String
        let aliases: [String]
        if let range = cleaned.range(of: "<=") {
            term = String(cleaned[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let right = String(cleaned[range.upperBound...])
            aliases = right.components(separatedBy: aliasSeparators)
        } else if let range = cleaned.range(of: "=>") {
            let left = String(cleaned[..<range.lowerBound])
            term = String(cleaned[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            aliases = left.components(separatedBy: aliasSeparators)
        } else {
            term = cleaned
            aliases = []
        }

        let entry = VocabularyEntry(term: term, aliases: aliases, source: defaultSource)
        return entry.term.isEmpty ? nil : entry
    }
}

enum VocabularyStore {
    private static let structuredEntriesKey = "vocabulary.structuredEntries.v1"
    private static let legacyVocabularyKey = "localLLM.vocabulary"
    private static let plainSeparators = CharacterSet(charactersIn: ",，、;；")

    static func parseEntries(
        from rawText: String,
        defaultSource: VocabularyEntrySource = .manual
    ) -> [VocabularyEntry] {
        var parsed: [VocabularyEntry] = []
        for rawLine in rawText.split(whereSeparator: \.isNewline) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.contains("<=") || line.contains("=>") {
                if let entry = VocabularyEntry.parseLine(line, defaultSource: defaultSource) {
                    parsed.append(entry)
                }
            } else {
                for segment in line.components(separatedBy: plainSeparators) {
                    if let entry = VocabularyEntry.parseLine(segment, defaultSource: defaultSource) {
                        parsed.append(entry)
                    }
                }
            }
        }
        return mergeDuplicates(parsed)
    }

    static func canonicalTerms(from rawText: String) -> [String] {
        parseEntries(from: rawText).map(\.term)
    }

    static func serializedVocabulary(from entries: [VocabularyEntry]) -> String {
        entries.map(\.serializedLine).joined(separator: "\n")
    }

    static func entries(defaults: UserDefaults = .standard) -> [VocabularyEntry] {
        let storedEntries: [VocabularyEntry]?
        if let data = defaults.data(forKey: structuredEntriesKey),
           let decoded = try? JSONDecoder().decode([VocabularyEntry].self, from: data) {
            storedEntries = mergeDuplicates(decoded)
        } else {
            storedEntries = nil
        }

        let hasLegacyObject = defaults.object(forKey: legacyVocabularyKey) != nil
        guard hasLegacyObject else {
            return storedEntries ?? []
        }

        let legacyText = defaults.string(forKey: legacyVocabularyKey) ?? ""
        let legacyEntries = parseEntries(from: legacyText, defaultSource: .manual)
        guard let storedEntries else {
            return legacyEntries
        }

        if legacyEntries.isEmpty {
            return []
        }

        let storedByKey = Dictionary(
            uniqueKeysWithValues: storedEntries.map { ($0.normalizedKey, $0) }
        )

        return legacyEntries.map { legacyEntry in
            guard let stored = storedByKey[legacyEntry.normalizedKey] else {
                return legacyEntry
            }
            return VocabularyEntry(
                term: legacyEntry.term,
                aliases: stored.aliases + legacyEntry.aliases,
                source: stored.source,
                createdAt: stored.createdAt,
                updatedAt: stored.updatedAt
            )
        }
    }

    static func saveEntries(_ entries: [VocabularyEntry], defaults: UserDefaults = .standard) {
        let deduped = mergeDuplicates(entries)
        if let data = try? JSONEncoder().encode(deduped) {
            defaults.set(data, forKey: structuredEntriesKey)
        }
        defaults.set(serializedVocabulary(from: deduped), forKey: legacyVocabularyKey)

        if defaults === UserDefaults.standard {
            BageshuoVocabularyStore.invalidateEffectiveVocabularyCache()
            NotificationCenter.default.post(name: .douvoVocabularyDidChange, object: nil)
        }
    }

    @discardableResult
    static func upsert(
        term: String,
        aliases: [String] = [],
        source: VocabularyEntrySource = .manual,
        defaults: UserDefaults = .standard
    ) -> [VocabularyEntry] {
        let incoming = VocabularyEntry(term: term, aliases: aliases, source: source)
        var current = entries(defaults: defaults)
        guard !incoming.term.isEmpty else { return current }

        let now = Date()
        if let index = current.firstIndex(where: { $0.normalizedKey == incoming.normalizedKey }) {
            var existing = current[index]
            if source == .manual {
                existing.term = incoming.term
                existing.source = .manual
            }
            existing.aliases = VocabularyEntry.normalizedAliases(
                existing.aliases + incoming.aliases,
                excludingTerm: existing.term
            )
            existing.updatedAt = now
            current[index] = existing
        } else {
            current.append(incoming)
        }

        let normalized = mergeDuplicates(current)
        saveEntries(normalized, defaults: defaults)
        return normalized
    }

    @discardableResult
    static func update(
        originalTerm: String,
        term: String,
        aliases: [String],
        defaults: UserDefaults = .standard
    ) -> [VocabularyEntry] {
        var current = entries(defaults: defaults)
        let originalKey = VocabularyEntry.normalizeKey(originalTerm)
        guard let existingIndex = current.firstIndex(where: { $0.normalizedKey == originalKey }) else {
            return current
        }

        let existing = current[existingIndex]
        let now = Date()
        let updated = VocabularyEntry(
            term: term,
            aliases: aliases,
            source: existing.source,
            createdAt: existing.createdAt,
            updatedAt: now
        )

        if updated.term.isEmpty {
            current.remove(at: existingIndex)
        } else if let collisionIndex = current.firstIndex(where: {
            $0.normalizedKey == updated.normalizedKey && $0.normalizedKey != originalKey
        }) {
            var target = current[collisionIndex]
            target.aliases = VocabularyEntry.normalizedAliases(
                target.aliases + updated.aliases,
                excludingTerm: target.term
            )
            target.updatedAt = now
            current[collisionIndex] = target
            current.remove(at: existingIndex)
        } else {
            current[existingIndex] = updated
        }

        let normalized = mergeDuplicates(current)
        saveEntries(normalized, defaults: defaults)
        return normalized
    }

    @discardableResult
    static func remove(term: String, defaults: UserDefaults = .standard) -> [VocabularyEntry] {
        let key = VocabularyEntry.normalizeKey(term)
        var current = entries(defaults: defaults)
        current.removeAll { $0.normalizedKey == key }
        saveEntries(current, defaults: defaults)
        return current
    }

    static func contains(term: String, defaults: UserDefaults = .standard) -> Bool {
        let key = VocabularyEntry.normalizeKey(term)
        guard !key.isEmpty else { return false }
        return entries(defaults: defaults).contains { $0.normalizedKey == key }
    }

    private static func mergeDuplicates(_ entries: [VocabularyEntry]) -> [VocabularyEntry] {
        var merged: [VocabularyEntry] = []
        var indexByKey: [String: Int] = [:]

        for rawEntry in entries {
            let entry = VocabularyEntry(
                term: rawEntry.term,
                aliases: rawEntry.aliases,
                source: rawEntry.source,
                createdAt: rawEntry.createdAt,
                updatedAt: rawEntry.updatedAt
            )
            let key = entry.normalizedKey
            guard !key.isEmpty else { continue }

            if let existingIndex = indexByKey[key] {
                var existing = merged[existingIndex]
                existing.aliases = VocabularyEntry.normalizedAliases(
                    existing.aliases + entry.aliases,
                    excludingTerm: existing.term
                )
                if entry.updatedAt > existing.updatedAt {
                    existing.updatedAt = entry.updatedAt
                }
                merged[existingIndex] = existing
            } else {
                indexByKey[key] = merged.count
                merged.append(entry)
            }
        }

        return merged
    }
}
