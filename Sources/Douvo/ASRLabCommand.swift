import Foundation

struct ASRLabOptions: Equatable {
    let audioURL: URL
    let selection: ASRProviderSelection
    let context: String
    let vocabulary: String
    let localModelID: String?
    let appleLocale: String?

    init(
        audioURL: URL,
        selection: ASRProviderSelection,
        context: String = "",
        vocabulary: String = "",
        localModelID: String? = nil,
        appleLocale: String? = nil
    ) {
        self.audioURL = audioURL
        self.selection = selection
        self.context = context
        self.vocabulary = vocabulary
        self.localModelID = localModelID
        self.appleLocale = appleLocale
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

        return ASRLabOptions(
            audioURL: audioURL,
            selection: selection,
            context: context,
            vocabulary: vocabulary,
            localModelID: localModelID,
            appleLocale: appleLocale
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

    private static func commandError(_ description: String) -> NSError {
        NSError(
            domain: "Douvo.ASRLab",
            code: 1,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }
}
