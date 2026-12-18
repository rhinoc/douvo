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
    var firstSeenAt: TimeInterval?

    init(hitCount: Int, lastUsedAt: TimeInterval, firstSeenAt: TimeInterval? = nil) {
        self.hitCount = hitCount
        self.lastUsedAt = lastUsedAt
        self.firstSeenAt = firstSeenAt
    }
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
                var current = stats[key] ?? VocabularyUsageStat(hitCount: 0, lastUsedAt: now, firstSeenAt: now)
                current.hitCount += 1
                current.lastUsedAt = max(current.lastUsedAt, now)
                if current.firstSeenAt == nil {
                    current.firstSeenAt = now
                }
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

    /// Marks newly added vocabulary terms with `firstSeenAt = now` so they receive a temporary
    /// new-term warmup slot in ASR hotword budgets instead of starving behind older high-hit terms.
    func registerAddedTerms(_ targets: [String], now: TimeInterval = Date().timeIntervalSince1970) {
        let keys = targets
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
            .filter { !$0.isEmpty }
        guard !keys.isEmpty else { return }

        let encoded: Data? = lock.withLock {
            var changed = false
            for key in keys where stats[key] == nil {
                stats[key] = VocabularyUsageStat(hitCount: 0, lastUsedAt: 0, firstSeenAt: now)
                changed = true
            }
            guard changed else { return nil }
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
    /// 1. Context-matched terms (appearing in active window title / selection / recent dictation)
    /// 2. App-scoped matches
    /// 3. New-term warmup slots (recently added terms with 0 hits so >80 vocabularies don't starve new words)
    /// 4. Higher usage frequency -> more recently used -> definition order
    static func rankedASRHotwords(
        from rawValue: String,
        activeAppBundleID: String = "",
        contextText: String = "",
        usageStats: [String: VocabularyUsageStat]? = nil,
        limit: Int? = nil,
        now: TimeInterval = Date().timeIntervalSince1970,
        newTermWindowSeconds: TimeInterval = 7 * 86_400,
        newTermReservedSlots: Int = 15
    ) -> [String] {
        let entries = parseEntries(from: rawValue)
        guard !entries.isEmpty else { return [] }

        let resolvedStats = usageStats ?? VocabularyUsageStore.shared.snapshot()
        let lowerContext = contextText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        struct Candidate {
            let target: String
            let matchesContext: Bool
            let isAppScopedMatch: Bool
            let isNewWarmup: Bool
            let hitCount: Int
            let lastUsedAt: TimeInterval
            let firstSeenAt: TimeInterval
            let firstIndex: Int
        }

        func termMatchesContext(_ target: String) -> Bool {
            guard !lowerContext.isEmpty else { return false }
            let lowerTarget = target.lowercased()
            guard !lowerTarget.isEmpty else { return false }
            if target.unicodeScalars.allSatisfy({ $0.isASCII }) {
                guard lowerTarget.count >= 2, lowerContext.contains(lowerTarget) else { return false }
                if lowerTarget.count >= 4 {
                    return true
                }
                // Short ASCII terms (2-3 chars like "pre", "PR", "MLX"): require word boundary.
                guard let regex = makeAliasRegex(for: target) else { return false }
                let range = NSRange(contextText.startIndex..<contextText.endIndex, in: contextText)
                return regex.firstMatch(in: contextText, options: [], range: range) != nil
            }
            return lowerContext.contains(lowerTarget)
        }

        var byKey: [String: Candidate] = [:]
        for (idx, entry) in entries.enumerated() {
            guard scopeMatches(entry.appScope, activeAppBundleID: activeAppBundleID) else {
                continue
            }
            let key = entry.target.lowercased()
            let isScoped = entry.appScope != nil
            let stat = resolvedStats[key]
            let hitCount = stat?.hitCount ?? 0
            let lastUsedAt = stat?.lastUsedAt ?? 0
            let firstSeenAt = stat?.firstSeenAt ?? 0
            let isNew = hitCount == 0 && firstSeenAt > 0 && (now - firstSeenAt) <= newTermWindowSeconds
            let inContext = termMatchesContext(entry.target)

            if let existing = byKey[key] {
                if (isScoped && !existing.isAppScopedMatch) || (inContext && !existing.matchesContext) {
                    byKey[key] = Candidate(
                        target: entry.target,
                        matchesContext: existing.matchesContext || inContext,
                        isAppScopedMatch: existing.isAppScopedMatch || isScoped,
                        isNewWarmup: existing.isNewWarmup || isNew,
                        hitCount: existing.hitCount,
                        lastUsedAt: existing.lastUsedAt,
                        firstSeenAt: existing.firstSeenAt,
                        firstIndex: existing.firstIndex
                    )
                }
            } else {
                byKey[key] = Candidate(
                    target: entry.target,
                    matchesContext: inContext,
                    isAppScopedMatch: isScoped,
                    isNewWarmup: isNew,
                    hitCount: hitCount,
                    lastUsedAt: lastUsedAt,
                    firstSeenAt: firstSeenAt,
                    firstIndex: idx
                )
            }
        }

        let baseCompare: (Candidate, Candidate) -> Bool = { lhs, rhs in
            if lhs.matchesContext != rhs.matchesContext {
                return lhs.matchesContext && !rhs.matchesContext
            }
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

        let allCandidates = Array(byKey.values)
        guard let limit, limit > 0, allCandidates.count > limit else {
            return allCandidates.sorted(by: baseCompare).map(\.target)
        }

        // Structured quota when vocabulary exceeds `limit`: guarantees context hits, app-scoped
        // terms, and newly added terms are never starved by older high-frequency terms.
        var selected: [Candidate] = []
        var pickedKeys = Set<String>()
        selected.reserveCapacity(limit)

        func take(from pool: [Candidate], maxCount: Int) {
            guard maxCount > 0, selected.count < limit else { return }
            var taken = 0
            for item in pool {
                if selected.count >= limit || taken >= maxCount { break }
                let key = item.target.lowercased()
                if pickedKeys.insert(key).inserted {
                    selected.append(item)
                    taken += 1
                }
            }
        }

        // Tier 0: Context-matched terms (window title / selection / recent dictation).
        let contextPool = allCandidates.filter(\.matchesContext).sorted(by: baseCompare)
        take(from: contextPool, maxCount: limit)

        // Tier 1: App-scoped terms (reserve up to 20 slots).
        let appScopedPool = allCandidates.filter(\.isAppScopedMatch).sorted(by: baseCompare)
        take(from: appScopedPool, maxCount: min(20, limit - selected.count))

        // Tier 2: Newly added warmup terms (reserve up to `newTermReservedSlots`).
        let newTermPool = allCandidates
            .filter(\.isNewWarmup)
            .sorted { lhs, rhs in
                if lhs.firstSeenAt != rhs.firstSeenAt {
                    return lhs.firstSeenAt > rhs.firstSeenAt
                }
                return lhs.firstIndex < rhs.firstIndex
            }
        take(from: newTermPool, maxCount: min(newTermReservedSlots, limit - selected.count))

        // Tier 3: Fill remaining budget by frequency -> recency -> definition order.
        let generalPool = allCandidates.sorted(by: baseCompare)
        take(from: generalPool, maxCount: limit - selected.count)

        return selected.map(\.target)
    }

    // MARK: - Full-Vocabulary Cold-Tail Phonetic Retriever (Two-Pass Biasing)

    private final class NormalizedPinyinCache: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String: String] = [:]

        func get(_ key: String) -> String? {
            lock.withLock { storage[key] }
        }

        func set(_ value: String, for key: String) {
            lock.withLock {
                if storage.count > 4096 {
                    storage.removeAll(keepingCapacity: true)
                }
                storage[key] = value
            }
        }
    }

    private static let pinyinCache = NormalizedPinyinCache()

    private static let chineseDigitMap: [Character: Character] = [
        "零": "0", "〇": "0",
        "一": "1", "幺": "1",
        "二": "2", "两": "2",
        "三": "3", "四": "4", "五": "5",
        "六": "6", "七": "7", "八": "8", "九": "9"
    ]

    /// Fast full-vocabulary phonetic/alias/mixed-script retriever for Two-Pass local ASR.
    /// Scans ALL active vocabulary entries (even beyond Top-80) against a Pass-1 transcript and
    /// returns cold-tail targets NOT already sent in Pass 1 and NOT already verbatim in `pass1Text`.
    static func retrieveColdTailHotwords(
        from pass1Text: String,
        vocabulary: String,
        activeAppBundleID: String = "",
        alreadySentHotwords: [String],
        limit: Int = 12
    ) -> [String] {
        let trimmed = pass1Text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, limit > 0 else { return [] }

        let entries = parseEntries(from: vocabulary)
        guard !entries.isEmpty else { return [] }

        let sentKeys = Set(alreadySentHotwords.map { $0.lowercased() })
        let lowerPass1 = trimmed.lowercased()
        let compactMixedPass1 = normalizeMixedCJKDigitLatin(trimmed)
        let pass1LatinTokens = extractASCIIWordTokens(from: trimmed)
        let pass1CJKNgrams = extractCJKNgrams(from: trimmed, minLength: 2, maxLength: 4)
        let pass1CJKNgramPinyins = pass1CJKNgrams.map { (text: $0, pinyin: normalizedMandarinPinyin(for: $0)) }
        let pass1MixedWordPinyin = normalizedMixedSpokenKey(for: trimmed)

        var scored: [(target: String, score: Int, order: Int)] = []
        var seenTargets = Set<String>()

        for (idx, entry) in entries.enumerated() {
            guard scopeMatches(entry.appScope, activeAppBundleID: activeAppBundleID) else {
                continue
            }
            let target = entry.target
            let targetKey = target.lowercased()
            guard !sentKeys.contains(targetKey), seenTargets.insert(targetKey).inserted else {
                continue
            }
            // Skip if target already appears verbatim in Pass 1 output.
            if lowerPass1.contains(targetKey) {
                continue
            }

            var bestScore = 0

            // Signal 1 (highest confidence): explicit alias appears in Pass 1 text.
            for alias in entry.aliases {
                if let regex = makeAliasRegex(for: alias) {
                    let range = NSRange(trimmed.startIndex..<trimmed.endIndex, in: trimmed)
                    if regex.firstMatch(in: trimmed, options: [], range: range) != nil {
                        bestScore = max(bestScore, 100)
                        break
                    }
                }
            }

            // Signal 2: Chinese near-pinyin match (2-4 CJK chars, normalizing Mandarin confusions).
            let cjkCount = target.unicodeScalars.filter(isCJKScalar).count
            if bestScore < 90, cjkCount >= 2, cjkCount <= 4, cjkCount == target.count {
                let targetPinyin = normalizedMandarinPinyin(for: target)
                if !targetPinyin.isEmpty {
                    for gram in pass1CJKNgramPinyins where abs(gram.text.count - target.count) <= 1 {
                        if gram.pinyin == targetPinyin {
                            bestScore = max(bestScore, 92)
                            break
                        }
                        let dist = boundedLevenshtein(targetPinyin, gram.pinyin, maxDistance: target.count >= 3 ? 2 : 1)
                        if dist <= 1 {
                            bestScore = max(bestScore, 80)
                        } else if target.count >= 4 && dist == 2 {
                            bestScore = max(bestScore, 70)
                        }
                    }
                }
            }

            // Signal 3: Mixed Latin + digit / hyphenated terms (e.g., "Qwen3-ASR" vs "Qwen 三 ASR" / "混三ASR").
            let hasASCII = target.unicodeScalars.contains { $0.isASCII && CharacterSet.alphanumerics.contains($0) }
            let hasDigitOrPunct = target.unicodeScalars.contains { CharacterSet.decimalDigits.contains($0) || $0 == "-" || $0 == "_" }
            if bestScore < 85, hasASCII && hasDigitOrPunct {
                let normalizedTarget = normalizeMixedCJKDigitLatin(target)
                if normalizedTarget.count >= 4 {
                    if compactMixedPass1.contains(normalizedTarget) {
                        bestScore = max(bestScore, 90)
                    } else if let suffixScore = matchMixedAlphanumericTerm(
                        normalizedTarget: normalizedTarget,
                        compactPass1: compactMixedPass1,
                        mixedSpokenPass1: pass1MixedWordPinyin
                    ) {
                        bestScore = max(bestScore, suffixScore)
                    }
                }
            }

            // Signal 4: Short & Long Latin phonetic/skeleton match (including 2-4 char words like "pre" vs "pray").
            if bestScore < 80, target.unicodeScalars.allSatisfy({ $0.isASCII && (CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_") }) {
                let cleanTarget = targetKey.filter { $0.isLetter || $0.isNumber }
                if cleanTarget.count >= 2 {
                    let targetSkeleton = consonantSkeleton(cleanTarget)
                    let targetInitGroup = phoneticInitialGroup(cleanTarget.first!)

                    for token in pass1LatinTokens {
                        guard token != cleanTarget else { continue }
                        guard abs(token.count - cleanTarget.count) <= max(2, cleanTarget.count / 2) else { continue }
                        let tokenInitGroup = phoneticInitialGroup(token.first!)
                        guard tokenInitGroup == targetInitGroup else { continue }

                        let maxDist = cleanTarget.count <= 4 ? 1 : max(2, cleanTarget.count / 3)
                        let dist = boundedLevenshtein(cleanTarget, token, maxDistance: maxDist)
                        let tokenSkeleton = consonantSkeleton(token)

                        if !targetSkeleton.isEmpty && targetSkeleton == tokenSkeleton && abs(token.count - cleanTarget.count) <= 2 {
                            bestScore = max(bestScore, 84)
                            break
                        } else if dist <= maxDist {
                            bestScore = max(bestScore, cleanTarget.count <= 4 ? 76 : 78)
                        }
                    }

                    // Also catch CJK+Latin transliteration of brand/tool names (e.g., "刀V" -> "daov" vs "Douvo").
                    if bestScore < 74, cleanTarget.count >= 4, cleanTarget.count <= 10, targetSkeleton.count >= 2 {
                        for chunk in pass1MixedWordPinyin where abs(chunk.count - cleanTarget.count) <= 2 {
                            guard let firstA = cleanTarget.first, let firstB = chunk.first,
                                  phoneticInitialGroup(firstA) == phoneticInitialGroup(firstB) else {
                                continue
                            }
                            if consonantSkeleton(chunk) == targetSkeleton {
                                let dist = boundedLevenshtein(cleanTarget, chunk, maxDistance: 3)
                                if dist <= 3 {
                                    bestScore = max(bestScore, 75)
                                    break
                                }
                            }
                        }
                    }
                }
            }

            if bestScore >= 70 {
                scored.append((target, bestScore, idx))
            }
        }

        return scored
            .sorted { lhs, rhs in
                if lhs.score != rhs.score { return lhs.score > rhs.score }
                return lhs.order < rhs.order
            }
            .prefix(limit)
            .map(\.target)
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        (0x4E00...0x9FFF).contains(scalar.value) || (0x3400...0x4DBF).contains(scalar.value)
    }

    private static func extractASCIIWordTokens(from text: String) -> [String] {
        var tokens: [String] = []
        var current = ""
        for scalar in text.unicodeScalars {
            if scalar.isASCII && CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current.lowercased())
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            tokens.append(current.lowercased())
        }
        return tokens
    }

    private static func extractCJKNgrams(from text: String, minLength: Int, maxLength: Int) -> [String] {
        var spans: [[Character]] = []
        var current: [Character] = []
        for ch in text {
            if ch.unicodeScalars.allSatisfy(isCJKScalar) {
                current.append(ch)
            } else if !current.isEmpty {
                spans.append(current)
                current.removeAll(keepingCapacity: true)
            }
        }
        if !current.isEmpty {
            spans.append(current)
        }

        var ngrams: [String] = []
        var seen = Set<String>()
        for span in spans where span.count >= minLength {
            let upper = min(maxLength, span.count)
            for len in minLength...upper {
                for start in 0...(span.count - len) {
                    let gram = String(span[start..<(start + len)])
                    if seen.insert(gram).inserted {
                        ngrams.append(gram)
                    }
                }
            }
        }
        return ngrams
    }

    private static func normalizedMandarinPinyin(for text: String) -> String {
        if let cached = pinyinCache.get(text) {
            return cached
        }
        let mutable = NSMutableString(string: text)
        CFStringTransform(mutable, nil, kCFStringTransformToLatin, false)
        CFStringTransform(mutable, nil, kCFStringTransformStripDiacritics, false)
        let raw = (mutable as String).lowercased()
        let syllables = raw
            .split(whereSeparator: { !$0.isLetter })
            .map { syllable -> String in
                var s = String(syllable)
                // Collapse common Mandarin flat/retroflex & nasal confusions for robust phonetic recall.
                if s.hasPrefix("zh") { s = "z" + s.dropFirst(2) }
                else if s.hasPrefix("ch") { s = "c" + s.dropFirst(2) }
                else if s.hasPrefix("sh") { s = "s" + s.dropFirst(2) }
                else if s.hasPrefix("l") { s = "n" + s.dropFirst(1) }
                else if s.hasPrefix("h") { s = "f" + s.dropFirst(1) }
                if s.hasSuffix("ing") { s = String(s.dropLast()) }
                else if s.hasSuffix("eng") { s = String(s.dropLast()) }
                else if s.hasSuffix("ang") { s = String(s.dropLast()) }
                return s
            }
        let result = syllables.joined()
        pinyinCache.set(result, for: text)
        return result
    }

    private static func normalizeMixedCJKDigitLatin(_ text: String) -> String {
        var out = ""
        out.reserveCapacity(text.count)
        for ch in text {
            if let mapped = chineseDigitMap[ch] {
                out.append(mapped)
            } else if ch.isASCII && (ch.isLetter || ch.isNumber) {
                out.append(ch.lowercased())
            }
        }
        return out
    }

    /// Converts mixed CJK+ASCII windows (e.g. "刀V" -> "daov", "混三ASR" -> "funsanasr") into
    /// lowercase phonetic chunks so mixed-script ASR mishearings can match Latin/alphanumeric targets.
    private static func normalizedMixedSpokenKey(for text: String) -> [String] {
        var chunks: [String] = []
        var seen = Set<String>()
        let chars = Array(text)
        let n = chars.count
        var i = 0
        while i < n {
            guard chars[i].isASCII && (chars[i].isLetter || chars[i].isNumber) else {
                i += 1
                continue
            }
            var end = i
            while end < n && chars[end].isASCII && (chars[end].isLetter || chars[end].isNumber) {
                end += 1
            }
            let asciiPart = String(chars[i..<end]).lowercased()

            // Emit 1-CJK-back (e.g. "刀V" -> "daov") and 2-CJK-back (e.g. "混三ASR" -> "fun3asr").
            var cjkChars: [Character] = []
            var back = i - 1
            while back >= 0 && cjkChars.count < 2 {
                let ch = chars[back]
                if ch.unicodeScalars.allSatisfy(isCJKScalar) {
                    cjkChars.insert(ch, at: 0)
                    let mappedPrefix = cjkChars.map { c -> String in
                        if let d = chineseDigitMap[c] { return String(d) }
                        return normalizedMandarinPinyin(for: String(c))
                    }.joined()
                    let combined = mappedPrefix + asciiPart
                    if seen.insert(combined).inserted {
                        chunks.append(combined)
                    }
                    back -= 1
                } else {
                    break
                }
            }
            i = end
        }
        return chunks
    }

    private static func matchMixedAlphanumericTerm(
        normalizedTarget: String,
        compactPass1: String,
        mixedSpokenPass1: [String]
    ) -> Int? {
        // Check if digit + trailing acronym/word matches (e.g., "qwen3asr" vs "funsanasr" / "3asr").
        if let digitIdx = normalizedTarget.firstIndex(where: \.isNumber) {
            let suffixFromDigit = String(normalizedTarget[digitIdx...])
            if suffixFromDigit.count >= 3 && compactPass1.contains(suffixFromDigit) {
                return 82
            }
            let prefixBeforeDigit = String(normalizedTarget[..<digitIdx])
            if prefixBeforeDigit.count >= 3 && compactPass1.contains(prefixBeforeDigit) {
                return 82
            }
        }
        for chunk in mixedSpokenPass1 where abs(chunk.count - normalizedTarget.count) <= 3 {
            let dist = boundedLevenshtein(normalizedTarget, chunk, maxDistance: 3)
            if dist <= 2 {
                return 80
            }
        }
        return nil
    }

    private static func consonantSkeleton(_ word: String) -> String {
        let vowels: Set<Character> = ["a", "e", "i", "o", "u", "y"]
        var out = ""
        var prev: Character?
        for ch in word where !vowels.contains(ch) {
            let mapped: Character
            switch ch {
            case "p", "b": mapped = "p"
            case "c", "k", "q": mapped = "k"
            case "d", "t": mapped = "t"
            case "f", "v": mapped = "f"
            case "s", "z": mapped = "s"
            default: mapped = ch
            }
            if mapped != prev {
                out.append(mapped)
                prev = mapped
            }
        }
        return out
    }

    private static func phoneticInitialGroup(_ ch: Character) -> Character {
        switch ch {
        case "p", "b": return "p"
        case "c", "k", "q": return "k"
        case "d", "t": return "t"
        case "f", "v": return "f"
        case "s", "z": return "s"
        case "m", "n": return "m"
        case "r", "l": return "l"
        default: return ch
        }
    }

    private static func boundedLevenshtein(_ a: String, _ b: String, maxDistance: Int) -> Int {
        let lhs = Array(a.utf8)
        let rhs = Array(b.utf8)
        if abs(lhs.count - rhs.count) > maxDistance {
            return maxDistance + 1
        }
        if lhs.isEmpty { return rhs.count }
        if rhs.isEmpty { return lhs.count }

        var prev = Array(0...rhs.count)
        var curr = [Int](repeating: 0, count: rhs.count + 1)
        for i in 1...lhs.count {
            curr[0] = i
            var rowMin = curr[0]
            for j in 1...rhs.count {
                let cost = lhs[i - 1] == rhs[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
                if curr[j] < rowMin { rowMin = curr[j] }
            }
            if rowMin > maxDistance {
                return maxDistance + 1
            }
            swap(&prev, &curr)
        }
        return prev[rhs.count]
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
