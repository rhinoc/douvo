import CommonCrypto
import Foundation

final class ChatterflyASRClient: SharedWebSocketTaskDelegate, @unchecked Sendable {
    var onOpen: (@Sendable () -> Void)?
    var onResult: (@Sendable (ASRRecognitionResult) -> Void)?
    var onFinish: (@Sendable () -> Void)?
    var onError: (@Sendable (Error) -> Void)?
    var onAuthError: (@Sendable (Error) -> Void)?
    var onLevel: (@Sendable (Float) -> Void)?

    private static let endpoint = URL(string: "wss://srss.chatterfly.tencent.com/srss/v1/speech/streaming_recognize")!
    private static let callbackQueue = DispatchQueue.main
    private static let maxReplayPackets = 200
    private let webSocketSession: SharedWebSocketSession
    private let tokenProvider: @Sendable () -> String?
    private let tokenRefresher: @Sendable (_ rejectedToken: String?) async -> String?
    private let queue = DispatchQueue(label: "Douvo.ChatterflyASR")
    private var webSocket: URLSessionWebSocketTask?
    private var pendingPackets = [Data]()
    private var replayPackets = [Data]()
    private var activeAccessToken: String?
    private var hasReceivedRecognitionResult = false
    private var didAttemptTokenRefresh = false
    private var tokenRefreshTask: Task<Void, Never>?
    private var didOpen = false
    private var didFinish = false
    private var didReportError = false
    private var isStopping = false
    private var stableResultText = ""
    private var temporaryResultText = ""

    init(
        webSocketSession: SharedWebSocketSession = .shared,
        tokenProvider: @escaping @Sendable () -> String? = { ChatterflyAuthTokenStore.accessToken },
        tokenRefresher: @escaping @Sendable (_ rejectedToken: String?) async -> String? = { rejectedToken in
            await ChatterflySessionRefresher.refreshToken(
                rejectedToken: rejectedToken,
                forceRefresh: rejectedToken != nil
            )
        }
    ) {
        self.webSocketSession = webSocketSession
        self.tokenProvider = tokenProvider
        self.tokenRefresher = tokenRefresher
    }

    func connect() {
        queue.async { [weak self] in
            self?.begin()
        }
    }

    func sendAudio(_ opusPacket: Data) {
        guard !opusPacket.isEmpty else { return }
        queue.async { [weak self] in
            guard let self, !self.didFinish else { return }
            let framedPacket = Self.frame(opusPacket)
            if !self.hasReceivedRecognitionResult && self.replayPackets.count < Self.maxReplayPackets {
                self.replayPackets.append(framedPacket)
            }
            guard self.didOpen, let webSocket = self.webSocket else {
                self.pendingPackets.append(framedPacket)
                return
            }
            self.sendBinary(framedPacket, over: webSocket)
        }
    }

    func finishSending() {
        queue.async { [weak self] in
            guard let self, !self.didFinish else { return }
            self.isStopping = true
            guard let webSocket = self.webSocket else {
                self.finish()
                return
            }
            webSocket.send(.string("{}")) { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    if let error {
                        AppLog.error("Chatterfly ASR stop error=\(error.localizedDescription)")
                        self.report(error)
                    }
                }
            }
        }
    }

    func disconnect() {
        queue.async { [weak self] in
            self?.disconnectOnQueue()
        }
    }

    private func begin() {
        guard webSocket == nil, !didFinish else { return }
        didReportError = false
        didOpen = false
        isStopping = false
        hasReceivedRecognitionResult = false
        didAttemptTokenRefresh = false
        replayPackets.removeAll(keepingCapacity: true)
        stableResultText = ""
        temporaryResultText = ""

        if let token = tokenProvider(), !token.isEmpty {
            openWebSocket(with: token)
            return
        }

        didAttemptTokenRefresh = true
        AppLog.info("Chatterfly ASR token missing or expired; attempting lazy refresh")
        tokenRefreshTask?.cancel()
        tokenRefreshTask = Task { [weak self] in
            guard let self else { return }
            let refreshed = await self.tokenRefresher(nil)
            self.queue.async { [weak self] in
                guard let self, !self.didFinish else { return }
                self.tokenRefreshTask = nil
                if let refreshed, !refreshed.isEmpty {
                    AppLog.info("Chatterfly ASR lazy token refresh succeeded")
                    self.openWebSocket(with: refreshed)
                } else {
                    self.report(
                        Self.makeError("Chatterfly 登录凭据不存在，请先登录 Chatterfly"),
                        authenticationFailure: true
                    )
                }
            }
        }
    }

    private func openWebSocket(with token: String) {
        guard !didFinish else { return }
        activeAccessToken = token
        let vocabularyWords = DoubaoAndroidPersonalLexicon.words(
            from: LocalLLMSettingsStore.effectiveVocabulary
        )
        let configuration = Self.nativeConfiguration(speechTerms: vocabularyWords)
        do {
            let json = try JSONSerialization.data(withJSONObject: configuration, options: [])
            let material = try ChatterflyCrypto.encryptASRConfiguration(json)
            var request = URLRequest(url: Self.endpoint)
            request.httpMethod = "GET"
            request.setValue("1", forHTTPHeaderField: "X-Srss-Cipher-Key-Type")
            request.setValue(material.encryptedKey, forHTTPHeaderField: "X-Srss-Cipher-Key-Sec")
            request.setValue(material.encodedIV, forHTTPHeaderField: "X-Srss-Cipher-Key-Vec")
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            let socket = webSocketSession.makeWebSocketTask(with: request, delegate: self)
            webSocket = socket
            pendingConfiguration = material.encryptedConfiguration
            AppLog.info("Chatterfly ASR connect tokenSet=true vocabularyWords=\(vocabularyWords.count) configBytes=\(json.count) cipherBytes=\(material.encryptedConfiguration.count)")
            socket.resume()
            receiveNext()
            queue.asyncAfter(deadline: .now() + 6) { [weak self, weak socket] in
                guard let self, let socket, self.webSocket === socket, !self.didOpen, !self.didReportError else { return }
                self.report(Self.makeError("Chatterfly 原生 ASR WebSocket 未打开"))
            }
        } catch {
            report(error)
        }
    }

    private func attemptAuthRefreshAndReconnect(after error: Error) -> Bool {
        guard !didAttemptTokenRefresh, !hasReceivedRecognitionResult, !didFinish else {
            return false
        }
        didAttemptTokenRefresh = true
        let rejectedToken = activeAccessToken
        if let socket = webSocket {
            webSocketSession.unregister(task: socket)
            socket.cancel(with: .goingAway, reason: nil)
        }
        webSocket = nil
        didOpen = false
        pendingPackets = replayPackets
        AppLog.info("Chatterfly ASR pre-recognition auth failure; attempting lazy token refresh")

        tokenRefreshTask?.cancel()
        tokenRefreshTask = Task { [weak self] in
            guard let self else { return }
            let refreshed = await self.tokenRefresher(rejectedToken)
            self.queue.async { [weak self] in
                guard let self, !self.didFinish else { return }
                self.tokenRefreshTask = nil
                if let refreshed, !refreshed.isEmpty, refreshed != rejectedToken {
                    AppLog.info("Chatterfly ASR lazy token refresh succeeded; reconnecting with bufferedPackets=\(self.pendingPackets.count)")
                    self.openWebSocket(with: refreshed)
                } else {
                    self.reportFinal(error, authenticationFailure: true)
                }
            }
        }
        return true
    }

    private var pendingConfiguration = ""

    static func nativeConfiguration(speechTerms: [String]) -> [String: Any] {
        let deviceUUID = ChatterflyEncryptWallClient.nativeASRDeviceID()
            ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let operatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion
        let osVersion = "\(operatingSystemVersion.majorVersion).\(operatingSystemVersion.minorVersion).\(operatingSystemVersion.patchVersion)"
        let speechContexts: [[String: Any]] = speechTerms.isEmpty ? [] : [
            [
                "instants": ["phrases": speechTerms]
            ]
        ]
        return [
            "config": [
                "client_itn_switch": true,
                "convert_number": true,
                "custom_info": [:],
                "enable_ambient_sound_event": false,
                "enable_word_time_offsets": false,
                "encoding": "OPUS_WITH_HEADER",
                "functions_switch": [
                    "enable_streaming_punctuations": "1",
                    "short_utterance_switch": "0",
                    "voice_multi_cands_3de": "1",
                    "voice_multi_cands_3ta": "1"
                ],
                "language_code": "zh-cmn-Hans-CN",
                "metadata": [
                    "client_info": [
                        "product_category": "sogou_ime",
                        "product_id": "macos_trunk",
                        "product_version": "1.0.4.13386"
                    ],
                    "host_device_info": [
                        "device_aid": deviceUUID,
                        "device_category": "pc",
                        "device_qid": deviceUUID,
                        "device_uuid": deviceUUID,
                    ],
                    "host_os_info": [
                        "os_category": "darwin",
                        "os_id": "UNSPECIFIED",
                        "os_version": osVersion
                    ],
                    "network_info": ["network_type": "ETHERNET"],
                    "runtime_info": [
                        "consumer_input_type": "UNSPECIFIED",
                        "consumer_product_id": "UNSPECIFIED",
                        "consumer_purpose": "UNSPECIFIED"
                    ],
                    "sdk_info": [
                        "sdk_category": "sogou_ime",
                        "sdk_id": "macOS",
                        "sdk_version": "v1.9.4"
                    ],
                    "user_info": [
                        "user_category": "anonymous",
                        "user_ceip": false,
                        "user_id": "anonymous"
                    ],
                    "audio_info": [
                        "audio_id": "douvo-live-session",
                        "audio_slice_id": "douvo-live-session-1"
                    ]
                ],
                "model": "default",
                "original_audio": false,
                "punctuation_mode": "NORMAL_PUNCTUATION",
                "result_form": "ONLY_ONE",
                "speech_contexts": speechContexts,
                "unit_symbol_type": 1,
                "user_feature": [
                    "app_id": 0,
                    "context": "{\"app_name\":\"\",\"windows_title\":\"\"}"
                ]
            ],
            "interim_results": true,
            "single_utterance": false
        ]
    }

    private func report(_ error: Error, authenticationFailure: Bool = false) {
        guard !didReportError, !didFinish else { return }
        if authenticationFailure, attemptAuthRefreshAndReconnect(after: error) {
            return
        }
        reportFinal(error, authenticationFailure: authenticationFailure)
    }

    private func reportFinal(_ error: Error, authenticationFailure: Bool) {
        guard !didReportError, !didFinish else { return }
        didReportError = true
        let callback = errorCallback(for: error, authenticationFailure: authenticationFailure)
        Self.callbackQueue.async(execute: callback)
    }

    private func errorCallback(for error: Error, authenticationFailure: Bool) -> @Sendable () -> Void {
        let callback = authenticationFailure ? (onAuthError ?? onError) : onError
        return { callback?(error) }
    }

    private func receiveNext() {
        guard let socket = webSocket, !didFinish else { return }
        socket.receive { [weak self, weak socket] result in
            guard let self, let socket else { return }
            self.queue.async {
                guard self.webSocket === socket, !self.didFinish else { return }
                switch result {
                case let .success(message):
                    self.handle(message: message)
                    self.receiveNext()
                case let .failure(error):
                    if self.isStopping {
                        self.finish()
                    } else if let response = socket.response as? HTTPURLResponse,
                              response.statusCode == 401 || response.statusCode == 403 {
                        self.report(
                            Self.makeError(
                                "Chatterfly 原生 ASR 登录已失效 (HTTP \(response.statusCode))",
                                code: response.statusCode
                            ),
                            authenticationFailure: true
                        )
                    } else {
                        self.report(error)
                    }
                }
            }
        }
    }

    private func handle(message: URLSessionWebSocketTask.Message) {
        let data: Data?
        switch message {
        case let .string(value): data = value.data(using: .utf8)
        case let .data(value): data = value
        @unknown default: data = nil
        }
        guard let data,
              let object = try? JSONSerialization.jsonObject(with: data) else { return }
        if let dictionary = object as? [String: Any], let errorValue = dictionary["error"] {
            let errorDictionary = errorValue as? [String: Any]
            let message = Self.stringValue(errorValue)
                ?? Self.stringValue(errorDictionary?["message"])
                ?? Self.stringValue(errorDictionary?["msg"])
                ?? Self.stringValue(dictionary["message"])
                ?? "Chatterfly 原生 ASR 返回错误"
            let code = Self.intValue(errorDictionary?["code"])
                ?? Self.intValue(dictionary["code"])
                ?? 1
            fputs("Chatterfly ASR server error code=\(code) message=\(message)\n", stderr)
            report(
                Self.makeError("\(message) (code=\(code))", code: code),
                authenticationFailure: Self.isAuthenticationFailureCode(code)
            )
            return
        }
        guard let update = Self.resultUpdate(from: object) else { return }
        if let replacementText = update.replacementText {
            stableResultText = replacementText
            temporaryResultText = ""
        } else {
            if let stableFragment = update.stableTextDelta {
                stableResultText.append(stableFragment)
            }
            if let temporaryText = update.temporaryText {
                temporaryResultText = temporaryText
            }
        }
        let text = stableResultText + temporaryResultText
        let stablePrefix = stableResultText.isEmpty ? nil : stableResultText
        if !text.isEmpty {
            hasReceivedRecognitionResult = true
            replayPackets.removeAll(keepingCapacity: false)
            fputs("Chatterfly ASR result chars=\(text.count) final=\(update.isFinal)\n", stderr)
            callback { [weak self] in
                self?.onResult?(Self.makeResult(text: text, stablePrefix: stablePrefix, isFinal: update.isFinal))
            }
        }
        if isStopping && update.isFinal {
            finish()
        }
    }

    private func callback(_ block: @escaping @Sendable () -> Void) {
        Self.callbackQueue.async(execute: block)
    }

    private func finish() {
        guard !didFinish else { return }
        didFinish = true
        if let socket = webSocket {
            webSocketSession.unregister(task: socket)
            socket.cancel(with: .normalClosure, reason: nil)
        }
        webSocket = nil
        callback { [weak self] in
            self?.onFinish?()
        }
    }

    private func disconnectOnQueue() {
        didFinish = true
        tokenRefreshTask?.cancel()
        tokenRefreshTask = nil
        if let socket = webSocket {
            webSocketSession.unregister(task: socket)
            socket.cancel(with: .goingAway, reason: nil)
        }
        webSocket = nil
        pendingPackets.removeAll()
        replayPackets.removeAll()
    }

    private func sendBinary(_ data: Data, over webSocket: URLSessionWebSocketTask) {
        webSocket.send(.data(data)) { [weak self] error in
            guard let self, let error else { return }
            self.queue.async { self.report(error) }
        }
    }

    private func flushPendingPackets() {
        guard let webSocket else { return }
        if !pendingConfiguration.isEmpty {
            let configuration = pendingConfiguration
            pendingConfiguration = ""
            webSocket.send(.string(configuration)) { [weak self] error in
                guard let self, let error else { return }
                AppLog.error("Chatterfly ASR config send error=\(error.localizedDescription)")
                self.queue.async { self.report(error) }
            }
        }
        let packets = pendingPackets
        pendingPackets.removeAll(keepingCapacity: true)
        for packet in packets {
            sendBinary(packet, over: webSocket)
        }
    }

    private static func frame(_ packet: Data) -> Data {
        var frame = Data(capacity: packet.count + 2)
        frame.append(UInt8((packet.count >> 8) & 0xff))
        frame.append(UInt8(packet.count & 0xff))
        frame.append(packet)
        return frame
    }

    func sharedWebSocket(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        queue.async { [weak self] in
            guard let self, !self.didFinish, self.webSocket === webSocketTask else { return }
            self.didOpen = true
            AppLog.info("Chatterfly ASR websocket opened")
            self.flushPendingPackets()
            self.callback { [weak self] in self?.onOpen?() }
        }
    }

    func sharedWebSocket(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        queue.async { [weak self] in
            guard let self, !self.didFinish, self.webSocket === webSocketTask else { return }
            if self.isStopping {
                self.finish()
            } else if let response = webSocketTask.response as? HTTPURLResponse,
                      response.statusCode == 401 || response.statusCode == 403 {
                self.report(
                    Self.makeError("Chatterfly 原生 ASR 登录已失效 (HTTP \(response.statusCode))", code: response.statusCode),
                    authenticationFailure: true
                )
            } else {
                AppLog.info("Chatterfly ASR websocket closed code=\(closeCode.rawValue)")
                self.report(Self.makeError("Chatterfly 原生 ASR WebSocket 已关闭 (code=\(closeCode.rawValue))"))
            }
        }
    }

    struct RecognitionUpdate {
        let stableTextDelta: String?
        let temporaryText: String?
        let replacementText: String?
        let isFinal: Bool
    }

    static func resultUpdate(from object: Any) -> RecognitionUpdate? {
        guard let dictionary = object as? [String: Any] else { return nil }
        return resultUpdate(from: dictionary)
    }

    private static func resultUpdate(
        from dictionary: [String: Any],
        inheritedFinal: Bool = false
    ) -> RecognitionUpdate? {
        let isFinal = boolValue(dictionary["is_final"])
            ?? boolValue(dictionary["isFinal"])
            ?? inheritedFinal

        if let finalText = stringValueIncludingEmpty(dictionary["final_result"]) {
            return RecognitionUpdate(
                stableTextDelta: nil,
                temporaryText: nil,
                replacementText: finalText,
                isFinal: true
            )
        }

        let stableText = stringValueIncludingEmpty(dictionary["stable_result"])
        let temporaryText = stringValueIncludingEmpty(dictionary["temp_result"])
        if stableText != nil || temporaryText != nil {
            return RecognitionUpdate(
                stableTextDelta: stableText,
                temporaryText: temporaryText,
                replacementText: nil,
                isFinal: isFinal
            )
        }

        for key in ["transcript", "text", "content", "result"] {
            if let text = nonEmptyString(dictionary[key]) {
                return RecognitionUpdate(
                    stableTextDelta: nil,
                    temporaryText: nil,
                    replacementText: text,
                    isFinal: isFinal
                )
            }
        }

        if let alternatives = dictionary["alternatives"] as? [[String: Any]],
           let alternative = alternatives.first {
            for key in ["transcript", "text", "content"] {
                if let text = nonEmptyString(alternative[key]) {
                    return RecognitionUpdate(
                        stableTextDelta: nil,
                        temporaryText: nil,
                        replacementText: text,
                        isFinal: isFinal
                    )
                }
            }
        }

        if let results = dictionary["results"] as? [[String: Any]] {
            for result in results {
                if let update = resultUpdate(from: result, inheritedFinal: isFinal) {
                    return update
                }
            }
        }

        return isFinal
            ? RecognitionUpdate(
                stableTextDelta: nil,
                temporaryText: nil,
                replacementText: nil,
                isFinal: true
            )
            : nil
    }

    private static func nonEmptyString(_ value: Any?) -> String? {
        guard let value else { return nil }
        if let string = value as? String {
            let text = string.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : text
        }
        return nil
    }

    private static func stringValueIncludingEmpty(_ value: Any?) -> String? {
        value as? String
    }

    private static func stringValue(_ value: Any?) -> String? {
        if let value = value as? String { return value }
        if let value = value as? NSNumber { return value.stringValue }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let value = value as? NSNumber { return value.intValue }
        if let value = value as? String { return Int(value) }
        return nil
    }

    static func isAuthenticationFailureCode(_ code: Int) -> Bool {
        code == 401 || code == 403 || code == 40103
    }

    private static func boolValue(_ value: Any?) -> Bool? {
        if let value = value as? NSNumber { return value.boolValue }
        if let value = value as? String { return ["true", "1"].contains(value.lowercased()) }
        return nil
    }

    private static func makeResult(
        text: String,
        stablePrefix: String?,
        isFinal: Bool
    ) -> ASRRecognitionResult {
        ASRRecognitionResult(
            text: text,
            provider: "chatterfly",
            kind: isFinal ? "final" : "partial",
            segmentCount: text.isEmpty ? 0 : 1,
            isFinal: isFinal,
            metadata: ["chatterfly_source": "native_websocket"],
            segments: [],
            stablePrefix: stablePrefix
        )
    }

    private static func makeError(_ description: String, code: Int = 1) -> NSError {
        NSError(
            domain: "Douvo.ChatterflyASR",
            code: code,
            userInfo: [NSLocalizedDescriptionKey: description]
        )
    }
}
