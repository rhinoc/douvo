import Foundation

/// A single structured entry parsed from the user's vocabulary text.
///
/// Supported line formats (100% backward compatible with plain comma/newline term lists):
/// - Plain terms (single or separated by `,`, `，`, `、`, `;`, `；`):
///     `Douvo, Qwen3-ASR, 繁齐`
/// - Explicit mishearing alias mappings (one rule per line, using `=>` or `->`):
///     `pray => pre`
///     `pray, 背 => pre`
///     `凡齐 -> 繁齐`
/// - Optional app scope headers (case-insensitive substring or bundle ID match):
///     `[com.tencent.xinWeChat]` or `[WeChat]` or `[global]` / `[*]`
struct VocabularyLexiconEntry: Equatable, Hashable, Sendable {
    let target: String
    let aliases: [String]
    let appScope: String?
}

struct VocabularyAliasRule: Equatable, Hashable, Sendable {
    let alias: String
    let target: String
    let appScope: String?
}

struct VocabularyUsageStat: Codable, Equatable, Sendable {
    var hitCount: Int
    var lastUsedAt: TimeInterval
}

final class VocabularyUsageStore: @unchecked Sendable {
    static let shared = VocabularyUsageStore()

    private static let storageKey = "vocabulary.usageStats.v1"
    private static let maxTrackedTerms = 500

    private let defaults: UserDefaults
    private let storageKey: String
    private let lock = NSLock()
    private var stats: [String: VocabularyUsageStat]

    init(
        defaults: UserDefaults = .standard,
        storageKey: String = VocabularyUsageStore.storageKey
    ) {
        self.defaults = defaults
        self.storageKey = storageKey
        if let data = defaults.data(forKey: storageKey),
           let decoded = try? JSONDecoder().decode([String: VocabularyUsageStat].self, from: data) {
            self.stats = decoded
        } else {
            self.stats = [:]
        }
    }

    func stat(for target: String) -> VocabularyUsageStat? {
        let key = target.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        return lock.withLock { stats[key] }
    }

    func snapshot() -> [String: VocabularyUsageStat] {
        lock.withLock { stats }
    }

    func recordHits(_ targets: [String], now: TimeInterval = Date().timeIntervalSince1970) {
        let keys = targets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !keys.isEmpty else { return }

        let encoded: Data? = lock.withLock {
            for key in keys {
                var current = stats[key] ?? VocabularyUsageStat(hitCount: 0, lastUsedAt: now)
                current.hitCount += 1
                current.lastUsedAt = max(current.lastUsedAt, now)
                stats[key] = current
            }
            if stats.count > Self.maxTrackedTerms {
                let sortedKeys = stats.sorted { lhs, rhs in
                    if lhs.value.hitCount != rhs.value.hitCount {
                        return lhs.value.hitCount > rhs.value.hitCount
                    }
                    return lhs.value.lastUsedAt > rhs.value.lastUsedAt
                }
                stats = Dictionary(uniqueKeysWithValues: sortedKeys.prefix(Self.maxTrackedTerms).map { ($0.key, $0.value) })
            }
            return try? JSONEncoder().encode(stats)
        }
        if let encoded {
            defaults.set(encoded, forKey: storageKey)
        }
    }

    func reset() {
        lock.withLock {
            stats.removeAll()
        }
        defaults.removeObject(forKey: storageKey)
    }
}

enum VocabularyLexicon {
    private static let ruleSeparators = CharacterSet(charactersIn: ";；")
    private static let plainSeparators = CharacterSet(charactersIn: ",，、")
    private static let aliasSeparators = CharacterSet(charactersIn: ",，、|")

    /// Parses raw vocabulary text into structured entries while remaining fully backward-compatible
    /// with flat comma/newline-separated word lists.
    static func parseEntries(from rawValue: String) -> [VocabularyLexiconEntry] {
        var entries: [VocabularyLexiconEntry] = []
        var currentScope: String? = nil

        for rawLine in rawValue.components(separatedBy: .newlines) {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { continue }
            if line.hasPrefix("#") || line.hasPrefix("//") {
                continue
            }

            if line.hasPrefix("["), line.hasSuffix("]"), line.count >= 3 {
                let inner = String(line.dropFirst().dropLast())
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let lowered = inner.lowercased()
                if inner.isEmpty || lowered == "global" || lowered == "*" || lowered == "all" {
                    currentScope = nil
                } else {
                    currentScope = inner
                }
                continue
            }

            // Semicolons split distinct rules/terms on a single line (helpful for CLI --vocabulary),
            // while commas/pipes inside a rule separate multiple aliases for one `a, b => target` rule.
            for rawSegment in line.components(separatedBy: ruleSeparators) {
                let segment = rawSegment.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !segment.isEmpty else { continue }

                if let mapping = parseAliasMappingLine(segment, appScope: currentScope) {
                    entries.append(mapping)
                    continue
                }

                let terms = segment
                    .components(separatedBy: plainSeparators)
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                for term in terms {
                    entries.append(VocabularyLexiconEntry(target: term, aliases: [], appScope: currentScope))
                }
            }
        }

        return entries
    }

    private static func parseAliasMappingLine(
        _ line: String,
        appScope: String?
    ) -> VocabularyLexiconEntry? {
        let delimiter: String
        if line.contains("=>") {
            delimiter = "=>"
        } else if line.contains("->") {
            delimiter = "->"
        } else if line.contains("→") {
            delimiter = "→"
        } else {
            return nil
        }

        guard let range = line.range(of: delimiter) else { return nil }
        let left = String(line[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        let right = String(line[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !left.isEmpty, !right.isEmpty else { return nil }

        let aliases = left
            .components(separatedBy: aliasSeparators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && $0.caseInsensitiveCompare(right) != .orderedSame }
        guard !aliases.isEmpty else {
            return VocabularyLexiconEntry(target: right, aliases: [], appScope: appScope)
        }
        return VocabularyLexiconEntry(target: right, aliases: aliases, appScope: appScope)
    }

    static func scopeMatches(_ scope: String?, activeAppBundleID: String) -> Bool {
        guard let scope, !scope.isEmpty else { return true }
        let bundle = activeAppBundleID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !bundle.isEmpty else { return false }
        let normalizedScope = scope.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return bundle == normalizedScope || bundle.contains(normalizedScope)
    }

    /// Returns unique target terms only (NEVER mishearing aliases), ranked for ASR hotword biasing:
    /// app-scoped matches first, then higher usage frequency, then more recently used, then definition order.
    static func rankedASRHotwords(
        from rawValue: String,
        activeAppBundleID: String = "",
        usageStats: [String: VocabularyUsageStat]? = nil,
        limit: Int? = nil
    ) -> [String] {
        let entries = parseEntries(from: rawValue)
        guard !entries.isEmpty else { return [] }

        let resolvedStats = usageStats ?? VocabularyUsageStore.shared.snapshot()

        struct Candidate {
            let target: String
            let isAppScopedMatch: Bool
            let hitCount: Int
            let lastUsedAt: TimeInterval
            let firstIndex: Int
        }

        var byKey: [String: Candidate] = [:]
        for (idx, entry) in entries.enumerated() {
            guard scopeMatches(entry.appScope, activeAppBundleID: activeAppBundleID) else {
                continue
            }
            let key = entry.target.lowercased()
            let isScoped = entry.appScope != nil
            let stat = resolvedStats[key]
            if let existing = byKey[key] {
                if isScoped && !existing.isAppScopedMatch {
                    byKey[key] = Candidate(
                        target: entry.target,
                        isAppScopedMatch: true,
                        hitCount: existing.hitCount,
                        lastUsedAt: existing.lastUsedAt,
                        firstIndex: existing.firstIndex
                    )
                }
            } else {
                byKey[key] = Candidate(
                    target: entry.target,
                    isAppScopedMatch: isScoped,
                    hitCount: stat?.hitCount ?? 0,
                    lastUsedAt: stat?.lastUsedAt ?? 0,
                    firstIndex: idx
                )
            }
        }

        let sorted = byKey.values.sorted { lhs, rhs in
            if lhs.isAppScopedMatch != rhs.isAppScopedMatch {
                return lhs.isAppScopedMatch && !rhs.isAppScopedMatch
            }
            if lhs.hitCount != rhs.hitCount {
                return lhs.hitCount > rhs.hitCount
            }
            if lhs.lastUsedAt != rhs.lastUsedAt {
                return lhs.lastUsedAt > rhs.lastUsedAt
            }
            return lhs.firstIndex < rhs.firstIndex
        }

        let words = sorted.map(\.target)
        if let limit, limit > 0, words.count > limit {
            return Array(words.prefix(limit))
        }
        return words
    }

    /// Returns all unique target terms in definition order (regardless of app scope) for
    /// flat lexicon synchronization (e.g. Android personal lexicon, Bage Shuo hot words).
    static func targetWords(from rawValue: String) -> [String] {
        var seen = Set<String>()
        var result: [String] = []
        for entry in parseEntries(from: rawValue) {
            let key = entry.target.lowercased()
            if seen.insert(key).inserted {
                result.append(entry.target)
            }
        }
        return result
    }

    /// Returns explicit `alias => target` rules applicable to the active app, ordered with
    /// app-scoped rules first and longer aliases first to avoid partial CJK/phrase clobbering.
    static func explicitAliasRules(
        from rawValue: String,
        activeAppBundleID: String = ""
    ) -> [VocabularyAliasRule] {
        var seen = Set<String>()
        var rules: [VocabularyAliasRule] = []
        for entry in parseEntries(from: rawValue) {
            guard !entry.aliases.isEmpty else { continue }
            guard scopeMatches(entry.appScope, activeAppBundleID: activeAppBundleID) else {
                continue
            }
            for alias in entry.aliases {
                let dedupeKey = "\(alias.lowercased())\u{1F}\(entry.target.lowercased())"
                guard seen.insert(dedupeKey).inserted else { continue }
                rules.append(VocabularyAliasRule(alias: alias, target: entry.target, appScope: entry.appScope))
            }
        }
        return rules.sorted { lhs, rhs in
            let lhsScoped = lhs.appScope != nil
            let rhsScoped = rhs.appScope != nil
            if lhsScoped != rhsScoped {
                return lhsScoped && !rhsScoped
            }
            if lhs.alias.count != rhs.alias.count {
                return lhs.alias.count > rhs.alias.count
            }
            return lhs.alias < rhs.alias
        }
    }

    /// Applies explicit `alias => target` replacements deterministically (Voxt `DictionaryMatcher` style):
    /// - Pure ASCII/Latin aliases match whole words case-insensitively (tolerating whitespace splits).
    /// - CJK / mixed aliases match by substring, longest alias first.
    static func applyExplicitAliases(
        to text: String,
        vocabulary: String,
        activeAppBundleID: String = ""
    ) -> (text: String, matchedTargets: [String]) {
        let rules = explicitAliasRules(from: vocabulary, activeAppBundleID: activeAppBundleID)
        return applyExplicitAliases(to: text, rules: rules)
    }

    static func applyExplicitAliases(
        to text: String,
        rules: [VocabularyAliasRule]
    ) -> (text: String, matchedTargets: [String]) {
        guard !text.isEmpty, !rules.isEmpty else {
            return (text, [])
        }

        var updated = text
        var matchedTargets: [String] = []

        for rule in rules {
            guard let regex = makeAliasRegex(for: rule.alias) else { continue }
            let range = NSRange(updated.startIndex..<updated.endIndex, in: updated)
            guard regex.firstMatch(in: updated, options: [], range: range) != nil else { continue }
            let escapedTarget = NSRegularExpression.escapedTemplate(for: rule.target)
            let replaced = regex.stringByReplacingMatches(
                in: updated,
                options: [],
                range: range,
                withTemplate: escapedTarget
            )
            if replaced != updated {
                updated = replaced
                matchedTargets.append(rule.target)
            }
        }

        return (updated, matchedTargets)
    }

    static func makeAliasRegex(for alias: String) -> NSRegularExpression? {
        let trimmed = alias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let isASCIIWord = trimmed.unicodeScalars.allSatisfy { $0.isASCII }
        if isASCIIWord {
            let tokens = trimmed
                .split(whereSeparator: { $0.isWhitespace })
                .map { NSRegularExpression.escapedPattern(for: String($0)) }
            guard !tokens.isEmpty else { return nil }
            let body = tokens.joined(separator: "\\s+")
            let startsWithWordChar = trimmed.unicodeScalars.first.map { CharacterSet.alphanumerics.contains($0) || $0 == "_" } ?? false
            let endsWithWordChar = trimmed.unicodeScalars.last.map { CharacterSet.alphanumerics.contains($0) || $0 == "_" } ?? false
            let prefix = startsWithWordChar ? "(?<![A-Za-z0-9_])" : ""
            let suffix = endsWithWordChar ? "(?![A-Za-z0-9_])" : ""
            return try? NSRegularExpression(
                pattern: "\(prefix)\(body)\(suffix)",
                options: [.caseInsensitive]
            )
        } else {
            let escaped = NSRegularExpression.escapedPattern(for: trimmed)
            return try? NSRegularExpression(pattern: escaped, options: [.caseInsensitive])
        }
    }

    /// Scans a final transcript for occurrences of configured target words so frequently spoken
    /// terms naturally climb in ASR hotword priority over time.
    static func matchedTargetWords(
        in transcript: String,
        vocabulary: String,
        activeAppBundleID: String = ""
    ) -> [String] {
        guard !transcript.isEmpty else { return [] }
        let targets = rankedASRHotwords(
            from: vocabulary,
            activeAppBundleID: activeAppBundleID
        )
        guard !targets.isEmpty else { return [] }
        let lowerTranscript = transcript.lowercased()
        return targets.filter { target in
            let lower = target.lowercased()
            guard lowerTranscript.contains(lower) else { return false }
            if target.unicodeScalars.allSatisfy({ $0.isASCII }) {
                guard let regex = makeAliasRegex(for: target) else { return false }
                let range = NSRange(transcript.startIndex..<transcript.endIndex, in: transcript)
                return regex.firstMatch(in: transcript, options: [], range: range) != nil
            }
            return true
        }
    }
}
