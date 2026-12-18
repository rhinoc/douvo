import Foundation

struct ASRDemoDiagnosticResult: Sendable {
    let selection: ASRProviderSelection
    let openedProviders: [String]
    let finishedProviders: [String]
    let resultCharactersByProvider: [String: Int]
    let transcriptsByProvider: [String: String]
    let errorsByProvider: [String: String]
    let errorDetailsByProvider: [String: TranscriptionSessionError]
    let audioPath: String
    let durationMilliseconds: Int

    var isHealthy: Bool {
        let activeProviders = selection.activeProviderKeys
        return errorsByProvider.isEmpty
            && activeProviders.isSubset(of: Set(openedProviders))
            && activeProviders.isSubset(of: Set(finishedProviders))
            && activeProviders.allSatisfy { (resultCharactersByProvider[$0] ?? 0) > 0 }
    }

    var summary: String {
        let routeSummary = selection.activeProviderKeys.sorted().map { route in
            let chars = resultCharactersByProvider[route] ?? 0
            if let error = errorsByProvider[route] {
                return "\(route): failed (\(error))"
            }
            if finishedProviders.contains(route), chars > 0 {
                return "\(route): ok \(chars) chars"
            }
            if openedProviders.contains(route) {
                return "\(route): opened, no final result"
            }
            return "\(route): not opened"
        }.joined(separator: "; ")
        return "\(selection.storageValue) demo \(isHealthy ? "ok" : "failed") in \(durationMilliseconds)ms; \(routeSummary)"
    }
}

enum ASRDemoDiagnosticRunner {
    static func run(selection: ASRProviderSelection) async throws -> ASRDemoDiagnosticResult {
        let audioURL = try DemoAudioStore.url()
        return try await run(selection: selection, audioURL: audioURL)
    }

    static func run(
        selection: ASRProviderSelection,
        audioURL: URL,
        androidContext: String = "",
        androidVocabulary: String = "",
        localModel: LocalASRModel? = nil,
        appleLocaleIdentifier: String? = nil
    ) async throws -> ASRDemoDiagnosticResult {
        let packets = try DemoASRAudioPipeline.packets(from: audioURL, selection: selection)
        AppLog.info("ASR demo diagnostic audio prepared providers=\(selection.storageValue) path=\(audioURL.path) samples=\(packets.sampleCount) webPackets=\(packets.webPCM.count) bageshuoPackets=\(packets.bageshuoPCM.count) androidPackets=\(packets.androidOpus.count)")

        var webParams: DoubaoASRParams?
        if selection.usesWebASR {
            guard let params = ASRParamsStore.load() else {
                throw NSError(domain: "Douvo.ASRDemo", code: 1, userInfo: [NSLocalizedDescriptionKey: "Web recognition parameters are missing"])
            }
            webParams = params
        }

        var bageshuoParams: BageshuoASRParams?
        if selection.usesBageshuoASR {
            guard let params = BageshuoASRParamsStore.load() else {
                throw NSError(domain: "Douvo.ASRDemo", code: 3, userInfo: [NSLocalizedDescriptionKey: "Bage Shuo recognition parameters are missing"])
            }
            bageshuoParams = params
        }

        var androidCredentials: DoubaoAndroidCredentials?
        var usePersonalLexicon = false
        if selection.usesAndroidASR {
            let credentials = try await DoubaoAndroidCredentialStore.ensureCredentials()
            androidCredentials = credentials
            let words = DoubaoAndroidPersonalLexicon.words(from: androidVocabulary)
            if !words.isEmpty {
                let sync = try await DoubaoAndroidPersonalLexiconSynchronizer.shared.sync(
                    vocabulary: androidVocabulary,
                    credentials: credentials
                )
                usePersonalLexicon = true
                AppLog.info("ASR demo personal lexicon ready words=\(sync.wordCount) uploaded=\(sync.uploaded)")
            }
        }

        if selection.usesChatterflyASR, !ChatterflyAuthTokenStore.hasUsableCredentials {
            throw NSError(
                domain: "Douvo.ASRDemo",
                code: 4,
                userInfo: [NSLocalizedDescriptionKey: "Chatterfly login credentials are missing"]
            )
        }

        let resolvedLocalModel = localModel ?? LocalASRSettingsStore.model
        if selection.usesLocalASR, !resolvedLocalModel.isDownloaded {
            throw NSError(
                domain: "Douvo.ASRDemo",
                code: 5,
                userInfo: [NSLocalizedDescriptionKey: "Local ASR model \(resolvedLocalModel.displayName) is not downloaded"]
            )
        }

        let localVocabulary = androidVocabulary.isEmpty
            ? LocalLLMSettingsStore.effectiveVocabulary
            : androidVocabulary

        let session = ASRDemoDiagnosticSession(selection: selection, audioURL: audioURL)
        return try await session.run(
            webParams: webParams,
            bageshuoParams: bageshuoParams,
            androidCredentials: androidCredentials,
            androidContext: androidContext,
            usePersonalLexicon: usePersonalLexicon,
            localVocabulary: localVocabulary,
            localModel: resolvedLocalModel,
            appleLocaleIdentifier: appleLocaleIdentifier,
            packets: packets
        )
    }

    static func singleProviderOpeningError(
        activeProviders: Set<String>,
        openedProviders: Set<String>,
        errorsByProvider: [String: TranscriptionSessionError]
    ) -> TranscriptionSessionError? {
        guard openedProviders.isDisjoint(with: activeProviders),
              activeProviders.count == 1,
              let provider = activeProviders.first else {
            return nil
        }
        return errorsByProvider[provider]
    }
}

private final class ASRDemoDiagnosticSession: @unchecked Sendable {
    private let selection: ASRProviderSelection
    private let audioURL: URL
    private let activeProviders: Set<String>
    private let lock = NSLock()
    private let startedAt = Date()
    private var webClient: DoubaoASRClient?
    private var bageshuoClient: BageshuoASRClient?
    private var androidClient: DoubaoAndroidASRClient?
    private var chatterflyClient: ChatterflyASRClient?
    private var localClient: LocalASRClient?
    private var openedProviders = Set<String>()
    private var finishedProviders = Set<String>()
    private var latestTextByProvider: [String: String] = [:]
    private var errorsByProvider: [String: String] = [:]
    private var errorDetailsByProvider: [String: TranscriptionSessionError] = [:]

    init(selection: ASRProviderSelection, audioURL: URL) {
        self.selection = selection
        self.audioURL = audioURL
        activeProviders = selection.activeProviderKeys
    }

    func run(
        webParams: DoubaoASRParams?,
        bageshuoParams: BageshuoASRParams?,
        androidCredentials: DoubaoAndroidCredentials?,
        androidContext: String,
        usePersonalLexicon: Bool,
        localVocabulary: String = "",
        localModel: LocalASRModel = LocalASRSettingsStore.model,
        appleLocaleIdentifier: String? = nil,
        packets: DemoASRAudioPackets
    ) async throws -> ASRDemoDiagnosticResult {
        configureClients()

        do {
            try await connect(
                webParams: webParams,
                bageshuoParams: bageshuoParams,
                androidCredentials: androidCredentials,
                androidContext: androidContext,
                usePersonalLexicon: usePersonalLexicon,
                localVocabulary: localVocabulary,
                localModel: localModel,
                appleLocaleIdentifier: appleLocaleIdentifier
            )
            try await waitForOpen()
            try await sendPackets(packets)
            try await waitForFinish()
            await disconnect()

            let result = snapshot()
            writeDiagnostic(result)
            AppLog.info("ASR demo diagnostic finished \(result.summary)")
            return result
        } catch {
            let sessionError = TranscriptionSessionError(error)
            if sessionError.domain == "Douvo.AndroidASR",
               errorsByProviderSnapshot["android"] == nil {
                markError(provider: "android", error: sessionError)
            }
            await disconnect()
            let result = snapshot()
            writeDiagnostic(result)
            AppLog.error("ASR demo diagnostic failed \(result.summary) error=\(error.localizedDescription)")
            throw error
        }
    }

    private func configureClients() {
        if selection.usesWebASR {
            let client = DoubaoASRClient()
            client.onOpen = { [weak self] in self?.markOpened("web") }
            client.onResult = { [weak self] result in self?.recordResult(result) }
            client.onFinish = { [weak self] in self?.markFinished("web") }
            client.onError = { [weak self] error in self?.markError(provider: "web", error: TranscriptionSessionError(error)) }
            client.onAuthError = { [weak self] error in
                self?.markError(
                    provider: "web",
                    error: TranscriptionSessionError(error)
                )
            }
            webClient = client
        }

        if selection.usesBageshuoASR {
            let client = BageshuoASRClient()
            client.onOpen = { [weak self] in self?.markOpened("bageshuo") }
            client.onResult = { [weak self] result in self?.recordResult(result) }
            client.onFinish = { [weak self] in self?.markFinished("bageshuo") }
            client.onError = { [weak self] error in self?.markError(provider: "bageshuo", error: TranscriptionSessionError(error)) }
            client.onAuthError = { [weak self] error in
                self?.markError(
                    provider: "bageshuo",
                    error: TranscriptionSessionError(error)
                )
            }
            bageshuoClient = client
        }

        if selection.usesAndroidASR {
            let client = DoubaoAndroidASRClient()
            client.onOpen = { [weak self] in self?.markOpened("android") }
            client.onResult = { [weak self] result in self?.recordResult(result) }
            client.onFinish = { [weak self] in self?.markFinished("android") }
            client.onError = { [weak self] error in self?.markError(provider: "android", error: TranscriptionSessionError(error)) }
            client.onAuthError = { [weak self] error in
                self?.markError(
                    provider: "android",
                    error: TranscriptionSessionError(error)
                )
            }
            androidClient = client
        }

        if selection.usesChatterflyASR {
            let client = ChatterflyASRClient()
            client.onOpen = { [weak self] in self?.markOpened("chatterfly") }
            client.onResult = { [weak self] result in self?.recordResult(result) }
            client.onFinish = { [weak self] in self?.markFinished("chatterfly") }
            client.onError = { [weak self] error in
                self?.markError(provider: "chatterfly", error: TranscriptionSessionError(error))
            }
            client.onAuthError = { [weak self] error in
                self?.markError(provider: "chatterfly", error: TranscriptionSessionError(error))
            }
            chatterflyClient = client
        }

        if selection.usesLocalASR {
            let client = LocalASRClient()
            client.onOpen = { [weak self] in self?.markOpened("local") }
            client.onResult = { [weak self] result in self?.recordResult(result) }
            client.onFinish = { [weak self] in self?.markFinished("local") }
            client.onError = { [weak self] error in
                self?.markError(provider: "local", error: TranscriptionSessionError(error))
            }
            localClient = client
        }
    }

    private func connect(
        webParams: DoubaoASRParams?,
        bageshuoParams: BageshuoASRParams?,
        androidCredentials: DoubaoAndroidCredentials?,
        androidContext: String,
        usePersonalLexicon: Bool,
        localVocabulary: String = "",
        localModel: LocalASRModel = LocalASRSettingsStore.model,
        appleLocaleIdentifier: String? = nil
    ) async throws {
        if let webParams {
            webClient?.connect(params: webParams)
        }
        if let bageshuoParams {
            bageshuoClient?.connect(params: bageshuoParams)
        }
        if let androidCredentials {
            try await androidClient?.connect(
                credentials: androidCredentials,
                context: androidContext,
                usePersonalLexicon: usePersonalLexicon
            )
        }
        if selection.usesChatterflyASR {
            chatterflyClient?.connect()
        }
        if selection.usesLocalASR {
            localClient?.connect(
                model: localModel,
                vocabulary: localVocabulary,
                contextText: androidContext,
                livePreviewEnabled: false,
                appleLocaleIdentifier: appleLocaleIdentifier
            )
        }
    }

    private func waitForOpen() async throws {
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            if hasAnyOpenedProvider || activeProviders.allSatisfy({ errorsByProvider[$0] != nil }) {
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }

        let opened = openedProvidersSnapshot
        guard !opened.isDisjoint(with: activeProviders) else {
            let providerError = ASRDemoDiagnosticRunner.singleProviderOpeningError(
                activeProviders: activeProviders,
                openedProviders: opened,
                errorsByProvider: errorDetailsByProviderSnapshot
            )
            markUnopenedProvidersTimedOut()
            if let providerError {
                throw providerError
            }
            throw NSError(domain: "Douvo.ASRDemo", code: 2, userInfo: [NSLocalizedDescriptionKey: "Demo recognition did not open any route"])
        }
    }

    private func sendPackets(_ packets: DemoASRAudioPackets) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            if openedProvidersSnapshot.contains("web"), let webClient {
                group.addTask {
                    for packet in packets.webPCM {
                        webClient.sendAudio(packet)
                        try await Task.sleep(for: .milliseconds(80))
                    }
                    webClient.finishSending()
                }
            }

            if openedProvidersSnapshot.contains("bageshuo"), let bageshuoClient {
                group.addTask {
                    for packet in packets.bageshuoPCM {
                        bageshuoClient.sendAudio(packet)
                        try await Task.sleep(for: .milliseconds(200))
                    }
                    bageshuoClient.finishSending()
                }
            }

            if openedProvidersSnapshot.contains("android"), let androidClient {
                group.addTask {
                    for packet in packets.androidOpus {
                        androidClient.sendAudio(packet)
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    androidClient.finishSending()
                }
            }

            if openedProvidersSnapshot.contains("chatterfly"), let chatterflyClient {
                group.addTask {
                    for packet in packets.androidOpus {
                        chatterflyClient.sendAudio(packet)
                        try await Task.sleep(for: .milliseconds(20))
                    }
                    chatterflyClient.finishSending()
                }
            }

            if openedProvidersSnapshot.contains("local"), let localClient {
                group.addTask {
                    localClient.sendAudio(packets.localFloatSamples)
                    localClient.finishSending()
                }
            }

            try await group.waitForAll()
        }
    }

    private func waitForFinish() async throws {
        let timeoutSeconds: TimeInterval = selection.usesLocalASR ? 60 : 18
        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if openedProvidersSnapshot.allSatisfy({ finishedProvidersSnapshot.contains($0) || errorsByProviderSnapshot[$0] != nil }) {
                return
            }
            try await Task.sleep(for: .milliseconds(120))
        }
        markUnfinishedProvidersTimedOut()
    }

    private func disconnect() async {
        webClient?.disconnect()
        bageshuoClient?.disconnect()
        androidClient?.disconnect()
        chatterflyClient?.disconnect()
        localClient?.disconnect()
        await androidClient?.waitUntilDisconnected()
    }

    private var hasAnyOpenedProvider: Bool {
        lock.lock()
        defer { lock.unlock() }
        return !openedProviders.isDisjoint(with: activeProviders)
    }

    private var openedProvidersSnapshot: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return openedProviders
    }

    private var finishedProvidersSnapshot: Set<String> {
        lock.lock()
        defer { lock.unlock() }
        return finishedProviders
    }

    private var errorsByProviderSnapshot: [String: String] {
        lock.lock()
        defer { lock.unlock() }
        return errorsByProvider
    }

    private var errorDetailsByProviderSnapshot: [String: TranscriptionSessionError] {
        lock.lock()
        defer { lock.unlock() }
        return errorDetailsByProvider
    }

    private func markOpened(_ provider: String) {
        lock.lock()
        openedProviders.insert(provider)
        lock.unlock()
        AppLog.info("ASR demo diagnostic opened provider=\(provider)")
    }

    private func markFinished(_ provider: String) {
        lock.lock()
        finishedProviders.insert(provider)
        lock.unlock()
        AppLog.info("ASR demo diagnostic finished provider=\(provider)")
    }

    private func recordResult(_ result: ASRRecognitionResult) {
        lock.lock()
        latestTextByProvider[result.provider] = result.text
        lock.unlock()
    }

    private func markError(provider: String, error: TranscriptionSessionError) {
        lock.lock()
        errorsByProvider[provider] = "\(error.domain)(\(error.code)): \(error.localizedDescription)"
        errorDetailsByProvider[provider] = error
        lock.unlock()
        AppLog.error(
            "ASR demo diagnostic error provider=\(provider) domain=\(error.domain) code=\(error.code) message=\(error.localizedDescription) metadata=\(error.metadata)"
        )
    }

    private func markUnopenedProvidersTimedOut() {
        lock.lock()
        for provider in activeProviders where !openedProviders.contains(provider) && errorsByProvider[provider] == nil {
            errorsByProvider[provider] = "open timeout"
        }
        lock.unlock()
    }

    private func markUnfinishedProvidersTimedOut() {
        lock.lock()
        for provider in openedProviders where !finishedProviders.contains(provider) && errorsByProvider[provider] == nil {
            errorsByProvider[provider] = "finish timeout"
        }
        lock.unlock()
    }

    private func snapshot() -> ASRDemoDiagnosticResult {
        lock.lock()
        let opened = openedProviders.sorted()
        let finished = finishedProviders.sorted()
        let resultCharacters = latestTextByProvider.mapValues {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).count
        }
        let errors = errorsByProvider
        let errorDetails = errorDetailsByProvider
        lock.unlock()

        return ASRDemoDiagnosticResult(
            selection: selection,
            openedProviders: opened,
            finishedProviders: finished,
            resultCharactersByProvider: resultCharacters,
            transcriptsByProvider: latestTextByProvider,
            errorsByProvider: errors,
            errorDetailsByProvider: errorDetails,
            audioPath: audioURL.path,
            durationMilliseconds: Int(Date().timeIntervalSince(startedAt) * 1000)
        )
    }

    private func writeDiagnostic(_ result: ASRDemoDiagnosticResult) {
        guard !result.isHealthy else { return }
        let payload: [String: Any] = [
            "created_at": ISO8601DateFormatter().string(from: Date()),
            "reason": "asr_demo_diagnostic",
            "selected_asr_providers": result.selection.storageValue,
            "opened_providers": result.openedProviders,
            "finished_providers": result.finishedProviders,
            "result_chars_by_provider": result.resultCharactersByProvider,
            "errors_by_provider": result.errorsByProvider,
            "error_details_by_provider": result.errorDetailsByProvider.reduce(into: [String: Any]()) { details, entry in
                let (provider, error) = entry
                var detail: [String: Any] = [
                    "domain": error.domain,
                    "code": error.code,
                    "message": error.localizedDescription
                ]
                if !error.metadata.isEmpty {
                    detail["metadata"] = error.metadata
                }
                details[provider] = detail
            },
            "audio_path": result.audioPath,
            "duration_ms": result.durationMilliseconds
        ]
        _ = ASRErrorDiagnosticStore.write(payload: payload, provider: result.selection.storageValue, reason: "demo_diagnostic")
    }
}

enum DemoAudioStore {
    static func url(searchRoots: [URL]? = nil) throws -> URL {
        let roots = searchRoots ?? [
            Bundle.main.resourceURL,
            Bundle.main.bundleURL,
            Bundle.main.executableURL?.deletingLastPathComponent()
        ].compactMap { $0 }
        for root in roots {
            let url = root
                .appendingPathComponent("Douvo_Douvo.bundle", isDirectory: true)
                .appendingPathComponent("ASRDemo.aiff")
            if FileManager.default.isReadableFile(atPath: url.path) {
                return url
            }
        }
        throw NSError(
            domain: "Douvo.ASRDemo",
            code: 3,
            userInfo: [NSLocalizedDescriptionKey: "Bundled demo audio is missing"]
        )
    }
}
