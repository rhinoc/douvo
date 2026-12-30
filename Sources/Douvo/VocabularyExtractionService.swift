import Foundation

enum VocabularyExtractionError: LocalizedError, Equatable, Sendable {
    case invalidJSON

    var errorDescription: String? {
        switch self {
        case .invalidJSON:
            L10n.text(
                en: "The model returned invalid JSON during vocabulary extraction.",
                zh: "词库提炼时模型返回了无效的 JSON。"
            )
        }
    }
}

protocol VocabularyExtractionLLMClient: Sendable {
    func complete(systemPrompt: String, userPrompt: String) async throws -> String
}

struct DouvoVocabularyExtractionLLMClient: VocabularyExtractionLLMClient {
    func complete(systemPrompt: String, userPrompt: String) async throws -> String {
        switch CorrectionSettingsStore.backend {
        case .remote:
            return try await RemoteLLMPostProcessor.shared.completeRaw(
                instructions: systemPrompt,
                userPrompt: userPrompt,
                maxTokens: 1024
            )
        case .local:
            return try await LocalLLMPostProcessor.shared.completeRaw(
                instructions: systemPrompt,
                userPrompt: userPrompt,
                maxTokens: 1024
            )
        }
    }
}

enum VocabularyExtractionPrompt {
    static let maxExistingEntriesInPrompt = 80

    static let systemPrompt = """
You extract reusable personal dictionary entries and their speech-recognition misrecognition aliases from a batch of user post-dictation edits.

Output strictly valid JSON matching this schema, with no markdown fences or extra text:
{"items":[{"term":"...","aliases":["..."],"reason":"...","confidence":0.9,"source_ids":["..."]}]}

Rules:
- Only extract reusable proper nouns, product/project/brand names, technical terms, acronyms, domain terms, people/organization names, or stable recurring ASR homophone fixes.
- Each `term` must appear verbatim in the corrected text, and each alias in `aliases` must appear verbatim in the original text.
- For Chinese or mixed-language edits where only 1-2 characters changed, expand `term` to the complete meaningful word or phrase in the corrected text, and place the corresponding misrecognized phrase from the original text in `aliases`.
- Reject one-off phrasing/wording changes, grammar/style edits, common everyday words, numbers/dates/times, URLs, file paths, email addresses, and full sentences.
- Skip terms already in the existing vocabulary unless a genuinely new misrecognition alias is found.
- `reason` should be concise; `confidence` must be between 0 and 1; `source_ids` should list the matching edit IDs.
- If nothing is worth adding to a personal dictionary, return {"items":[]}.
"""

    private struct GroupedEdit {
        let representative: CapturedCorrectionEdit
        var sourceIDs: [String]
        var appNames: [String]
        var occurrenceCount: Int
    }

    static func userPrompt(
        edits: [CapturedCorrectionEdit],
        existingEntries: [VocabularyEntry]
    ) -> String {
        var sections: [String] = []

        let compactExisting = Array(existingEntries.prefix(maxExistingEntriesInPrompt))
        if !compactExisting.isEmpty {
            var lines = ["Existing vocabulary (skip unless discovering a new alias):"]
            for entry in compactExisting {
                let term = sanitizeInline(entry.term)
                guard !term.isEmpty else { continue }
                if entry.aliases.isEmpty {
                    lines.append("- \(term)")
                } else {
                    let aliases = entry.aliases
                        .prefix(6)
                        .map { sanitizeInline($0) }
                        .filter { !$0.isEmpty }
                    if aliases.isEmpty {
                        lines.append("- \(term)")
                    } else {
                        lines.append("- \(term) (aliases: \(aliases.joined(separator: ", ")))")
                    }
                }
            }
            if existingEntries.count > compactExisting.count {
                lines.append("... (\(existingEntries.count - compactExisting.count) more omitted)")
            }
            sections.append(lines.joined(separator: "\n"))
        }

        let grouped = groupEdits(edits)
        var editLines = ["User post-dictation edits (\(edits.count) total, \(grouped.count) grouped):"]
        for (index, group) in grouped.enumerated() {
            let rep = group.representative
            let idsText = group.sourceIDs.joined(separator: ", ")
            var header = "\(index + 1). source_ids: [\(idsText)] | count: \(group.occurrenceCount)"
            if !group.appNames.isEmpty {
                header += " | app: \(group.appNames.joined(separator: ", "))"
            }
            editLines.append(header)
            editLines.append("   changed_before: \(quote(rep.changedBefore))")
            editLines.append("   changed_after: \(quote(rep.changedAfter))")
            editLines.append("   original: \(quote(rep.insertedFragment))")
            editLines.append("   corrected: \(quote(rep.finalFragment))")
        }
        sections.append(editLines.joined(separator: "\n"))

        return sections.joined(separator: "\n\n")
    }

    private static func groupEdits(_ edits: [CapturedCorrectionEdit]) -> [GroupedEdit] {
        var groups: [GroupedEdit] = []
        var indexByKey: [String: Int] = [:]

        for edit in edits {
            let beforeKey = edit.changedBefore.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let afterKey = edit.changedAfter.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let groupKey: String
            if beforeKey.isEmpty && afterKey.isEmpty {
                groupKey = "id:\(edit.id.uuidString.lowercased())"
            } else {
                groupKey = "\(beforeKey)\u{0}\(afterKey)"
            }

            let appName = sanitizeInline(edit.appName)
            let idString = edit.id.uuidString

            if let existingIndex = indexByKey[groupKey] {
                var group = groups[existingIndex]
                group.sourceIDs.append(idString)
                group.occurrenceCount += 1
                if !appName.isEmpty, !group.appNames.contains(appName) {
                    group.appNames.append(appName)
                }
                if contextScore(for: edit) > contextScore(for: group.representative) {
                    group = GroupedEdit(
                        representative: edit,
                        sourceIDs: group.sourceIDs,
                        appNames: group.appNames,
                        occurrenceCount: group.occurrenceCount
                    )
                }
                groups[existingIndex] = group
            } else {
                indexByKey[groupKey] = groups.count
                groups.append(
                    GroupedEdit(
                        representative: edit,
                        sourceIDs: [idString],
                        appNames: appName.isEmpty ? [] : [appName],
                        occurrenceCount: 1
                    )
                )
            }
        }

        return groups
    }

    private static func contextScore(for edit: CapturedCorrectionEdit) -> Int {
        let original = edit.insertedFragment.trimmingCharacters(in: .whitespacesAndNewlines)
        let corrected = edit.finalFragment.trimmingCharacters(in: .whitespacesAndNewlines)
        var score = min(original.count, 160) + min(corrected.count, 160)
        if !original.isEmpty && !corrected.isEmpty {
            score += 50
        }
        return score
    }

    private static func sanitizeInline(_ value: String) -> String {
        value
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func quote(_ value: String) -> String {
        let cleaned = sanitizeInline(value).replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(cleaned)\""
    }
}

enum VocabularyExtractionParser {
    struct RawExtractionItem: Decodable, Sendable {
        let term: String
        let aliases: [String]?
        let reason: String?
        let confidence: Double?
        let sourceIDs: [String]?

        private enum CodingKeys: String, CodingKey {
            case term
            case aliases
            case reason
            case confidence
            case sourceIDs = "source_ids"
            case sourceIdsFallback = "sourceIds"
        }

        init(
            term: String,
            aliases: [String]? = nil,
            reason: String? = nil,
            confidence: Double? = nil,
            sourceIDs: [String]? = nil
        ) {
            self.term = term
            self.aliases = aliases
            self.reason = reason
            self.confidence = confidence
            self.sourceIDs = sourceIDs
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            self.term = try container.decode(String.self, forKey: .term)
            self.aliases = try container.decodeIfPresent([String].self, forKey: .aliases)
            self.reason = try container.decodeIfPresent(String.self, forKey: .reason)
            self.confidence = try container.decodeIfPresent(Double.self, forKey: .confidence)
            if let snake = try container.decodeIfPresent([String].self, forKey: .sourceIDs) {
                self.sourceIDs = snake
            } else {
                self.sourceIDs = try container.decodeIfPresent([String].self, forKey: .sourceIdsFallback)
            }
        }
    }

    private struct RawExtractionEnvelope: Decodable {
        let items: [RawExtractionItem]
    }

    private struct ValidatedCandidate {
        var term: String
        var aliases: [String]
        var reason: String
        var confidence: Double
        var evidenceBefore: String
        var evidenceAfter: String
        var occurrenceCount: Int
    }

    private static let minimumAutoLearnConfidence = 0.65
    private static let outerQuoteCharacters = CharacterSet(charactersIn: "\"'`“”‘’")
    private static let disallowedTermPunctuation = CharacterSet(charactersIn: "。！？；，、?!;,")

    static func parseAndValidate(
        response: String,
        edits: [CapturedCorrectionEdit],
        existingEntries: [VocabularyEntry],
        ignoredTerms: Set<String>,
        now: Date = Date()
    ) throws -> [VocabularySuggestion] {
        let rawItems = try decodeRawItems(from: response)
        guard !rawItems.isEmpty, !edits.isEmpty else {
            return []
        }

        let normalizedIgnored = Set(ignoredTerms.map { VocabularyEntry.normalizeKey($0) })
        let editsByID = Dictionary(
            uniqueKeysWithValues: edits.map { ($0.id.uuidString.lowercased(), $0) }
        )

        var mergedCandidates: [ValidatedCandidate] = []
        var indexByKey: [String: Int] = [:]

        for item in rawItems {
            let cleanedTerm = cleanText(item.term)
            guard isValidTerm(cleanedTerm) else { continue }

            let termKey = VocabularyEntry.normalizeKey(cleanedTerm)
            guard !termKey.isEmpty, !normalizedIgnored.contains(termKey) else { continue }

            let referencedEdits = deduplicatedEdits(for: item.sourceIDs ?? [], lookup: editsByID)
            let matchingReferenced = referencedEdits.filter { editMatchesTerm($0, term: cleanedTerm) }
            let matchingAll = edits.filter { editMatchesTerm($0, term: cleanedTerm) }
            let supportingEdits = !matchingReferenced.isEmpty ? matchingReferenced : matchingAll

            // Strict evidence check: term must appear in at least one corrected fragment or changedAfter.
            guard let primaryEdit = supportingEdits.first else { continue }

            let cleanedRawAliases = (item.aliases ?? []).map { cleanText($0) }
            let normalizedAliases = VocabularyEntry.normalizedAliases(
                cleanedRawAliases,
                excludingTerm: cleanedTerm
            )
            let validatedAliases = normalizedAliases.filter { alias in
                isValidAlias(alias) && matchingAll.contains { editMatchesAlias($0, alias: alias) }
            }

            let confidence = clampedConfidence(item.confidence)
            guard confidence >= minimumAutoLearnConfidence else { continue }
            let reason = sanitizeSingleLine(item.reason ?? "")
            let evidenceBefore = preferredEvidence(primaryEdit.insertedFragment, fallback: primaryEdit.changedBefore)
            let evidenceAfter = preferredEvidence(primaryEdit.finalFragment, fallback: primaryEdit.changedAfter)
            let occurrenceCount = max(1, supportingEdits.count)

            if let existingIndex = indexByKey[termKey] {
                var existing = mergedCandidates[existingIndex]
                existing.aliases = VocabularyEntry.normalizedAliases(
                    existing.aliases + validatedAliases,
                    excludingTerm: existing.term
                )
                existing.occurrenceCount += occurrenceCount
                if confidence > existing.confidence {
                    existing.confidence = confidence
                    if !reason.isEmpty {
                        existing.reason = reason
                    }
                } else if existing.reason.isEmpty && !reason.isEmpty {
                    existing.reason = reason
                }
                if existing.evidenceBefore.isEmpty {
                    existing.evidenceBefore = evidenceBefore
                }
                if existing.evidenceAfter.isEmpty {
                    existing.evidenceAfter = evidenceAfter
                }
                mergedCandidates[existingIndex] = existing
            } else {
                indexByKey[termKey] = mergedCandidates.count
                mergedCandidates.append(
                    ValidatedCandidate(
                        term: cleanedTerm,
                        aliases: validatedAliases,
                        reason: reason,
                        confidence: confidence,
                        evidenceBefore: evidenceBefore,
                        evidenceAfter: evidenceAfter,
                        occurrenceCount: occurrenceCount
                    )
                )
            }
        }

        // Compare against existing dictionary entries: skip fully-known terms,
        // keep existing terms only when at least one brand-new alias was discovered.
        var existingCanonicalByKey: [String: String] = [:]
        var existingAliasesByKey: [String: Set<String>] = [:]
        for entry in existingEntries {
            let key = entry.normalizedKey
            guard !key.isEmpty else { continue }
            if existingCanonicalByKey[key] == nil {
                existingCanonicalByKey[key] = entry.term
            }
            var aliasKeys = existingAliasesByKey[key] ?? []
            for alias in entry.aliases {
                let aliasKey = VocabularyEntry.normalizeKey(alias)
                if !aliasKey.isEmpty {
                    aliasKeys.insert(aliasKey)
                }
            }
            existingAliasesByKey[key] = aliasKeys
        }

        var suggestions: [VocabularySuggestion] = []
        for candidate in mergedCandidates {
            let key = VocabularyEntry.normalizeKey(candidate.term)
            if let existingTerm = existingCanonicalByKey[key] {
                let knownAliasKeys = existingAliasesByKey[key] ?? []
                let newAliases = candidate.aliases.filter { alias in
                    let aliasKey = VocabularyEntry.normalizeKey(alias)
                    return !aliasKey.isEmpty && !knownAliasKeys.contains(aliasKey)
                }
                guard !newAliases.isEmpty else { continue }
                suggestions.append(
                    VocabularySuggestion(
                        term: existingTerm,
                        aliases: newAliases,
                        reason: candidate.reason,
                        confidence: candidate.confidence,
                        evidenceBefore: candidate.evidenceBefore,
                        evidenceAfter: candidate.evidenceAfter,
                        occurrenceCount: candidate.occurrenceCount,
                        createdAt: now
                    )
                )
            } else {
                suggestions.append(
                    VocabularySuggestion(
                        term: candidate.term,
                        aliases: candidate.aliases,
                        reason: candidate.reason,
                        confidence: candidate.confidence,
                        evidenceBefore: candidate.evidenceBefore,
                        evidenceAfter: candidate.evidenceAfter,
                        occurrenceCount: candidate.occurrenceCount,
                        createdAt: now
                    )
                )
            }
        }

        suggestions.sort { lhs, rhs in
            if lhs.confidence != rhs.confidence {
                return lhs.confidence > rhs.confidence
            }
            if lhs.occurrenceCount != rhs.occurrenceCount {
                return lhs.occurrenceCount > rhs.occurrenceCount
            }
            return lhs.term.localizedCaseInsensitiveCompare(rhs.term) == .orderedAscending
        }

        return suggestions
    }

    private static func decodeRawItems(from response: String) throws -> [RawExtractionItem] {
        let stripped = stripThinkingAndFences(response)
        guard let jsonPayload = extractOutermostJSON(from: stripped),
              let data = jsonPayload.data(using: .utf8)
        else {
            throw VocabularyExtractionError.invalidJSON
        }

        let decoder = JSONDecoder()
        if jsonPayload.first == "{" {
            do {
                return try decoder.decode(RawExtractionEnvelope.self, from: data).items
            } catch {
                throw VocabularyExtractionError.invalidJSON
            }
        }
        if jsonPayload.first == "[" {
            do {
                return try decoder.decode([RawExtractionItem].self, from: data)
            } catch {
                throw VocabularyExtractionError.invalidJSON
            }
        }
        throw VocabularyExtractionError.invalidJSON
    }

    private static func stripThinkingAndFences(_ response: String) -> String {
        var text = response

        if let regex = try? NSRegularExpression(
            pattern: "<think\\b[^>]*>[\\s\\S]*?</think>",
            options: [.caseInsensitive]
        ) {
            let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
            text = regex.stringByReplacingMatches(in: text, options: [], range: fullRange, withTemplate: "")
        }

        if let closeRange = text.range(of: "</think>", options: [.caseInsensitive, .backwards]) {
            text = String(text[closeRange.upperBound...])
        }

        if let fenceRegex = try? NSRegularExpression(
            pattern: "```(?:json)?\\s*([\\s\\S]*?)```",
            options: [.caseInsensitive]
        ) {
            let fullRange = NSRange(text.startIndex..<text.endIndex, in: text)
            if let match = fenceRegex.firstMatch(in: text, options: [], range: fullRange),
               match.numberOfRanges > 1,
               let bodyRange = Range(match.range(at: 1), in: text) {
                text = String(text[bodyRange])
            }
        }

        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func extractOutermostJSON(from text: String) -> String? {
        let firstBrace = text.firstIndex(of: "{")
        let firstBracket = text.firstIndex(of: "[")

        let startIndex: String.Index
        let openChar: Character
        let closeChar: Character

        switch (firstBrace, firstBracket) {
        case (nil, nil):
            return nil
        case let (brace?, nil):
            startIndex = brace
            openChar = "{"
            closeChar = "}"
        case let (nil, bracket?):
            startIndex = bracket
            openChar = "["
            closeChar = "]"
        case let (brace?, bracket?):
            if brace < bracket {
                startIndex = brace
                openChar = "{"
                closeChar = "}"
            } else {
                startIndex = bracket
                openChar = "["
                closeChar = "]"
            }
        }

        var depth = 0
        var inString = false
        var isEscaped = false
        var index = startIndex

        while index < text.endIndex {
            let ch = text[index]
            if inString {
                if isEscaped {
                    isEscaped = false
                } else if ch == "\\" {
                    isEscaped = true
                } else if ch == "\"" {
                    inString = false
                }
            } else {
                if ch == "\"" {
                    inString = true
                } else if ch == openChar {
                    depth += 1
                } else if ch == closeChar {
                    depth -= 1
                    if depth == 0 {
                        return String(text[startIndex...index])
                    }
                }
            }
            index = text.index(after: index)
        }

        return nil
    }

    private static func deduplicatedEdits(
        for sourceIDs: [String],
        lookup: [String: CapturedCorrectionEdit]
    ) -> [CapturedCorrectionEdit] {
        var seen = Set<UUID>()
        var result: [CapturedCorrectionEdit] = []
        for rawID in sourceIDs {
            let normalizedID = rawID.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let edit = lookup[normalizedID], !seen.contains(edit.id) else { continue }
            seen.insert(edit.id)
            result.append(edit)
        }
        return result
    }

    private static func editMatchesTerm(_ edit: CapturedCorrectionEdit, term: String) -> Bool {
        containsCaseInsensitive(edit.finalFragment, term)
            || containsCaseInsensitive(edit.changedAfter, term)
    }

    private static func editMatchesAlias(_ edit: CapturedCorrectionEdit, alias: String) -> Bool {
        containsCaseInsensitive(edit.insertedFragment, alias)
            || containsCaseInsensitive(edit.changedBefore, alias)
    }

    private static func containsCaseInsensitive(_ haystack: String, _ needle: String) -> Bool {
        !needle.isEmpty && haystack.range(of: needle, options: [.caseInsensitive]) != nil
    }

    private static func cleanText(_ raw: String) -> String {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        cleaned = cleaned.trimmingCharacters(in: outerQuoteCharacters)
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func sanitizeSingleLine(_ raw: String) -> String {
        raw
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static func preferredEvidence(_ primary: String, fallback: String) -> String {
        let trimmedPrimary = primary.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedPrimary.isEmpty {
            return trimmedPrimary
        }
        return fallback.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func clampedConfidence(_ value: Double?) -> Double {
        guard let value, value.isFinite else { return 0.8 }
        return min(1.0, max(0.0, value))
    }

    private static func isValidTerm(_ term: String) -> Bool {
        guard !term.isEmpty else { return false }
        guard !containsNewlinesOrControlChars(term) else { return false }

        if containsCJK(term) {
            guard (2...24).contains(term.count) else { return false }
        } else {
            guard (2...40).contains(term.count) else { return false }
        }

        let words = term.split(whereSeparator: \.isWhitespace)
        guard words.count <= 5 else { return false }

        guard containsLetterOrCJK(term) else { return false }

        if term.unicodeScalars.contains(where: { disallowedTermPunctuation.contains($0) }) {
            return false
        }
        if words.count > 1, term.hasSuffix(".") {
            return false
        }

        if looksLikeURL(term) || looksLikeEmail(term) || looksLikeFilePath(term) {
            return false
        }

        return true
    }

    private static func isValidAlias(_ alias: String) -> Bool {
        guard (2...40).contains(alias.count) else { return false }
        guard !containsNewlinesOrControlChars(alias) else { return false }
        return true
    }

    private static func containsNewlinesOrControlChars(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            CharacterSet.newlines.contains(scalar) || CharacterSet.controlCharacters.contains(scalar)
        }
    }

    private static func containsCJK(_ value: String) -> Bool {
        value.unicodeScalars.contains { isCJKScalar($0) }
    }

    private static func containsLetterOrCJK(_ value: String) -> Bool {
        value.unicodeScalars.contains { scalar in
            isCJKScalar(scalar) || scalar.properties.isAlphabetic
        }
    }

    private static func isCJKScalar(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xF900...0xFAFF,
             0x20000...0x2FA1F:
            return true
        default:
            return false
        }
    }

    private static func looksLikeURL(_ value: String) -> Bool {
        let lower = value.lowercased()
        if lower.contains("://") || lower.hasPrefix("www.") {
            return true
        }
        let webSuffixes = [".com/", ".org/", ".net/", ".io/", ".cn/", ".dev/", ".app/"]
        return webSuffixes.contains(where: { lower.contains($0) })
    }

    private static func looksLikeEmail(_ value: String) -> Bool {
        guard !value.contains(where: \.isWhitespace) else { return false }
        let parts = value.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty else { return false }
        let domain = parts[1]
        let domainParts = domain.split(separator: ".", omittingEmptySubsequences: false)
        return domainParts.count >= 2 && domainParts.allSatisfy { !$0.isEmpty }
    }

    private static func looksLikeFilePath(_ value: String) -> Bool {
        if value.hasPrefix("~/")
            || value.hasPrefix("/")
            || value.hasPrefix("./")
            || value.hasPrefix("../")
            || value.contains("\\") {
            return true
        }

        let slashCount = value.filter { $0 == "/" }.count
        guard slashCount > 0 else { return false }
        if slashCount >= 2 {
            return true
        }

        let segments = value.split(separator: "/", omittingEmptySubsequences: false)
        guard segments.count == 2, !segments[0].isEmpty, !segments[1].isEmpty else {
            return true
        }

        // Allow short uppercase acronym pairs like CI/CD, UI/UX, TCP/IP, I/O.
        let isShortUppercaseAcronymPair = segments.allSatisfy { segment in
            (1...4).contains(segment.count)
                && segment.unicodeScalars.allSatisfy { scalar in
                    (scalar.value >= 65 && scalar.value <= 90)
                        || (scalar.value >= 48 && scalar.value <= 57)
                }
        }
        return !isShortUppercaseAcronymPair
    }
}

enum VocabularyExtractionTrigger: String, Sendable {
    case automatic
    case manual
}

struct VocabularyExtractionOutcome: Equatable, Sendable {
    let processedEditCount: Int
    let addedSuggestionCount: Int
    let skippedReason: String?
    let errorDescription: String?

    var succeeded: Bool {
        errorDescription == nil
    }
}

actor VocabularyExtractionCoordinator {
    static let shared = VocabularyExtractionCoordinator()

    private let queue: CorrectionPendingQueue
    private let llmClient: any VocabularyExtractionLLMClient
    private let existingEntriesProvider: @Sendable () -> [VocabularyEntry]
    private let applyLearnedEntries: @Sendable ([VocabularySuggestion]) -> Void
    private let settingsSuiteName: String?
    private let autoTriggerDelayNanoseconds: UInt64

    private(set) var isExtracting: Bool = false
    private var scheduledAutoTask: Task<Void, Never>?
    private var scheduleGeneration: UInt64 = 0

    init(
        queue: CorrectionPendingQueue = .shared,
        llmClient: any VocabularyExtractionLLMClient = DouvoVocabularyExtractionLLMClient(),
        existingEntriesProvider: @escaping @Sendable () -> [VocabularyEntry] = { VocabularyStore.entries() },
        applyLearnedEntries: (@Sendable ([VocabularySuggestion]) -> Void)? = nil,
        settingsSuiteName: String? = nil,
        autoTriggerDelayNanoseconds: UInt64 = 3_000_000_000
    ) {
        self.queue = queue
        self.llmClient = llmClient
        self.existingEntriesProvider = existingEntriesProvider
        if let applyLearnedEntries {
            self.applyLearnedEntries = applyLearnedEntries
        } else {
            let suiteName = settingsSuiteName
            self.applyLearnedEntries = { learned in
                let defaults = suiteName.flatMap { UserDefaults(suiteName: $0) } ?? .standard
                for item in learned {
                    VocabularyStore.upsert(
                        term: item.term,
                        aliases: item.aliases,
                        source: .autoLearned,
                        defaults: defaults
                    )
                }
            }
        }
        self.settingsSuiteName = settingsSuiteName
        self.autoTriggerDelayNanoseconds = autoTriggerDelayNanoseconds
    }

    private var settingsDefaults: UserDefaults {
        if let settingsSuiteName, let suite = UserDefaults(suiteName: settingsSuiteName) {
            return suite
        }
        return .standard
    }

    func currentIsExtracting() -> Bool {
        isExtracting
    }

    func cancelScheduledAutoExtraction() {
        scheduleGeneration &+= 1
        scheduledAutoTask?.cancel()
        scheduledAutoTask = nil
    }

    func scheduleAutoExtractionIfReady(
        isSystemIdle: @escaping @Sendable () async -> Bool
    ) {
        let defaults = settingsDefaults
        guard AutoVocabularySettingsStore.isAutoExtractEnabled(defaults: defaults) else {
            cancelScheduledAutoExtraction()
            return
        }

        let threshold = max(1, AutoVocabularySettingsStore.batchThreshold(defaults: defaults))
        guard queue.snapshot().pendingCount >= threshold else {
            return
        }

        scheduledAutoTask?.cancel()
        scheduleGeneration &+= 1
        let generation = scheduleGeneration
        let delay = autoTriggerDelayNanoseconds

        scheduledAutoTask = Task { [weak self] in
            if delay > 0 {
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch {
                    return
                }
            }
            guard !Task.isCancelled, let self else { return }
            await self.runScheduledAutoExtraction(
                generation: generation,
                isSystemIdle: isSystemIdle
            )
        }
    }

    private func runScheduledAutoExtraction(
        generation: UInt64,
        isSystemIdle: @escaping @Sendable () async -> Bool
    ) async {
        defer {
            if scheduleGeneration == generation {
                scheduledAutoTask = nil
            }
        }

        guard scheduleGeneration == generation, !Task.isCancelled else { return }

        let defaults = settingsDefaults
        guard AutoVocabularySettingsStore.isAutoExtractEnabled(defaults: defaults) else {
            return
        }

        guard await isSystemIdle() else {
            AppLog.info("Auto vocabulary extraction deferred because system is busy")
            return
        }

        guard scheduleGeneration == generation, !Task.isCancelled else { return }

        _ = await extractNow(trigger: .automatic)
    }

    func extractNow(trigger: VocabularyExtractionTrigger) async -> VocabularyExtractionOutcome {
        guard !isExtracting else {
            return VocabularyExtractionOutcome(
                processedEditCount: 0,
                addedSuggestionCount: 0,
                skippedReason: "already_extracting",
                errorDescription: nil
            )
        }

        let defaults = settingsDefaults
        if trigger == .automatic {
            guard AutoVocabularySettingsStore.isAutoExtractEnabled(defaults: defaults) else {
                return VocabularyExtractionOutcome(
                    processedEditCount: 0,
                    addedSuggestionCount: 0,
                    skippedReason: "auto_extract_disabled",
                    errorDescription: nil
                )
            }
            let threshold = max(1, AutoVocabularySettingsStore.batchThreshold(defaults: defaults))
            if queue.snapshot().pendingCount < threshold {
                return VocabularyExtractionOutcome(
                    processedEditCount: 0,
                    addedSuggestionCount: 0,
                    skippedReason: "below_threshold",
                    errorDescription: nil
                )
            }
        }

        let snapshotBeforeClaim = queue.snapshot()
        let claimed = queue.claimPendingEdits()
        guard !claimed.isEmpty else {
            return VocabularyExtractionOutcome(
                processedEditCount: 0,
                addedSuggestionCount: 0,
                skippedReason: "no_pending_edits",
                errorDescription: nil
            )
        }

        isExtracting = true
        defer { isExtracting = false }

        let editIDs = claimed.map(\.id)
        let existingEntries = existingEntriesProvider()
        let ignoredTerms = Set(snapshotBeforeClaim.ignoredTerms)

        let systemPrompt = VocabularyExtractionPrompt.systemPrompt
        let userPrompt = VocabularyExtractionPrompt.userPrompt(
            edits: claimed,
            existingEntries: existingEntries
        )

        AppLog.info("Vocabulary extraction start trigger=\(trigger.rawValue) editCount=\(claimed.count) existingVocabCount=\(existingEntries.count)")

        do {
            let response = try await llmClient.complete(
                systemPrompt: systemPrompt,
                userPrompt: userPrompt
            )
            let learned = try VocabularyExtractionParser.parseAndValidate(
                response: response,
                edits: claimed,
                existingEntries: existingEntries,
                ignoredTerms: ignoredTerms
            )

            if !learned.isEmpty {
                applyLearnedEntries(learned)
            }

            let summary: String
            if learned.isEmpty {
                summary = L10n.text(
                    en: "Analyzed \(claimed.count) edit(s); no new vocabulary terms found.",
                    zh: "已分析 \(claimed.count) 条修改记录，未发现新的词库词条。"
                )
            } else {
                summary = L10n.text(
                    en: "Analyzed \(claimed.count) edit(s) and added \(learned.count) term(s) to vocabulary.",
                    zh: "已分析 \(claimed.count) 条修改记录，自动加入 \(learned.count) 个词条到词库。"
                )
            }

            queue.recordAutoLearnedExtraction(
                editIDs: editIDs,
                learnedItems: learned,
                summary: summary
            )

            AppLog.info("Vocabulary extraction done trigger=\(trigger.rawValue) edits=\(claimed.count) learned=\(learned.count)")

            return VocabularyExtractionOutcome(
                processedEditCount: claimed.count,
                addedSuggestionCount: learned.count,
                skippedReason: nil,
                errorDescription: nil
            )
        } catch {
            let message = error.localizedDescription
            queue.failExtraction(editIDs: editIDs, error: message)
            AppLog.error("Vocabulary extraction failed trigger=\(trigger.rawValue) edits=\(claimed.count) error=\(message)")
            return VocabularyExtractionOutcome(
                processedEditCount: 0,
                addedSuggestionCount: 0,
                skippedReason: nil,
                errorDescription: message
            )
        }
    }
}
