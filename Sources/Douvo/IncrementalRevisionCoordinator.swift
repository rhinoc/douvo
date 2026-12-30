import Foundation

struct IncrementalRevisionPolicy: Sendable, Equatable {
    let activationSeconds: TimeInterval
    let minChunkChars: Int
    let maxChunkChars: Int
    let clauseFallbackChars: Int
    let tailSafetyChars: Int
    let requiredStableUpdates: Int

    static let `default` = IncrementalRevisionPolicy(
        activationSeconds: 15,
        minChunkChars: 60,
        maxChunkChars: 220,
        clauseFallbackChars: 140,
        tailSafetyChars: 20,
        requiredStableUpdates: 3
    )
}

enum IncrementalTranscriptAligner {
    struct AlignmentResult: Equatable, Sendable {
        let tailText: String
        let exactPrefixMatch: Bool
    }

    /// Aligns an already-committed raw prefix against a newer or final transcript.
    ///
    /// - Exact prefix matches succeed immediately.
    /// - When punctuation, whitespace, or ASCII casing shifts (e.g. Android two-pass
    ///   finalization), alignment still succeeds if the spoken characters (letters &
    ///   digits) match exactly. If any spoken character changed, returns `nil` so the
    ///   caller can safely fall back to single-shot revision without losing ASR fixes.
    static func align(coveredPrefix: String, in text: String) -> AlignmentResult? {
        guard !coveredPrefix.isEmpty else {
            return AlignmentResult(tailText: text, exactPrefixMatch: true)
        }
        if text.hasPrefix(coveredPrefix) {
            return AlignmentResult(
                tailText: String(text.dropFirst(coveredPrefix.count)),
                exactPrefixMatch: true
            )
        }

        let coveredSpoken = spokenCharacters(in: coveredPrefix).map(\.character)
        guard !coveredSpoken.isEmpty else {
            return nil
        }

        let targetSpoken = spokenCharacters(in: text)
        guard targetSpoken.count >= coveredSpoken.count else {
            return nil
        }

        for idx in 0..<coveredSpoken.count {
            if targetSpoken[idx].character != coveredSpoken[idx] {
                return nil
            }
        }

        var tailStart = targetSpoken[coveredSpoken.count - 1].endIndex
        // Consume punctuation/whitespace attached to the end of the covered prefix
        // so the tail turn does not start with a stray punctuation mark.
        while tailStart < text.endIndex {
            let ch = text[tailStart]
            if ch.isWhitespace || isTrailingBoundaryPunctuation(ch) {
                tailStart = text.index(after: tailStart)
            } else {
                break
            }
        }

        return AlignmentResult(
            tailText: String(text[tailStart...]),
            exactPrefixMatch: false
        )
    }

    private struct SpokenCharacter {
        let character: Character
        let endIndex: String.Index
    }

    private static func spokenCharacters(in text: String) -> [SpokenCharacter] {
        var result: [SpokenCharacter] = []
        result.reserveCapacity(text.count)
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(after: index)
            let ch = text[index]
            if ch.isLetter || ch.isNumber {
                let lowered = String(ch).lowercased()
                if let first = lowered.first {
                    result.append(SpokenCharacter(character: first, endIndex: next))
                }
            }
            index = next
        }
        return result
    }

    private static func isTrailingBoundaryPunctuation(_ ch: Character) -> Bool {
        switch ch {
        case "，", "。", "！", "？", "；", "：", "、", "…", ",", ".", "!", "?", ";", ":":
            return true
        default:
            return false
        }
    }
}

struct IncrementalTranscriptChunker: Sendable {
    let policy: IncrementalRevisionPolicy

    private(set) var committedRawText: String = ""
    private(set) var hasPrefixRegression: Bool = false

    private var previousSnapshot: String = ""
    private var stableCandidate: String = ""
    private var stableCandidateCount: Int = 0

    init(policy: IncrementalRevisionPolicy = .default) {
        self.policy = policy
    }

    mutating func ingest(
        fullText: String,
        nativeStablePrefix: String?,
        elapsedSeconds: TimeInterval
    ) -> [String] {
        guard !hasPrefixRegression else { return [] }

        if !committedRawText.isEmpty,
           IncrementalTranscriptAligner.align(coveredPrefix: committedRawText, in: fullText) == nil {
            hasPrefixRegression = true
            return []
        }

        let eligiblePrefix = resolveEligibleStablePrefix(
            fullText: fullText,
            nativeStablePrefix: nativeStablePrefix
        )

        guard elapsedSeconds >= policy.activationSeconds else {
            return []
        }
        guard !eligiblePrefix.isEmpty else {
            return []
        }

        guard let aligned = IncrementalTranscriptAligner.align(
            coveredPrefix: committedRawText,
            in: eligiblePrefix
        ) else {
            if !committedRawText.isEmpty {
                hasPrefixRegression = true
            }
            return []
        }

        var remaining = aligned.tailText
        var emitted: [String] = []

        while let cutIndex = nextCutIndex(in: remaining) {
            let chunk = String(remaining[..<cutIndex])
            let trimmed = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
            remaining = String(remaining[cutIndex...])
            if !trimmed.isEmpty {
                committedRawText += chunk
                emitted.append(trimmed)
            } else {
                committedRawText += chunk
            }
        }

        return emitted
    }

    private mutating func resolveEligibleStablePrefix(
        fullText: String,
        nativeStablePrefix: String?
    ) -> String {
        if let nativeStablePrefix, !nativeStablePrefix.isEmpty {
            previousSnapshot = fullText
            return nativeStablePrefix
        }

        let common = Self.longestCommonPrefix(previousSnapshot, fullText)
        previousSnapshot = fullText

        let safeLimit = max(0, fullText.count - policy.tailSafetyChars)
        let safeCommon = safeLimit > 0 ? String(common.prefix(safeLimit)) : ""

        guard !safeCommon.isEmpty else {
            stableCandidate = ""
            stableCandidateCount = 0
            return ""
        }

        if !stableCandidate.isEmpty, safeCommon.hasPrefix(stableCandidate) {
            stableCandidateCount += 1
        } else {
            stableCandidate = safeCommon
            stableCandidateCount = 1
        }

        guard stableCandidateCount >= policy.requiredStableUpdates else {
            return ""
        }

        // Advance stableCandidate once the earlier candidate has been confirmed stable.
        let confirmed = stableCandidate
        if safeCommon.count > stableCandidate.count {
            stableCandidate = safeCommon
            stableCandidateCount = 1
        }
        return confirmed
    }

    private func nextCutIndex(in text: String) -> String.Index? {
        guard text.count >= policy.minChunkChars else {
            return nil
        }

        let strongEnders: Set<Character> = ["。", "！", "？", "\n", ".", "!", "?"]
        let clauseEnders: Set<Character> = ["，", "、", "；", "：", ",", ";", ":"]

        var count = 0
        var lastStrongCut: String.Index?
        var lastClauseCut: String.Index?
        var lastWhitespaceCut: String.Index?

        var index = text.startIndex
        while index < text.endIndex, count < policy.maxChunkChars {
            let ch = text[index]
            let next = text.index(after: index)
            count += 1

            if count >= policy.minChunkChars {
                if strongEnders.contains(ch) {
                    if Self.isValidSentenceEnder(ch, at: index, next: next, in: text) {
                        lastStrongCut = next
                    }
                } else if clauseEnders.contains(ch) {
                    lastClauseCut = next
                } else if ch.isWhitespace {
                    lastWhitespaceCut = next
                }
            }
            index = next
        }

        if let lastStrongCut {
            return lastStrongCut
        }
        if text.count >= policy.clauseFallbackChars {
            if let lastClauseCut {
                return lastClauseCut
            }
            if text.count >= policy.maxChunkChars, let lastWhitespaceCut {
                return lastWhitespaceCut
            }
            if text.count >= policy.maxChunkChars {
                return index
            }
        }
        return nil
    }

    /// Avoids splitting inside decimals (e.g. "3.14") or filenames (e.g. "README.md").
    private static func isValidSentenceEnder(
        _ ch: Character,
        at index: String.Index,
        next: String.Index,
        in text: String
    ) -> Bool {
        guard ch == "." else { return true }
        if next == text.endIndex { return true }
        let nextChar = text[next]
        return nextChar.isWhitespace || nextChar.isNewline
    }

    static func longestCommonPrefix(_ lhs: String, _ rhs: String) -> String {
        var leftIndex = lhs.startIndex
        var rightIndex = rhs.startIndex
        while leftIndex < lhs.endIndex, rightIndex < rhs.endIndex, lhs[leftIndex] == rhs[rightIndex] {
            leftIndex = lhs.index(after: leftIndex)
            rightIndex = rhs.index(after: rightIndex)
        }
        return String(lhs[..<leftIndex])
    }
}

enum IncrementalOutputJoiner {
    static func join(_ segments: [String], punctuationStyle: PunctuationStyle) -> String {
        let nonEmpty = segments
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return "" }

        var combined = nonEmpty[0]
        for segment in nonEmpty.dropFirst() {
            if punctuationStyle == .spaces {
                combined = combined.trimmingCharacters(in: .whitespaces)
                    + " "
                    + segment.trimmingCharacters(in: .whitespaces)
            } else if needsSpaceBetween(combined, segment) {
                combined += " " + segment
            } else {
                combined += segment
            }
        }

        return LocalLLMPostProcessor.applyPunctuationStyle(
            to: combined,
            style: punctuationStyle
        )
    }

    private static func needsSpaceBetween(_ left: String, _ right: String) -> Bool {
        guard let last = left.last, let first = right.first else { return false }
        if last.isWhitespace || first.isWhitespace { return false }
        if isCJKOrCJKPunctuation(last) || isCJKOrCJKPunctuation(first) {
            return false
        }
        return true
    }

    private static func isCJKOrCJKPunctuation(_ ch: Character) -> Bool {
        for scalar in ch.unicodeScalars {
            let v = scalar.value
            if (0x4E00...0x9FFF).contains(v)
                || (0x3400...0x4DBF).contains(v)
                || (0x3000...0x303F).contains(v)
                || (0xFF00...0xFFEF).contains(v) {
                return true
            }
        }
        return false
    }
}

protocol IncrementalRevisionTurnClient: Sendable {
    var backendName: String { get }
    var modelName: String { get }

    func reviseTurn(
        chunk: String,
        isFirstTurn: Bool,
        instructions: String,
        userPrompt: String,
        generationProfile: LocalLLMGenerationProfile
    ) async throws -> String

    func release() async
}

enum IncrementalFinalizationOutcome: Sendable {
    case completed(LocalLLMPostprocessResult)
    case fallback(reason: String, backgroundTurns: Int)
}

actor IncrementalRevisionCoordinator {
    static let turnsSystemPromptNote = """
    # 分段口述
    - 本次口述分成多条消息依次送来，后一条接着前一条说
    - 每次只输出最新这一条整理后的正文，不要重复前面已经输出过的内容
    - 前面各条只用于理解指代、术语、列表编号和语气连贯性
    """

    private let turnClient: any IncrementalRevisionTurnClient
    private let basePromptConfiguration: LocalLLMPromptConfiguration
    private let intermediatePromptConfiguration: LocalLLMPromptConfiguration
    private let continuationPromptConfiguration: LocalLLMPromptConfiguration
    private let policy: IncrementalRevisionPolicy

    private var chunker: IncrementalTranscriptChunker
    private var pendingChunks: [String] = []
    private var completedOutputs: [String] = []
    private var cachedFirstTurnInstructions: String?
    private var workerTask: Task<Void, Never>?
    private var isBroken = false
    private var brokenReason: String?
    private var isCancelled = false
    private var didStartAnyTurn = false
    private var totalBackgroundGenerateMs = 0

    init(
        turnClient: any IncrementalRevisionTurnClient,
        promptConfiguration: LocalLLMPromptConfiguration,
        policy: IncrementalRevisionPolicy = .default
    ) {
        self.turnClient = turnClient
        self.basePromptConfiguration = promptConfiguration
        let intermediate = Self.makeTurnPromptConfiguration(from: promptConfiguration)
        self.intermediatePromptConfiguration = intermediate
        self.continuationPromptConfiguration = Self.makeContinuationTurnPromptConfiguration(from: intermediate)
        self.policy = policy
        self.chunker = IncrementalTranscriptChunker(policy: policy)
    }

    static func makeContinuationTurnPromptConfiguration(
        from firstTurnConfiguration: LocalLLMPromptConfiguration
    ) -> LocalLLMPromptConfiguration {
        LocalLLMPromptConfiguration(
            systemPromptTemplate: firstTurnConfiguration.systemPromptTemplate,
            userPromptTemplate: firstTurnConfiguration.userPromptTemplate,
            vocabulary: firstTurnConfiguration.vocabulary,
            punctuationStyle: firstTurnConfiguration.punctuationStyle,
            removeFillerWords: firstTurnConfiguration.removeFillerWords,
            softenEmotionalLanguage: firstTurnConfiguration.softenEmotionalLanguage,
            outputStyle: firstTurnConfiguration.outputStyle,
            outputStyleStrength: firstTurnConfiguration.outputStyleStrength,
            customOutputStyleInstruction: firstTurnConfiguration.customOutputStyleInstruction,
            environmentContext: "",
            activeAppBundleID: firstTurnConfiguration.activeAppBundleID,
            userIdentity: firstTurnConfiguration.userIdentity,
            selectedText: "",
            translationLanguage: "",
            recentDictationContext: ""
        )
    }

    static func makeTurnPromptConfiguration(
        from base: LocalLLMPromptConfiguration
    ) -> LocalLLMPromptConfiguration {
        // Keep internal sentence punctuation during intermediate turns even when the user
        // selected `.omitFinal`; final trailing punctuation is stripped once after joining.
        let turnPunctuationStyle: PunctuationStyle = base.punctuationStyle == .omitFinal
            ? .complete
            : base.punctuationStyle
        let turnsSystemTemplate = base.systemPromptTemplate.trimmingCharacters(in: .whitespacesAndNewlines)
            + "\n\n"
            + turnsSystemPromptNote
        return LocalLLMPromptConfiguration(
            systemPromptTemplate: turnsSystemTemplate,
            userPromptTemplate: base.userPromptTemplate,
            vocabulary: base.vocabulary,
            punctuationStyle: turnPunctuationStyle,
            removeFillerWords: base.removeFillerWords,
            softenEmotionalLanguage: base.softenEmotionalLanguage,
            outputStyle: base.outputStyle,
            outputStyleStrength: base.outputStyleStrength,
            customOutputStyleInstruction: base.customOutputStyleInstruction,
            environmentContext: base.environmentContext,
            activeAppBundleID: base.activeAppBundleID,
            userIdentity: base.userIdentity,
            selectedText: "",
            translationLanguage: "",
            recentDictationContext: base.recentDictationContext
        )
    }

    func handleUpdate(
        fullText: String,
        nativeStablePrefix: String?,
        elapsedSeconds: TimeInterval
    ) {
        guard !isCancelled, !isBroken else { return }

        let newChunks = chunker.ingest(
            fullText: fullText,
            nativeStablePrefix: nativeStablePrefix,
            elapsedSeconds: elapsedSeconds
        )
        if chunker.hasPrefixRegression {
            markBroken(reason: "prefix_regression")
            return
        }
        guard !newChunks.isEmpty else { return }

        pendingChunks.append(contentsOf: newChunks)
        ensureWorkerRunning()
    }

    func cancel() async {
        guard !isCancelled else { return }
        isCancelled = true
        pendingChunks.removeAll()
        workerTask?.cancel()
        workerTask = nil
        await turnClient.release()
    }

    func finalize(finalRawText: String) async -> IncrementalFinalizationOutcome {
        let finalizeStart = ProcessInfo.processInfo.systemUptime
        let backgroundTurnsBeforeWait = completedOutputs.count

        guard !isCancelled else {
            await turnClient.release()
            return .fallback(reason: "cancelled", backgroundTurns: backgroundTurnsBeforeWait)
        }

        // If no background work was ever queued, stay on the standard single-shot path.
        if !didStartAnyTurn && pendingChunks.isEmpty && completedOutputs.isEmpty {
            await turnClient.release()
            return .fallback(reason: "not_triggered", backgroundTurns: 0)
        }

        // Check alignment early before waiting on remaining queued turns.
        guard let alignment = IncrementalTranscriptAligner.align(
            coveredPrefix: chunker.committedRawText,
            in: finalRawText
        ) else {
            markBroken(reason: "prefix_mismatch")
            await turnClient.release()
            return .fallback(reason: "prefix_mismatch", backgroundTurns: backgroundTurnsBeforeWait)
        }

        // Drain any in-flight or queued background chunks in order.
        if let worker = workerTask {
            await worker.value
        }

        guard !isCancelled else {
            await turnClient.release()
            return .fallback(reason: "cancelled", backgroundTurns: completedOutputs.count)
        }
        guard !isBroken else {
            let reason = brokenReason ?? "turn_failed"
            await turnClient.release()
            return .fallback(reason: reason, backgroundTurns: completedOutputs.count)
        }

        let completedBackgroundTurns = completedOutputs.count
        var allOutputs = completedOutputs
        let trimmedTail = alignment.tailText.trimmingCharacters(in: .whitespacesAndNewlines)
        var tailGenerateMs = 0

        if !trimmedTail.isEmpty {
            let tailStart = ProcessInfo.processInfo.systemUptime
            do {
                let tailCleaned = try await runSingleTurn(
                    chunk: trimmedTail,
                    isFirstTurn: allOutputs.isEmpty
                )
                tailGenerateMs = Self.milliseconds(since: tailStart)
                allOutputs.append(tailCleaned)
            } catch {
                await turnClient.release()
                AppLog.error("Incremental tail revision failed; falling back to single-shot error=\(error.localizedDescription)")
                return .fallback(reason: "tail_failed", backgroundTurns: completedBackgroundTurns)
            }
        }

        let joined = IncrementalOutputJoiner.join(
            allOutputs,
            punctuationStyle: basePromptConfiguration.punctuationStyle
        )
        await turnClient.release()

        guard LocalLLMPostProcessor.isUsableCorrection(
            joined,
            original: finalRawText,
            recentDictationContext: basePromptConfiguration.recentDictationContext,
            environmentContext: basePromptConfiguration.environmentContext,
            selectedText: basePromptConfiguration.selectedText,
            translationLanguage: basePromptConfiguration.translationLanguage
        ) else {
            return .fallback(reason: "final_validation_rejected", backgroundTurns: completedBackgroundTurns)
        }

        let totalPostStopMs = Self.milliseconds(since: finalizeStart)
        let timings = [
            TraceTiming(
                name: "correction.incremental_tail",
                milliseconds: tailGenerateMs,
                metadata: [
                    "tail_chars": String(trimmedTail.count),
                    "exact_prefix_match": String(alignment.exactPrefixMatch)
                ]
            ),
            TraceTiming(
                name: "correction.total",
                milliseconds: totalPostStopMs,
                metadata: [
                    "incremental": "true",
                    "turns": String(allOutputs.count),
                    "background_turns": String(completedBackgroundTurns),
                    "background_generate_ms": String(totalBackgroundGenerateMs)
                ]
            )
        ]

        let metadata: [String: String] = [
            "backend": turnClient.backendName,
            "model": turnClient.modelName,
            "outcome": joined == finalRawText ? "unchanged" : "corrected",
            "incremental_enabled": "true",
            "incremental_outcome": "completed",
            "incremental_turns": String(allOutputs.count),
            "incremental_background_turns": String(completedBackgroundTurns),
            "incremental_tail_chars": String(trimmedTail.count),
            "incremental_exact_prefix_match": String(alignment.exactPrefixMatch),
            "output_chars": String(joined.count)
        ]

        let result = LocalLLMPostprocessResult(
            text: joined,
            timings: timings,
            metadata: metadata,
            debugInfo: LocalLLMPostprocessDebugInfo(
                systemPrompt: cachedFirstTurnInstructions ?? LocalLLMPostProcessor.correctionInstructions(
                    for: trimmedTail,
                    configuration: intermediatePromptConfiguration
                ),
                userPrompt: trimmedTail,
                rawResponse: joined,
                cleanedResponse: joined
            )
        )
        return .completed(result)
    }

    private func ensureWorkerRunning() {
        guard workerTask == nil, !isCancelled, !isBroken else { return }
        workerTask = Task { [weak self] in
            await self?.drainPendingChunks()
        }
    }

    private func drainPendingChunks() async {
        defer { workerTask = nil }
        while !pendingChunks.isEmpty, !isCancelled, !isBroken {
            let chunk = pendingChunks.removeFirst()
            didStartAnyTurn = true
            let turnStart = ProcessInfo.processInfo.systemUptime
            do {
                let cleaned = try await runSingleTurn(
                    chunk: chunk,
                    isFirstTurn: completedOutputs.isEmpty
                )
                guard !isCancelled, !isBroken else { return }
                totalBackgroundGenerateMs += Self.milliseconds(since: turnStart)
                completedOutputs.append(cleaned)
                AppLog.info(
                    "Incremental revision background turn completed turn=\(completedOutputs.count) chunkChars=\(chunk.count) outputChars=\(cleaned.count) ms=\(Self.milliseconds(since: turnStart))"
                )
            } catch {
                if !isCancelled {
                    AppLog.error("Incremental background turn failed; will fall back on stop error=\(error.localizedDescription)")
                    markBroken(reason: "background_turn_failed")
                }
                return
            }
        }
    }

    private func runSingleTurn(chunk: String, isFirstTurn: Bool) async throws -> String {
        let instructions: String
        let userPrompt: String
        if isFirstTurn {
            let promptBundle = LocalLLMPostProcessor.buildCorrectionPrompts(
                for: chunk,
                configuration: intermediatePromptConfiguration
            )
            instructions = promptBundle.instructions
            userPrompt = promptBundle.userPrompt
            cachedFirstTurnInstructions = instructions
        } else {
            // Turn 2+ reuses the system prompt and environment/recent context already established
            // in Turn 1's conversation history / KV cache, avoiding O(turns) duplication.
            instructions = ""
            userPrompt = LocalLLMPostProcessor.correctionPrompt(
                for: chunk,
                configuration: continuationPromptConfiguration
            )
        }
        let profile = LocalLLMGenerationProfile.currentCorrection(for: chunk)
        let rawResponse = try await turnClient.reviseTurn(
            chunk: chunk,
            isFirstTurn: isFirstTurn,
            instructions: instructions,
            userPrompt: userPrompt,
            generationProfile: profile
        )
        let cleaned = LocalLLMPostProcessor.cleanCorrectionResponse(rawResponse)
        guard LocalLLMPostProcessor.isUsableCorrection(
            cleaned,
            original: chunk,
            recentDictationContext: basePromptConfiguration.recentDictationContext,
            environmentContext: basePromptConfiguration.environmentContext,
            selectedText: basePromptConfiguration.selectedText,
            translationLanguage: basePromptConfiguration.translationLanguage
        ) else {
            throw IncrementalRevisionError.turnValidationRejected
        }
        return cleaned
    }

    private func markBroken(reason: String) {
        isBroken = true
        if brokenReason == nil {
            brokenReason = reason
        }
        pendingChunks.removeAll()
        workerTask?.cancel()
        workerTask = nil
    }

    private static func milliseconds(since start: TimeInterval) -> Int {
        Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
    }
}

enum IncrementalRevisionError: LocalizedError {
    case turnValidationRejected
    case localModelUnavailable

    var errorDescription: String? {
        switch self {
        case .turnValidationRejected:
            return "Incremental revision turn output failed validation."
        case .localModelUnavailable:
            return "Local MLX model is unavailable for incremental revision."
        }
    }
}
