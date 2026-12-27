import Foundation

struct ASRLabOptions: Equatable {
    let audioURL: URL
    let selection: ASRProviderSelection
    let context: String
    let vocabulary: String
    let localModelID: String?
    let appleLocale: String?
    let benchmarkSpeculative: Bool

    init(
        audioURL: URL,
        selection: ASRProviderSelection,
        context: String = "",
        vocabulary: String = "",
        localModelID: String? = nil,
        appleLocale: String? = nil,
        benchmarkSpeculative: Bool = false
    ) {
        self.audioURL = audioURL
        self.selection = selection
        self.context = context
        self.vocabulary = vocabulary
        self.localModelID = localModelID
        self.appleLocale = appleLocale
        self.benchmarkSpeculative = benchmarkSpeculative
    }
}

enum ASRLabCommand {
    static func options(from arguments: [String]) throws -> ASRLabOptions {
        guard let commandIndex = arguments.firstIndex(of: "--asr-lab"),
              arguments.indices.contains(commandIndex + 1) else {
            throw commandError("Usage: Douvo --asr-lab <audio-file> [--providers web,android,bageshuo,chatterfly,local] [--vocabulary <terms>]")
        }

        let audioURL = URL(fileURLWithPath: arguments[commandIndex + 1])
        let selection: ASRProviderSelection
        let providersFlag = arguments.firstIndex(of: "--providers")
            ?? arguments.firstIndex(of: "--provider")
        if let providersFlag {
            guard arguments.indices.contains(providersFlag + 1),
                  let parsed = ASRProviderSelection.parse(arguments[providersFlag + 1]) else {
                throw commandError("Invalid ASR providers; expected a comma-separated list of web, android, bageshuo, chatterfly, and local")
            }
            selection = parsed
        } else {
            selection = ASRProviderSelection(.android)
        }

        let context: String
        if let contextIndex = arguments.firstIndex(of: "--context") {
            guard arguments.indices.contains(contextIndex + 1) else {
                throw commandError("Missing value after --context")
            }
            context = arguments[contextIndex + 1]
        } else {
            context = ""
        }

        let vocabulary: String
        if let vocabularyIndex = arguments.firstIndex(of: "--vocabulary") {
            guard arguments.indices.contains(vocabularyIndex + 1) else {
                throw commandError("Missing value after --vocabulary")
            }
            vocabulary = arguments[vocabularyIndex + 1]
        } else {
            vocabulary = ""
        }

        let localModelID: String?
        if let modelIndex = arguments.firstIndex(of: "--local-model") {
            guard arguments.indices.contains(modelIndex + 1) else {
                throw commandError("Missing value after --local-model")
            }
            localModelID = arguments[modelIndex + 1]
        } else {
            localModelID = nil
        }

        let appleLocale: String?
        if let localeIndex = arguments.firstIndex(of: "--locale") {
            guard arguments.indices.contains(localeIndex + 1) else {
                throw commandError("Missing value after --locale")
            }
            appleLocale = arguments[localeIndex + 1]
        } else {
            appleLocale = nil
        }

        let benchmarkSpeculative = arguments.contains("--benchmark-speculative")

        return ASRLabOptions(
            audioURL: audioURL,
            selection: selection,
            context: context,
            vocabulary: vocabulary,
            localModelID: localModelID,
            appleLocale: appleLocale,
            benchmarkSpeculative: benchmarkSpeculative
        )
    }

    static func run(arguments: [String]) async -> Int32 {
        do {
            let options = try options(from: arguments)
            guard FileManager.default.fileExists(atPath: options.audioURL.path) else {
                throw commandError("ASR lab audio file does not exist: \(options.audioURL.path)")
            }

            let localModelOverride: LocalASRModel?
            if let modelID = options.localModelID {
                guard let resolved = LocalASRModel(rawValue: modelID) else {
                    let known = LocalASRModel.builtInCases.map(\.rawValue).joined(separator: ", ")
                    throw commandError("Unknown --local-model '\(modelID)'. Built-in options: \(known)")
                }
                localModelOverride = resolved
            } else {
                localModelOverride = nil
            }

            if options.benchmarkSpeculative {
                let targetModel = localModelOverride ?? LocalASRSettingsStore.model
                try await runSpeculativeBenchmark(
                    audioURL: options.audioURL,
                    model: targetModel,
                    vocabulary: options.vocabulary,
                    context: options.context
                )
                return 0
            }

            let result = try await ASRDemoDiagnosticRunner.run(
                selection: options.selection,
                audioURL: options.audioURL,
                androidContext: options.context,
                androidVocabulary: options.vocabulary,
                localModel: localModelOverride,
                appleLocaleIdentifier: options.appleLocale
            )
            print("ASR lab result: \(result.summary)")
            for provider in result.transcriptsByProvider.keys.sorted() {
                print("ASR lab transcript [\(provider)]: \(result.transcriptsByProvider[provider] ?? "")")
            }
            return result.isHealthy ? 0 : 1
        } catch {
            fputs("ASR lab failed: \(error.localizedDescription)\n", stderr)
            return 1
        }
    }

    private static func runSpeculativeBenchmark(
        audioURL: URL,
        model: LocalASRModel,
        vocabulary: String,
        context: String
    ) async throws {
        guard model.engineKind == .qwen3ASR else {
            throw commandError("--benchmark-speculative only supports Qwen3-ASR models (got \(model.displayName))")
        }
        guard model.isDownloaded else {
            throw commandError("Model \(model.displayName) is not downloaded.")
        }
        let packets = try DemoASRAudioPipeline.packets(from: audioURL, selection: ASRProviderSelection(.local))
        let samples = packets.localFloatSamples
        let trimmed = LocalASRAudioSegmenter.trimSilence(samples)
        let audio = trimmed.hasSpeech ? trimmed.trimmed : samples
        let audioSeconds = Double(audio.count) / Double(Qwen3ASRModel.sampleRate)

        let hotwords = VocabularyLexicon.rankedASRHotwords(
            from: vocabulary,
            activeAppBundleID: "",
            contextText: context,
            limit: 80
        )

        let draftInfo = model.recommendedDFlashDraft
        print("Speculative benchmark model=\(model.displayName) audio=\(String(format: "%.2f", audioSeconds))s draft=\(draftInfo?.repositoryID ?? "none") draftDownloaded=\(draftInfo?.isDownloaded ?? false)")

        // Warm up model + draft in memory before timed runs.
        _ = try await LocalASREngine.shared.transcribeFinal(
            model: model,
            samples: Array(audio.prefix(16_000)),
            hotwords: hotwords,
            previousTranscript: "",
            hasWeakTrailingAudio: false,
            useSpeculativeDecoding: true
        )

        let baseline = try await LocalASREngine.shared.transcribeFinal(
            model: model,
            samples: audio,
            hotwords: hotwords,
            previousTranscript: "",
            hasWeakTrailingAudio: trimmed.hasWeakTrailingAudio,
            useSpeculativeDecoding: false
        )
        let speculative = try await LocalASREngine.shared.transcribeFinal(
            model: model,
            samples: audio,
            hotwords: hotwords,
            previousTranscript: "",
            hasWeakTrailingAudio: trimmed.hasWeakTrailingAudio,
            useSpeculativeDecoding: true
        )

        let speedup = speculative.durationMilliseconds > 0
            ? Double(baseline.durationMilliseconds) / Double(speculative.durationMilliseconds)
            : 0
        let decodeSpeedup = speculative.decodeMilliseconds > 0
            ? Double(baseline.decodeMilliseconds) / Double(speculative.decodeMilliseconds)
            : 0
        let meanAccept = speculative.speculativeMeanAcceptedTokens.map { String(format: "%.2f", $0) } ?? "n/a"
        let exactParity = baseline.text == speculative.text && baseline.generationTokens == speculative.generationTokens

        print("  [Baseline]    total=\(baseline.durationMilliseconds)ms (encode=\(baseline.audioEncodeMilliseconds)ms, decode=\(baseline.decodeMilliseconds)ms) | tokens=\(baseline.generationTokens) | text=\(baseline.text)")
        print("  [Speculative] total=\(speculative.durationMilliseconds)ms (encode=\(speculative.audioEncodeMilliseconds)ms, decode=\(speculative.decodeMilliseconds)ms) | tokens=\(speculative.generationTokens) | rounds=\(speculative.speculativeVerifyRounds) | meanAccept=\(meanAccept) | text=\(speculative.text)")
        print("  [Summary]     totalSpeedup=\(String(format: "%.2fx", speedup)) | decodeSpeedup=\(String(format: "%.2fx", decodeSpeedup)) | exactParity=\(exactParity)")
    }

    private static func commandError(_ description: String) -> NSError {
        NSError(
            domain: "Douvo.ASRLab",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }
}
