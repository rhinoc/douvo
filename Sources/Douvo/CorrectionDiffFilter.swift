import Foundation

enum CorrectionEditSource: String, Codable, Sendable, Equatable {
    case autoObserved
    case manualHistory
}

enum CorrectionEditStatus: String, Codable, Sendable, Equatable {
    case pending
    case extracting
    case extracted
    case skipped
}

struct CapturedCorrectionEdit: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var insertedFragment: String
    var finalFragment: String
    var changedBefore: String
    var changedAfter: String
    var appName: String
    var appBundleID: String
    var source: CorrectionEditSource
    var createdAt: Date
    var status: CorrectionEditStatus

    init(
        id: UUID = UUID(),
        insertedFragment: String,
        finalFragment: String,
        changedBefore: String,
        changedAfter: String,
        appName: String = "",
        appBundleID: String = "",
        source: CorrectionEditSource = .autoObserved,
        createdAt: Date = Date(),
        status: CorrectionEditStatus = .pending
    ) {
        self.id = id
        self.insertedFragment = insertedFragment
        self.finalFragment = finalFragment
        self.changedBefore = changedBefore
        self.changedAfter = changedAfter
        self.appName = appName
        self.appBundleID = appBundleID
        self.source = source
        self.createdAt = createdAt
        self.status = status
    }
}

enum CorrectionDiffEvaluation: Equatable, Sendable {
    case unchanged
    case pendingDeletion
    case ignored(reason: String)
    case captured(CapturedCorrectionEdit)
}

enum CorrectionDiffFilter {
    private static let maxContextRadius = 60
    private static let maxFragmentLength = 140
    private static let maxBothDiffLength = 48
    private static let maxSingleDiffLength = 120

    static func evaluate(
        insertedText: String,
        baselineText: String,
        insertionRangeUTF16: NSRange? = nil,
        latestText: String,
        appName: String = "",
        appBundleID: String = "",
        now: Date = Date()
    ) -> CorrectionDiffEvaluation {
        evaluateInternal(
            insertedText: insertedText,
            baselineText: baselineText,
            insertionRangeUTF16: insertionRangeUTF16,
            latestText: latestText,
            appName: appName,
            appBundleID: appBundleID,
            source: .autoObserved,
            now: now
        )
    }

    static func evaluateManualEdit(
        originalText: String,
        correctedText: String,
        appName: String = "Manual",
        now: Date = Date()
    ) -> CorrectionDiffEvaluation {
        evaluateInternal(
            insertedText: originalText,
            baselineText: originalText,
            insertionRangeUTF16: nil,
            latestText: correctedText,
            appName: appName,
            appBundleID: "",
            source: .manualHistory,
            now: now
        )
    }

    static func isFieldIntact(
        baselineText: String,
        latestText: String,
        insertedText: String
    ) -> Bool {
        let normalizedBaseline = normalizeNewlines(baselineText)
        let normalizedLatest = normalizeNewlines(latestText)
        let trimmedLatest = normalizedLatest.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedLatest.isEmpty else {
            return false
        }

        let trimmedBaseline = normalizedBaseline.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBaseline.isEmpty else {
            return true
        }
        if trimmedLatest == trimmedBaseline {
            return true
        }

        let trimmedInserted = normalizeNewlines(insertedText).trimmingCharacters(in: .whitespacesAndNewlines)
        let referenceLength = max(trimmedBaseline.count, trimmedInserted.count)
        if referenceLength >= 8 && trimmedLatest.count < max(2, referenceLength / 4) {
            return false
        }

        return true
    }

    static func containsInsertedText(
        _ insertedText: String,
        in baselineText: String,
        insertionRangeUTF16: NSRange? = nil
    ) -> Bool {
        let normalizedInserted = normalizeNewlines(insertedText)
        let normalizedBaseline = normalizeNewlines(baselineText)
        guard !normalizedInserted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return false
        }
        let baselineChars = Array(normalizedBaseline)
        let insertedChars = Array(normalizedInserted)
        return locateInsertedSpan(
            inserted: normalizedInserted,
            insertedChars: insertedChars,
            in: normalizedBaseline,
            baselineChars: baselineChars,
            rawBaseline: baselineText,
            insertionRangeUTF16: insertionRangeUTF16
        ) != nil
    }

    private static func evaluateInternal(
        insertedText: String,
        baselineText: String,
        insertionRangeUTF16: NSRange?,
        latestText: String,
        appName: String,
        appBundleID: String,
        source: CorrectionEditSource,
        now: Date
    ) -> CorrectionDiffEvaluation {
        let normalizedInserted = normalizeNewlines(insertedText)
        let normalizedBaseline = normalizeNewlines(baselineText)
        let normalizedLatest = normalizeNewlines(latestText)

        guard !normalizedInserted.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return .ignored(reason: "empty_inserted_text")
        }

        if normalizedBaseline == normalizedLatest {
            return .unchanged
        }

        if normalizedLatest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return .ignored(reason: "field_cleared")
        }

        let baselineChars = Array(normalizedBaseline)
        let insertedChars = Array(normalizedInserted)
        let latestChars = Array(normalizedLatest)

        guard let insertedSpan = locateInsertedSpan(
            inserted: normalizedInserted,
            insertedChars: insertedChars,
            in: normalizedBaseline,
            baselineChars: baselineChars,
            rawBaseline: baselineText,
            insertionRangeUTF16: insertionRangeUTF16
        ) else {
            return .ignored(reason: "inserted_text_not_found")
        }

        let insertStart = insertedSpan.lowerBound
        let insertEnd = insertedSpan.upperBound
        let anchoredInsertedChars = Array(baselineChars[insertStart..<insertEnd])

        // Step 4: Compute common prefix and common suffix in Character indices.
        let minLen = min(baselineChars.count, latestChars.count)
        var prefixLen = 0
        while prefixLen < minLen && baselineChars[prefixLen] == latestChars[prefixLen] {
            prefixLen += 1
        }

        var suffixLen = 0
        let maxSuffix = minLen - prefixLen
        while suffixLen < maxSuffix
            && baselineChars[baselineChars.count - 1 - suffixLen] == latestChars[latestChars.count - 1 - suffixLen]
        {
            suffixLen += 1
        }

        let baselineDiffEnd = baselineChars.count - suffixLen
        let latestDiffEnd = latestChars.count - suffixLen

        let beforeSpan = String(baselineChars[prefixLen..<baselineDiffEnd])
        let afterSpan = String(latestChars[prefixLen..<latestDiffEnd])

        // Check whether the edit is strictly outside the inserted span.
        if baselineDiffEnd <= insertStart {
            if source == .autoObserved {
                return .ignored(reason: "outside_inserted_range")
            }
        }
        let isAfterInsertedRegion = prefixLen > insertEnd
            && !baselineChars[insertEnd..<prefixLen].allSatisfy { $0.isWhitespace }
        if isAfterInsertedRegion {
            return .ignored(reason: "outside_inserted_range")
        }

        // Check punctuation/whitespace-only edits before tail-append and pending-deletion checks
        // so adding/removing trailing punctuation isn't misclassified.
        if normalizeForMeaningCheck(beforeSpan) == normalizeForMeaningCheck(afterSpan) {
            return .ignored(reason: "punctuation_or_whitespace_only")
        }

        if prefixLen >= insertEnd {
            let isPureTailAppend = beforeSpan.isEmpty
                && baselineChars[insertEnd..<prefixLen].allSatisfy { $0.isWhitespace }
            if source == .autoObserved {
                if isPureTailAppend {
                    return .ignored(reason: "pure_tail_append")
                }
                return .ignored(reason: "outside_inserted_range")
            } else {
                // For manual edits on a transcript, allow short ASCII word-suffix completions
                // (e.g. "Claud" -> "Claude") while still rejecting long tail appends.
                let isShortASCIIWordCompletion = isPureTailAppend
                    && prefixLen == insertEnd
                    && insertEnd > insertStart
                    && isASCIIWordChar(baselineChars[insertEnd - 1])
                    && !afterSpan.isEmpty
                    && afterSpan.count <= 8
                    && afterSpan.allSatisfy(isASCIIWordChar)
                if !isShortASCIIWordCompletion {
                    if isPureTailAppend {
                        return .ignored(reason: "pure_tail_append")
                    }
                    return .ignored(reason: "outside_inserted_range")
                }
            }
        }

        // Step 5: Pending deletion guard.
        if afterSpan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !beforeSpan.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return source == .autoObserved ? .pendingDeletion : .ignored(reason: "deletion_only")
        }

        // Step 6: Extract the edited inserted region and guard against whole-sentence rewrites.
        let trailingCount = baselineChars.count - insertEnd
        let finalInsertStart = min(insertStart, prefixLen)
        let rawFinalInsertEnd = suffixLen >= trailingCount
            ? (latestChars.count - trailingCount)
            : latestDiffEnd
        let finalInsertEnd = max(finalInsertStart, min(latestChars.count, rawFinalInsertEnd))
        let finalInsertedSlice = String(latestChars[finalInsertStart..<finalInsertEnd])

        let nonSpaceInsertedCount = anchoredInsertedChars.reduce(0) { $0 + ($1.isWhitespace ? 0 : 1) }
        if nonSpaceInsertedCount >= 4
            && finalInsertedSlice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        {
            return source == .autoObserved ? .pendingDeletion : .ignored(reason: "empty_final_slice")
        }

        if (beforeSpan.count > maxBothDiffLength && afterSpan.count > maxBothDiffLength)
            || beforeSpan.count > maxSingleDiffLength
            || afterSpan.count > maxSingleDiffLength
        {
            return .ignored(reason: "diff_too_long")
        }

        let unchangedPrefixInInsert = max(0, min(prefixLen, insertEnd) - insertStart)
        let unchangedSuffixInInsert = max(0, insertEnd - max(baselineDiffEnd, insertStart))
        let unchangedCount = min(anchoredInsertedChars.count, unchangedPrefixInInsert + unchangedSuffixInInsert)
        let unchangedRatio = Double(unchangedCount) / Double(max(1, anchoredInsertedChars.count))

        let rewriteLengthLimit = source == .manualHistory ? 24 : 16
        let rewriteUnchangedThreshold = source == .manualHistory ? 0.15 : 0.25
        if anchoredInsertedChars.count >= 6
            && unchangedRatio < rewriteUnchangedThreshold
            && max(beforeSpan.count, afterSpan.count) > rewriteLengthLimit
        {
            return .ignored(reason: "rewritten_too_much")
        }

        // Step 7: Expand changedBefore / changedAfter to ASCII word boundaries.
        var expandedBeforeStart = prefixLen
        var expandedBeforeEnd = baselineDiffEnd
        var expandedAfterStart = prefixLen
        var expandedAfterEnd = latestDiffEnd

        let leftTouchesASCII =
            (expandedBeforeStart < expandedBeforeEnd && isASCIIWordChar(baselineChars[expandedBeforeStart]))
            || (expandedAfterStart < expandedAfterEnd && isASCIIWordChar(latestChars[expandedAfterStart]))

        if leftTouchesASCII {
            while expandedBeforeStart > insertStart
                && expandedAfterStart > finalInsertStart
                && isASCIIWordChar(baselineChars[expandedBeforeStart - 1])
                && baselineChars[expandedBeforeStart - 1] == latestChars[expandedAfterStart - 1]
            {
                expandedBeforeStart -= 1
                expandedAfterStart -= 1
            }
        }

        let rightTouchesASCII =
            (expandedBeforeEnd > expandedBeforeStart && isASCIIWordChar(baselineChars[expandedBeforeEnd - 1]))
            || (expandedAfterEnd > expandedAfterStart && isASCIIWordChar(latestChars[expandedAfterEnd - 1]))

        if rightTouchesASCII {
            while expandedBeforeEnd < insertEnd
                && expandedAfterEnd < finalInsertEnd
                && isASCIIWordChar(baselineChars[expandedBeforeEnd])
                && baselineChars[expandedBeforeEnd] == latestChars[expandedAfterEnd]
            {
                expandedBeforeEnd += 1
                expandedAfterEnd += 1
            }
        }

        let changedBefore = String(baselineChars[expandedBeforeStart..<expandedBeforeEnd])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let changedAfter = String(latestChars[expandedAfterStart..<expandedAfterEnd])
            .trimmingCharacters(in: .whitespacesAndNewlines)

        // Step 8: Noise guards.
        if normalizeForMeaningCheck(changedBefore) == normalizeForMeaningCheck(changedAfter) {
            return .ignored(reason: "punctuation_or_whitespace_only")
        }

        if isNonLexical(changedAfter) {
            return .ignored(reason: "non_lexical_edit")
        }

        // Step 9: Compact local context trimming.
        let insertedFragment = compactContextFragment(
            chars: baselineChars,
            regionBounds: insertStart..<insertEnd,
            diffBounds: expandedBeforeStart..<expandedBeforeEnd
        )
        let finalFragment = compactContextFragment(
            chars: latestChars,
            regionBounds: finalInsertStart..<finalInsertEnd,
            diffBounds: expandedAfterStart..<expandedAfterEnd
        )

        let edit = CapturedCorrectionEdit(
            insertedFragment: insertedFragment,
            finalFragment: finalFragment,
            changedBefore: changedBefore,
            changedAfter: changedAfter,
            appName: appName,
            appBundleID: appBundleID,
            source: source,
            createdAt: now,
            status: .pending
        )
        return .captured(edit)
    }

    private static func normalizeNewlines(_ text: String) -> String {
        guard text.contains("\r") else { return text }
        return text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    private static func locateInsertedSpan(
        inserted: String,
        insertedChars: [Character],
        in baseline: String,
        baselineChars: [Character],
        rawBaseline: String,
        insertionRangeUTF16: NSRange?
    ) -> Range<Int>? {
        if let insertionRangeUTF16,
           insertionRangeUTF16.location >= 0,
           insertionRangeUTF16.length > 0
        {
            if let mappedRange = characterRange(
                forUTF16Range: insertionRangeUTF16,
                rawBaseline: rawBaseline,
                normalizedBaseline: baseline
            ) {
                let candidate = String(baselineChars[mappedRange])
                if candidate == inserted
                    || candidate.trimmingCharacters(in: .whitespacesAndNewlines)
                        == inserted.trimmingCharacters(in: .whitespacesAndNewlines)
                {
                    return mappedRange
                }

                // Check a small neighborhood around the hinted range in case cursor range was slightly offset.
                let searchLower = max(0, mappedRange.lowerBound - 4)
                let searchUpper = min(baselineChars.count, mappedRange.upperBound + 4)
                if let nearby = findLastSubsequence(
                    insertedChars,
                    in: baselineChars,
                    within: searchLower..<searchUpper
                ) {
                    return nearby
                }
            }
        }

        // Fallback: search for inserted text in baseline, preferring the last occurrence.
        if let exact = findLastSubsequence(insertedChars, in: baselineChars, within: 0..<baselineChars.count) {
            return exact
        }

        let trimmedInserted = inserted.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedChars = Array(trimmedInserted)
        if trimmedChars.count >= 2, trimmedChars.count != insertedChars.count {
            return findLastSubsequence(trimmedChars, in: baselineChars, within: 0..<baselineChars.count)
        }

        return nil
    }

    private static func characterRange(
        forUTF16Range range: NSRange,
        rawBaseline: String,
        normalizedBaseline: String
    ) -> Range<Int>? {
        let source = rawBaseline.contains("\r") ? rawBaseline : normalizedBaseline
        let utf16Count = source.utf16.count
        guard range.location >= 0,
              range.length >= 0,
              range.location + range.length <= utf16Count
        else {
            return nil
        }

        let startUTF16 = String.Index(utf16Offset: range.location, in: source)
        let endUTF16 = String.Index(utf16Offset: range.location + range.length, in: source)
        guard let startIndex = startUTF16.samePosition(in: source),
              let endIndex = endUTF16.samePosition(in: source)
        else {
            return nil
        }

        let startCharOffset = source.distance(from: source.startIndex, to: startIndex)
        let endCharOffset = source.distance(from: source.startIndex, to: endIndex)

        let normalizedCount = normalizedBaseline.count
        guard startCharOffset >= 0,
              endCharOffset >= startCharOffset,
              endCharOffset <= normalizedCount
        else {
            return nil
        }
        return startCharOffset..<endCharOffset
    }

    private static func findLastSubsequence(
        _ needle: [Character],
        in haystack: [Character],
        within bounds: Range<Int>
    ) -> Range<Int>? {
        guard !needle.isEmpty else { return nil }
        let spanLength = bounds.upperBound - bounds.lowerBound
        guard needle.count <= spanLength else { return nil }

        let lastStart = bounds.upperBound - needle.count
        for start in stride(from: lastStart, through: bounds.lowerBound, by: -1) {
            var matched = true
            for offset in 0..<needle.count {
                if haystack[start + offset] != needle[offset] {
                    matched = false
                    break
                }
            }
            if matched {
                return start..<(start + needle.count)
            }
        }
        return nil
    }

    private static func isASCIIWordChar(_ ch: Character) -> Bool {
        ch.isASCII && (ch.isLetter || ch.isNumber || ch == "_")
    }

    private static func normalizeForMeaningCheck(_ text: String) -> String {
        String(
            text.unicodeScalars.filter { scalar in
                !CharacterSet.whitespacesAndNewlines.contains(scalar)
                    && !CharacterSet.punctuationCharacters.contains(scalar)
            }
        )
    }

    private static func isNonLexical(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return true }

        let lowercased = trimmed.lowercased()
        if lowercased.contains("http://") || lowercased.contains("https://") {
            return true
        }

        for scalar in trimmed.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar)
                && scalar != "\n"
                && scalar != "\t"
            {
                return true
            }
        }

        let hasLetter = trimmed.unicodeScalars.contains { CharacterSet.letters.contains($0) }
        return !hasLetter
    }

    private static func compactContextFragment(
        chars: [Character],
        regionBounds: Range<Int>,
        diffBounds: Range<Int>
    ) -> String {
        guard !chars.isEmpty, regionBounds.lowerBound < regionBounds.upperBound else {
            return ""
        }

        let clampedDiffStart = max(regionBounds.lowerBound, min(regionBounds.upperBound, diffBounds.lowerBound))
        let clampedDiffEnd = max(clampedDiffStart, min(regionBounds.upperBound, diffBounds.upperBound))

        let diffLength = clampedDiffEnd - clampedDiffStart
        let availableContext = max(0, maxFragmentLength - diffLength)
        let effectiveRadius = min(maxContextRadius, availableContext / 2)

        var start = max(regionBounds.lowerBound, clampedDiffStart - effectiveRadius)
        var end = min(regionBounds.upperBound, clampedDiffEnd + effectiveRadius)

        // If one side hit a region boundary, lend remaining budget to the other side.
        let usedLength = end - start
        if usedLength < maxFragmentLength {
            let remaining = maxFragmentLength - usedLength
            let extraLeft = min(start - regionBounds.lowerBound, remaining)
            start -= extraLeft
            let remainingAfterLeft = remaining - extraLeft
            let extraRight = min(regionBounds.upperBound - end, remainingAfterLeft)
            end += extraRight
        }

        // Avoid slicing an ASCII word in half at the outer context edges when trimming occurred.
        if start > regionBounds.lowerBound && start < clampedDiffStart && isASCIIWordChar(chars[start]) && isASCIIWordChar(chars[start - 1]) {
            var adjusted = start
            let limit = min(clampedDiffStart, start + 12)
            while adjusted < limit && isASCIIWordChar(chars[adjusted]) {
                adjusted += 1
            }
            if adjusted < clampedDiffStart {
                start = adjusted
            }
        }

        if end < regionBounds.upperBound && end > clampedDiffEnd && isASCIIWordChar(chars[end - 1]) && isASCIIWordChar(chars[end]) {
            var adjusted = end
            let limit = max(clampedDiffEnd, end - 12)
            while adjusted > limit && isASCIIWordChar(chars[adjusted - 1]) {
                adjusted -= 1
            }
            if adjusted > clampedDiffEnd {
                end = adjusted
            }
        }

        return String(chars[start..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
