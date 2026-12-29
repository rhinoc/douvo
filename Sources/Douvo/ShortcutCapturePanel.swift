import AppKit
import SwiftUI

@MainActor
final class ShortcutCapturePanel: NSObject, NSWindowDelegate {
    private var panel: NSPanel?
    private var localMonitor: Any?
    private var model: SettingsPanelModel?
    private var onCapture: ((HotkeyShortcutSlot, HotkeyShortcut) -> Bool)?
    private var onCaptureStateChanged: ((Bool) -> Void)?
    private var onCancel: (() -> Void)?
    private var isClosingFromCode = false

    func show(
        currentToggleShortcut: HotkeyShortcut?,
        currentHoldShortcut: HotkeyShortcut?,
        currentTranslationShortcut: HotkeyShortcut?,
        loginStatus: LoginStatus,
        isKeyboardCaptureActive: Bool,
        keyboardCaptureError: String?,
        appVersion: String,
        microphoneDevices: [AudioInputDevice],
        selectedMicrophoneUID: String?,
        selectedASRProviders: ASRProviderSelection,
        providerLoginStatuses: [ASRProvider: LoginStatus],
        onCapture: @escaping (HotkeyShortcutSlot, HotkeyShortcut) -> Bool,
        onCaptureStateChanged: @escaping (Bool) -> Void,
        onResetToggle: @escaping () -> Void,
        onClearToggle: @escaping () -> Void,
        onResetHold: @escaping () -> Void,
        onClearHold: @escaping () -> Void,
        onResetTranslation: @escaping () -> Void,
        onClearTranslation: @escaping () -> Void,
        onSelectMicrophone: @escaping (String?) -> Void,
        onSelectASRProviders: @escaping (ASRProviderSelection) -> Void,
        onSelectLanguage: @escaping (AppLanguage) -> Void,
        onDeleteLocalLLMModel: @escaping (LocalLLMModel) async throws -> Void,
        onLogin: @escaping () -> Void,
        onLogout: @escaping () -> Void,
        onCopyLoginDebugInfo: @escaping () -> Void,
        onRepairLogin: @escaping () -> Void,
        onBageshuoVocabularyChanged: @escaping () -> Void,
        onCopyLogPath: @escaping () -> Void,
        onOpenLog: @escaping () -> Void,
        onExportLogs: @escaping () -> Void,
        onCheckForUpdates: @escaping () -> Void,
        canCheckForUpdates: Bool,
        onRequestAccessibility: @escaping () -> Void,
        localLLMDownloadManager: LocalLLMDownloadManager,
        onCancel: @escaping () -> Void
    ) {
        self.onCapture = onCapture
        self.onCaptureStateChanged = onCaptureStateChanged
        self.onCancel = onCancel

        // Reuse the existing hosting view so tab/local UI state survives reopening.
        // SettingsPanelView closures must only capture stable app-level dependencies.
        if let panel, let model, panel.contentView != nil {
            refresh(
                model,
                currentToggleShortcut: currentToggleShortcut,
                currentHoldShortcut: currentHoldShortcut,
                currentTranslationShortcut: currentTranslationShortcut,
                loginStatus: loginStatus,
                isKeyboardCaptureActive: isKeyboardCaptureActive,
                keyboardCaptureError: keyboardCaptureError,
                microphoneDevices: microphoneDevices,
                selectedMicrophoneUID: selectedMicrophoneUID,
                selectedASRProviders: selectedASRProviders,
                providerLoginStatuses: providerLoginStatuses,
                canCheckForUpdates: canCheckForUpdates
            )
            bringPanelToFront(panel)
            return
        }

        let model = SettingsPanelModel(
            toggleShortcut: currentToggleShortcut,
            holdShortcut: currentHoldShortcut,
            translationShortcut: currentTranslationShortcut,
            toggleShortcutName: Self.shortcutName(currentToggleShortcut),
            holdShortcutName: Self.holdShortcutName(currentHoldShortcut),
            translationShortcutName: Self.shortcutName(currentTranslationShortcut),
            loginStatus: loginStatus,
            isKeyboardCaptureActive: isKeyboardCaptureActive,
            keyboardCaptureError: keyboardCaptureError,
            appVersion: appVersion,
            microphoneDevices: microphoneDevices,
            selectedMicrophoneUID: selectedMicrophoneUID,
            selectedASRProviders: selectedASRProviders,
            providerLoginStatuses: providerLoginStatuses,
            selectedLanguage: AppLanguageStore.selected
        )
        model.canCheckForUpdates = canCheckForUpdates
        self.model = model

        let view = SettingsPanelView(
            model: model,
            onBeginCapture: { [weak self] in
                self?.startLocalMonitor()
            },
            onEndCapture: { [weak self] in
                self?.stopLocalMonitor()
                self?.clearFocus()
            },
            onResetToggle: onResetToggle,
            onClearToggle: onClearToggle,
            onResetHold: onResetHold,
            onClearHold: onClearHold,
            onResetTranslation: onResetTranslation,
            onClearTranslation: onClearTranslation,
            onSelectMicrophone: onSelectMicrophone,
            onSelectASRProviders: onSelectASRProviders,
            onSelectLanguage: onSelectLanguage,
            onDeleteLocalLLMModel: onDeleteLocalLLMModel,
            onLogin: onLogin,
            onLogout: onLogout,
            onCopyLoginDebugInfo: onCopyLoginDebugInfo,
            onRepairLogin: onRepairLogin,
            onBageshuoVocabularyChanged: onBageshuoVocabularyChanged,
            onCopyLogPath: onCopyLogPath,
            onOpenLog: onOpenLog,
            onExportLogs: onExportLogs,
            onCheckForUpdates: onCheckForUpdates,
            onRequestAccessibility: onRequestAccessibility,
            localLLMDownloadManager: localLLMDownloadManager
        )
        let hosting = SettingsHostingView(rootView: view)
        hosting.frame = NSRect(x: 0, y: 0, width: SettingsPanelView.panelWidth, height: SettingsPanelView.panelHeight)

        if panel == nil {
            let panel = SettingsPanelWindow(
                contentRect: hosting.frame,
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            panel.title = L10n.text(en: "Settings", zh: "设置")
            panel.backgroundColor = NSColor.windowBackgroundColor
            panel.isOpaque = true
            panel.hasShadow = true
            panel.isReleasedWhenClosed = false
            // Keep the settings window open when the app loses focus (NSPanel hides by default).
            panel.hidesOnDeactivate = false
            panel.delegate = self
            self.panel = panel
        }

        panel?.contentView = hosting
        panel?.title = L10n.text(en: "Settings", zh: "设置")
        panel?.setContentSize(hosting.frame.size)
        panel?.center()
        if let panel {
            bringPanelToFront(panel)
        }
        panel?.initialFirstResponder = nil
        _ = panel?.makeFirstResponder(nil)
    }

    func complete(with shortcut: HotkeyShortcut, for slot: HotkeyShortcutSlot) {
        switch slot {
        case .toggle:
            model?.toggleShortcut = shortcut
            model?.toggleShortcutName = shortcut.settingsDisplayName
        case .hold:
            model?.holdShortcut = shortcut
            model?.holdShortcutName = shortcut.settingsDisplayName
        case .translation:
            model?.translationShortcut = shortcut
            model?.translationShortcutName = shortcut.settingsDisplayName
        }
        model?.capturingShortcut = nil
        model?.shortcutErrorMessage = nil
        clearFocus()
    }

    func showShortcutConflict(for slot: HotkeyShortcutSlot) {
        model?.capturingShortcut = nil
        switch slot {
        case .toggle:
            model?.shortcutErrorMessage = L10n.text(en: "Short press, hold-to-talk, and translation must use different keys.", zh: "短按、按住说话和翻译必须使用不同按键。")
        case .hold:
            model?.shortcutErrorMessage = L10n.text(en: "Hold-to-talk, short press, and translation must use different keys.", zh: "按住说话、短按和翻译必须使用不同按键。")
        case .translation:
            model?.shortcutErrorMessage = L10n.text(en: "Translation and recording shortcuts must use different keys.", zh: "翻译和录音快捷键必须使用不同按键。")
        }
        clearFocus()
    }

    func refreshShortcuts(
        toggleShortcut: HotkeyShortcut?,
        holdShortcut: HotkeyShortcut?,
        translationShortcut: HotkeyShortcut?
    ) {
        guard panel?.isVisible == true, let model else { return }
        let nextToggleName = Self.shortcutName(toggleShortcut)
        let nextHoldName = Self.holdShortcutName(holdShortcut)
        let nextTranslationName = Self.shortcutName(translationShortcut)
        if model.toggleShortcut != toggleShortcut { model.toggleShortcut = toggleShortcut }
        if model.holdShortcut != holdShortcut { model.holdShortcut = holdShortcut }
        if model.translationShortcut != translationShortcut { model.translationShortcut = translationShortcut }
        if model.toggleShortcutName != nextToggleName { model.toggleShortcutName = nextToggleName }
        if model.holdShortcutName != nextHoldName { model.holdShortcutName = nextHoldName }
        if model.translationShortcutName != nextTranslationName { model.translationShortcutName = nextTranslationName }
        if model.capturingShortcut != nil { model.capturingShortcut = nil }
        if model.shortcutErrorMessage != nil { model.shortcutErrorMessage = nil }
    }

    func refreshLoginStatus(
        _ loginStatus: LoginStatus,
        providerStatuses: [ASRProvider: LoginStatus] = [:]
    ) {
        guard panel?.isVisible == true, let model else { return }
        if model.loginStatus != loginStatus {
            model.loginStatus = loginStatus
        }
        if !providerStatuses.isEmpty, model.providerLoginStatuses != providerStatuses {
            model.providerLoginStatuses = providerStatuses
        }
    }

    func refreshBageshuoVocabularyWordCount(_ wordCount: Int) {
        guard panel?.isVisible == true, let model else { return }
        if model.bageshuoVocabularyWordCount != wordCount {
            model.bageshuoVocabularyWordCount = wordCount
        }
    }

    func refreshKeyboardCaptureState(isActive: Bool, error: String?) {
        guard panel?.isVisible == true, let model else { return }
        if model.isKeyboardCaptureActive != isActive {
            model.isKeyboardCaptureActive = isActive
        }
        if model.keyboardCaptureError != error {
            model.keyboardCaptureError = error
        }
    }

    func refreshLanguage(_ language: AppLanguage) {
        guard panel?.isVisible == true, let model else { return }
        if model.selectedLanguage != language {
            model.selectedLanguage = language
        }
        let nextToggleName = Self.shortcutName(model.toggleShortcut)
        let nextHoldName = Self.holdShortcutName(model.holdShortcut)
        let nextTranslationName = Self.shortcutName(model.translationShortcut)
        if model.toggleShortcutName != nextToggleName { model.toggleShortcutName = nextToggleName }
        if model.holdShortcutName != nextHoldName { model.holdShortcutName = nextHoldName }
        if model.translationShortcutName != nextTranslationName { model.translationShortcutName = nextTranslationName }
        if model.mlxRuntimeDiagnostic != nil {
            model.refreshMLXRuntimeDiagnostic()
        }
        let title = L10n.text(en: "Settings", zh: "设置")
        if panel?.title != title {
            panel?.title = title
        }
    }

    func windowWillClose(_ notification: Notification) {
        model?.flushPendingPromptWrites()
        if model?.isPanelVisible == true {
            model?.isPanelVisible = false
        }
        if !isClosingFromCode {
            cancel()
        }
    }

    func windowDidResignKey(_ notification: Notification) {
        model?.flushPendingPromptWrites()
        guard model?.capturingShortcut != nil else { return }
        model?.capturingShortcut = nil
        stopLocalMonitor()
        clearFocus()
    }

    private func startLocalMonitor() {
        stopLocalMonitor()
        onCaptureStateChanged?(true)
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged]) { [weak self] event in
            guard let self else { return event }

            if event.type == .keyDown, event.keyCode == 53 {
                Task { @MainActor in
                    self.model?.capturingShortcut = nil
                    self.stopLocalMonitor()
                    self.clearFocus()
                }
                return nil
            }

            guard let shortcut = HotkeyShortcut.from(event: event) else {
                return nil
            }

            Task { @MainActor in
                guard let slot = self.model?.capturingShortcut else { return }
                self.stopLocalMonitor()
                _ = self.onCapture?(slot, shortcut)
            }
            return nil
        }
    }

    private func stopLocalMonitor() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
            onCaptureStateChanged?(false)
        }
    }

    private func clearFocus() {
        panel?.makeFirstResponder(nil)
    }

    private func refresh(
        _ model: SettingsPanelModel,
        currentToggleShortcut: HotkeyShortcut?,
        currentHoldShortcut: HotkeyShortcut?,
        currentTranslationShortcut: HotkeyShortcut?,
        loginStatus: LoginStatus,
        isKeyboardCaptureActive: Bool,
        keyboardCaptureError: String?,
        microphoneDevices: [AudioInputDevice],
        selectedMicrophoneUID: String?,
        selectedASRProviders: ASRProviderSelection,
        providerLoginStatuses: [ASRProvider: LoginStatus],
        canCheckForUpdates: Bool
    ) {
        let nextToggleName = Self.shortcutName(currentToggleShortcut)
        let nextHoldName = Self.holdShortcutName(currentHoldShortcut)
        let nextTranslationName = Self.shortcutName(currentTranslationShortcut)
        let nextLanguage = AppLanguageStore.selected
        let nextBageshuoCount = BageshuoVocabularyStore.importedWordCount
        let nextLaunchAtLogin = LaunchAtLoginStore.isEnabled

        if model.toggleShortcut != currentToggleShortcut { model.toggleShortcut = currentToggleShortcut }
        if model.holdShortcut != currentHoldShortcut { model.holdShortcut = currentHoldShortcut }
        if model.translationShortcut != currentTranslationShortcut { model.translationShortcut = currentTranslationShortcut }
        if model.toggleShortcutName != nextToggleName { model.toggleShortcutName = nextToggleName }
        if model.holdShortcutName != nextHoldName { model.holdShortcutName = nextHoldName }
        if model.translationShortcutName != nextTranslationName { model.translationShortcutName = nextTranslationName }
        if model.loginStatus != loginStatus { model.loginStatus = loginStatus }
        if model.isKeyboardCaptureActive != isKeyboardCaptureActive { model.isKeyboardCaptureActive = isKeyboardCaptureActive }
        if model.keyboardCaptureError != keyboardCaptureError { model.keyboardCaptureError = keyboardCaptureError }
        if model.microphoneDevices != microphoneDevices { model.microphoneDevices = microphoneDevices }
        if model.selectedMicrophoneUID != selectedMicrophoneUID { model.selectedMicrophoneUID = selectedMicrophoneUID }
        if model.selectedASRProviders != selectedASRProviders { model.selectedASRProviders = selectedASRProviders }
        if model.providerLoginStatuses != providerLoginStatuses { model.providerLoginStatuses = providerLoginStatuses }
        if model.selectedLanguage != nextLanguage { model.selectedLanguage = nextLanguage }
        if model.bageshuoVocabularyWordCount != nextBageshuoCount { model.bageshuoVocabularyWordCount = nextBageshuoCount }
        if model.canCheckForUpdates != canCheckForUpdates { model.canCheckForUpdates = canCheckForUpdates }
        if model.launchAtLoginEnabled != nextLaunchAtLogin { model.launchAtLoginEnabled = nextLaunchAtLogin }
        model.refreshLocalModelStatus()
        model.refreshVocabularyAndAutoLearning()
        let title = L10n.text(en: "Settings", zh: "设置")
        if panel?.title != title {
            panel?.title = title
        }
    }

    private func bringPanelToFront(_ panel: NSPanel) {
        if model?.isPanelVisible != true {
            model?.isPanelVisible = true
        }
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func cancel() {
        model?.flushPendingPromptWrites()
        if model?.isPanelVisible == true {
            model?.isPanelVisible = false
        }
        stopLocalMonitor()
        isClosingFromCode = true
        panel?.orderOut(nil)
        isClosingFromCode = false
        onCancel?()
    }

    private static func shortcutName(_ shortcut: HotkeyShortcut?) -> String {
        shortcut?.settingsDisplayName ?? L10n.text(en: "Not Set", zh: "未设置")
    }

    private static func holdShortcutName(_ shortcut: HotkeyShortcut?) -> String {
        shortcutName(shortcut)
    }
}

final class SettingsHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

final class SettingsPanelWindow: NSPanel {
    override func sendEvent(_ event: NSEvent) {
        activateForFirstMouseIfNeeded(event)
        if handleStandardTextEditingKey(event) {
            return
        }
        super.sendEvent(event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if handleStandardTextEditingKey(event) {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    private func handleStandardTextEditingKey(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased(),
              let textView = firstResponder as? NSTextView
        else {
            return false
        }

        switch key {
        case "a":
            textView.selectAll(nil)
        case "c":
            textView.copy(nil)
        case "v":
            textView.paste(nil)
        case "x":
            textView.cut(nil)
        case "z" where event.modifierFlags.contains(.shift):
            textView.undoManager?.redo()
        case "z":
            textView.undoManager?.undo()
        default:
            return false
        }
        return true
    }

    static func shouldActivateBeforeHandlingMouseDown(
        eventType: NSEvent.EventType,
        isKeyWindow: Bool,
        isAppActive: Bool
    ) -> Bool {
        eventType == .leftMouseDown && (!isKeyWindow || !isAppActive)
    }

    private func activateForFirstMouseIfNeeded(_ event: NSEvent) {
        guard Self.shouldActivateBeforeHandlingMouseDown(
            eventType: event.type,
            isKeyWindow: isKeyWindow,
            isAppActive: NSApp.isActive
        ) else {
            return
        }

        makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}

@MainActor
private final class SettingsPanelModel: ObservableObject {
    @Published var isPanelVisible = false
    @Published var toggleShortcut: HotkeyShortcut?
    @Published var holdShortcut: HotkeyShortcut?
    @Published var translationShortcut: HotkeyShortcut?
    @Published var toggleShortcutName: String
    @Published var holdShortcutName: String
    @Published var translationShortcutName: String
    @Published var loginStatus: LoginStatus
    @Published var isKeyboardCaptureActive: Bool
    @Published var keyboardCaptureError: String?
    @Published var capturingShortcut: HotkeyShortcutSlot?
    @Published var shortcutErrorMessage: String?
    @Published var canCheckForUpdates: Bool = false
    let appVersion: String
    @Published var microphoneDevices: [AudioInputDevice]
    @Published var selectedMicrophoneUID: String?
    @Published var selectedASRProviders: ASRProviderSelection
    @Published var providerLoginStatuses: [ASRProvider: LoginStatus]
    @Published var sendContextToAndroidASR = AndroidASRSettingsStore.sendContext
    @Published var androidPersonalLexiconEnabled = AndroidASRSettingsStore.personalLexiconEnabled
    @Published var selectedLanguage: AppLanguage
    @Published var copyResultWhenInsertionFails = TextInsertionSettingsStore.copyResultWhenInsertionFails
    @Published var checksFocusedTextInputBeforeRecording = TextInsertionSettingsStore.checksFocusedTextInputBeforeRecording
    @Published var launchAtLoginEnabled = LaunchAtLoginStore.isEnabled
    @Published var overlayShowsCancelControl = OverlayAppearanceStore.showsCancelControl
    @Published var overlayShowsSubmitControl = OverlayAppearanceStore.showsSubmitControl
    @Published var overlayShowsBorderLight = OverlayAppearanceStore.showsBorderLight
    @Published var selectedOverlaySize = OverlayAppearanceStore.size
    @Published var selectedWaveformStyle = OverlayAppearanceStore.waveformStyle
    @Published var overlayWaveformNoiseFloor = OverlayAppearanceStore.waveformNoiseFloor
    @Published var overlayAnimationIntensity = OverlayAppearanceStore.animationIntensity
    @Published var overlaySurfaceOpacity = OverlayAppearanceStore.surfaceOpacity
    @Published var localPostProcessingEnabled = LocalLLMSettingsStore.postProcessingEnabled
    @Published var correctionBackend = CorrectionSettingsStore.backend
    @Published var selectedLocalLLMModel = LocalLLMSettingsStore.selectedModel
    @Published var remoteLLMProfiles = RemoteLLMSettingsStore.profiles
    @Published var selectedRemoteLLMProfile = RemoteLLMSettingsStore.selectedProfile
    @Published var remoteLLMAPIKey = ""
    @Published var localVocabulary = LocalLLMSettingsStore.vocabulary
    @Published var vocabularyEntries = VocabularyStore.entries()
    @Published var bageshuoVocabularyWordCount = BageshuoVocabularyStore.importedWordCount
    @Published var autoVocabularyEnabled = AutoVocabularySettingsStore.enabled
    @Published var autoVocabularyAutoExtractEnabled = AutoVocabularySettingsStore.autoExtractEnabled
    @Published var autoVocabularyBatchThreshold = AutoVocabularySettingsStore.batchThreshold
    @Published var autoVocabularySnapshot = CorrectionPendingQueue.shared.snapshot()
    @Published var isExtractingVocabulary = false
    @Published var localPunctuationStyle = LocalLLMSettingsStore.punctuationStyle
    @Published var localRemoveFillerWords = LocalLLMSettingsStore.removeFillerWords
    @Published var localSoftenEmotionalLanguage = LocalLLMSettingsStore.softenEmotionalLanguage
    @Published var localOutputStyle = LocalLLMSettingsStore.outputStyle
    @Published var localOutputStyleStrength = LocalLLMSettingsStore.outputStyleStrength
    @Published var localCustomOutputStyleInstruction = LocalLLMSettingsStore.customOutputStyleInstruction
    @Published var includeCurrentTimeContext = LocalLLMSettingsStore.includeCurrentTimeContext
    @Published var includeFrontmostAppContext = LocalLLMSettingsStore.includeFrontmostAppContext
    @Published var includeWindowTitleContext = LocalLLMSettingsStore.includeWindowTitleContext
    @Published var includeRecentDictationContext = LocalLLMSettingsStore.includeRecentDictationContext
    @Published var selectionEditingEnabled = LocalLLMSettingsStore.selectionEditingEnabled
    @Published var translationTargetLanguage = LocalLLMSettingsStore.translationTargetLanguage
    @Published var localIncrementalSystemPrompt = LocalLLMSettingsStore.incrementalSystemPrompt
    @Published var localUserIdentity = LocalLLMSettingsStore.userIdentity
    @Published var localSystemPrompt = LocalLLMSettingsStore.customSystemPrompt
    @Published var localUserPromptTemplate = LocalLLMSettingsStore.customUserPromptTemplate
    @Published var allLocalModels: [LocalLLMModel] = []
    @Published var downloadedLocalModelIDs: Set<String> = []
    @Published var mlxRuntimeDiagnostic: LocalMLXRuntimeDiagnostic?

    private var localModelStatusTask: Task<Void, Never>?
    private var localModelStatusGeneration = 0
    private var mlxDiagnosticTask: Task<Void, Never>?
    private var mlxDiagnosticGeneration = 0
    private var pendingPromptWrites: [String: (task: Task<Void, Never>, write: @MainActor () -> Void)] = [:]

    init(
        toggleShortcut: HotkeyShortcut?,
        holdShortcut: HotkeyShortcut?,
        translationShortcut: HotkeyShortcut?,
        toggleShortcutName: String,
        holdShortcutName: String,
        translationShortcutName: String,
        loginStatus: LoginStatus,
        isKeyboardCaptureActive: Bool,
        keyboardCaptureError: String?,
        appVersion: String,
        microphoneDevices: [AudioInputDevice],
        selectedMicrophoneUID: String?,
        selectedASRProviders: ASRProviderSelection,
        providerLoginStatuses: [ASRProvider: LoginStatus],
        selectedLanguage: AppLanguage
    ) {
        self.toggleShortcut = toggleShortcut
        self.holdShortcut = holdShortcut
        self.translationShortcut = translationShortcut
        self.toggleShortcutName = toggleShortcutName
        self.holdShortcutName = holdShortcutName
        self.translationShortcutName = translationShortcutName
        self.loginStatus = loginStatus
        self.isKeyboardCaptureActive = isKeyboardCaptureActive
        self.keyboardCaptureError = keyboardCaptureError
        self.appVersion = appVersion
        self.microphoneDevices = microphoneDevices
        self.selectedMicrophoneUID = selectedMicrophoneUID
        self.selectedASRProviders = selectedASRProviders
        self.providerLoginStatuses = providerLoginStatuses
        self.selectedLanguage = selectedLanguage
        refreshLocalModelStatus()
    }

    var isLoggedIn: Bool {
        selectedASRProviders.sortedProviders.allSatisfy { provider in
            !provider.requiresLogin || providerLoginStatuses[provider] == .loggedIn
        }
    }

    func loginStatus(for provider: ASRProvider) -> LoginStatus {
        providerLoginStatuses[provider] ?? .notLoggedIn
    }

    func isLocalModelDownloaded(_ localModel: LocalLLMModel) -> Bool {
        downloadedLocalModelIDs.contains(localModel.id)
    }

    var downloadedLocalModels: [LocalLLMModel] {
        allLocalModels.filter { downloadedLocalModelIDs.contains($0.id) }
    }

    var downloadedLocalModelCount: Int {
        downloadedLocalModelIDs.count
    }

    var canEnableLocalPostProcessing: Bool {
        downloadedLocalModelIDs.contains(selectedLocalLLMModel.id)
    }

    var canEnablePostProcessing: Bool {
        switch correctionBackend {
        case .local:
            canEnableLocalPostProcessing
        case .remote:
            selectedRemoteLLMProfile?.hasModelConfiguration == true
        }
    }

    var selectedLocalModelStatusText: String {
        canEnableLocalPostProcessing
            ? L10n.text(en: "Ready", zh: "已就绪")
            : L10n.text(en: "Not Downloaded", zh: "未下载")
    }

    var selectedLocalModelStatusIsHealthy: Bool {
        canEnableLocalPostProcessing
    }

    func refreshLocalModelStatus() {
        localModelStatusGeneration += 1
        let generation = localModelStatusGeneration
        localModelStatusTask?.cancel()
        localModelStatusTask = Task.detached(priority: .utility) { [weak self] in
            let models = LocalLLMModel.allCases
            var downloadedIDs = Set<String>()
            downloadedIDs.reserveCapacity(models.count)
            for localModel in models where localModel.isDownloaded {
                downloadedIDs.insert(localModel.id)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.localModelStatusGeneration == generation else { return }
                if self.allLocalModels != models {
                    self.allLocalModels = models
                }
                if self.downloadedLocalModelIDs != downloadedIDs {
                    self.downloadedLocalModelIDs = downloadedIDs
                }
                if self.correctionBackend == .local,
                   !downloadedIDs.contains(self.selectedLocalLLMModel.id),
                   self.localPostProcessingEnabled {
                    self.localPostProcessingEnabled = false
                    CorrectionSettingsStore.postProcessingEnabled = false
                }
            }
        }
    }

    func refreshVocabularyAndAutoLearning() {
        let nextEntries = VocabularyStore.entries()
        let nextVocabulary = LocalLLMSettingsStore.vocabulary
        let nextEnabled = AutoVocabularySettingsStore.enabled
        let nextAutoExtract = AutoVocabularySettingsStore.autoExtractEnabled
        let nextThreshold = AutoVocabularySettingsStore.batchThreshold
        let nextSnapshot = CorrectionPendingQueue.shared.snapshot()

        if vocabularyEntries != nextEntries { vocabularyEntries = nextEntries }
        if localVocabulary != nextVocabulary { localVocabulary = nextVocabulary }
        if autoVocabularyEnabled != nextEnabled { autoVocabularyEnabled = nextEnabled }
        if autoVocabularyAutoExtractEnabled != nextAutoExtract { autoVocabularyAutoExtractEnabled = nextAutoExtract }
        if autoVocabularyBatchThreshold != nextThreshold { autoVocabularyBatchThreshold = nextThreshold }
        if autoVocabularySnapshot != nextSnapshot { autoVocabularySnapshot = nextSnapshot }
    }

    func refreshMLXRuntimeDiagnostic() {
        mlxDiagnosticGeneration += 1
        let generation = mlxDiagnosticGeneration
        mlxDiagnosticTask?.cancel()
        mlxDiagnosticTask = Task.detached(priority: .utility) { [weak self] in
            let diagnostic = LocalMLXRuntimeDiagnostic.current()
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.mlxDiagnosticGeneration == generation else { return }
                if self.mlxRuntimeDiagnostic?.isAvailable != diagnostic.isAvailable
                    || self.mlxRuntimeDiagnostic?.message != diagnostic.message
                    || self.mlxRuntimeDiagnostic?.detail != diagnostic.detail {
                    self.mlxRuntimeDiagnostic = diagnostic
                }
            }
        }
    }

    func schedulePromptWrite(key: String, _ write: @escaping @MainActor () -> Void) {
        pendingPromptWrites[key]?.task.cancel()
        let task = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(130))
            guard !Task.isCancelled else { return }
            self?.pendingPromptWrites.removeValue(forKey: key)
            write()
        }
        pendingPromptWrites[key] = (task, write)
    }

    func flushPendingPromptWrites() {
        let pending = pendingPromptWrites
        pendingPromptWrites.removeAll()
        for (_, entry) in pending {
            entry.task.cancel()
            entry.write()
        }
    }
}

private enum SettingsTab: String, CaseIterable, Identifiable {
    case general
    case account
    case features
    case ai
    case diagnose
    case about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general:
            L10n.text(en: "General", zh: "通用")
        case .account:
            L10n.text(en: "Account", zh: "账号")
        case .features:
            L10n.text(en: "Features", zh: "功能")
        case .ai:
            "AI"
        case .diagnose:
            L10n.text(en: "Diagnose", zh: "诊断")
        case .about:
            L10n.text(en: "About", zh: "关于")
        }
    }

    var iconName: String {
        switch self {
        case .general:
            return "gearshape"
        case .account:
            return "person.crop.circle"
        case .features:
            return "xmark.triangle.circle.square"
        case .ai:
            return "sparkles"
        case .diagnose:
            return "wrench.and.screwdriver"
        case .about:
            return "info.circle"
        }
    }

    var fallbackIconName: String {
        switch self {
        case .features:
            return "square.grid.2x2"
        default:
            return iconName
        }
    }

    var iconTint: Color {
        switch self {
        case .general:
            return Color(red: 0.22, green: 0.48, blue: 0.92)
        case .account:
            return Color(red: 0.38, green: 0.35, blue: 0.86)
        case .features:
            return Color(red: 0.91, green: 0.46, blue: 0.18)
        case .ai:
            return Color(red: 0.68, green: 0.30, blue: 0.86)
        case .diagnose:
            return Color(red: 0.08, green: 0.58, blue: 0.54)
        case .about:
            return Color(red: 0.42, green: 0.48, blue: 0.56)
        }
    }
}

private enum SettingsToastKind: Equatable {
    case success
    case info
    case error

    var iconName: String {
        switch self {
        case .success:
            return "checkmark.circle.fill"
        case .info:
            return "info.circle.fill"
        case .error:
            return "exclamationmark.triangle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .success:
            return .green
        case .info:
            return .accentColor
        case .error:
            return .orange
        }
    }
}

private struct SettingsToast: Identifiable, Equatable {
    let id = UUID()
    let message: String
    let kind: SettingsToastKind
}

private struct CompatibleSystemImage: View {
    let systemName: String
    let fallbackSystemName: String

    @MainActor
    private static var imageCache: [String: NSImage] = [:]

    var body: some View {
        Image(nsImage: Self.cachedImage(systemName: systemName, fallbackSystemName: fallbackSystemName))
    }

    @MainActor
    private static func cachedImage(systemName: String, fallbackSystemName: String) -> NSImage {
        let key = "\(systemName)|\(fallbackSystemName)"
        if let cached = imageCache[key] {
            return cached
        }
        for name in [systemName, fallbackSystemName] {
            if let image = NSImage(systemSymbolName: name, accessibilityDescription: nil) {
                image.isTemplate = true
                imageCache[key] = image
                return image
            }
        }
        let empty = NSImage()
        imageCache[key] = empty
        return empty
    }
}

private struct SettingsToastView: View {
    let toast: SettingsToast

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: toast.kind.iconName)
                .font(.system(size: 14, weight: .semibold))
                .foregroundColor(toast.kind.tint)
                .frame(width: 18, height: 18)

            Text(toast.message)
                .font(.system(size: 12))
                .foregroundColor(.primary)
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(width: 360, alignment: .leading)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(toast.kind.tint.opacity(0.28), lineWidth: 1)
        )
        .shadow(color: .black.opacity(0.16), radius: 14, y: 8)
        .accessibilityElement(children: .combine)
    }
}

private enum CorrectionDebugSelection: Hashable {
    case remote
    case local(LocalLLMModel)
}

private extension HotkeyShortcutSlot {
    var accessibilityName: String {
        switch self {
        case .toggle:
            return L10n.text(en: "Short press", zh: "短按")
        case .hold:
            return L10n.text(en: "Hold-to-talk", zh: "按住说话")
        case .translation:
            return L10n.text(en: "Translation", zh: "翻译")
        }
    }

    var helpName: String {
        switch self {
        case .toggle:
            return L10n.text(en: "short press", zh: "短按")
        case .hold:
            return L10n.text(en: "hold-to-talk", zh: "按住说话")
        case .translation:
            return L10n.text(en: "translation", zh: "翻译")
        }
    }
}

enum SettingsPanelLayoutMetrics {
    static let localModelActionColumnWidth: CGFloat = 64
    static let localModelDownloadAccessoryWidth: CGFloat = 64
    static let localModelProgressTextWidth: CGFloat = 68
}

private struct SettingsPanelView: View {
    @ObservedObject var model: SettingsPanelModel
    let onBeginCapture: () -> Void
    let onEndCapture: () -> Void
    let onResetToggle: () -> Void
    let onClearToggle: () -> Void
    let onResetHold: () -> Void
    let onClearHold: () -> Void
    let onResetTranslation: () -> Void
    let onClearTranslation: () -> Void
    let onSelectMicrophone: (String?) -> Void
    let onSelectASRProviders: (ASRProviderSelection) -> Void
    let onSelectLanguage: (AppLanguage) -> Void
    let onDeleteLocalLLMModel: (LocalLLMModel) async throws -> Void
    let onLogin: () -> Void
    let onLogout: () -> Void
    let onCopyLoginDebugInfo: () -> Void
    let onRepairLogin: () -> Void
    let onBageshuoVocabularyChanged: () -> Void
    let onCopyLogPath: () -> Void
    let onOpenLog: () -> Void
    let onExportLogs: () -> Void
    let onCheckForUpdates: () -> Void
    let onRequestAccessibility: () -> Void
    let localLLMDownloadManager: LocalLLMDownloadManager
    @State private var selectedTab: SettingsTab = .general
    @State private var deletingLocalModels: Set<LocalLLMModel> = []
    @State private var validatingLocalModels: Set<LocalLLMModel> = []
    @State private var isAddingLocalModel = false
    @State private var settingsToast: SettingsToast?
    @State private var validatingRemoteModelIDs: Set<String> = []
    @State private var vocabularyDraft = ""
    @State private var editingVocabularyEntry: VocabularyEntry?
    @State private var editingVocabularyTermDraft = ""
    @State private var editingVocabularyAliasesDraft = ""
    @State private var manualCorrectionOriginal = ""
    @State private var manualCorrectionCorrected = ""
    @State private var isManualCorrectionExpanded = false
    @State private var editingSuggestion: VocabularySuggestion?
    @State private var editingSuggestionTermDraft = ""
    @State private var editingSuggestionAliasesDraft = ""
    @State private var customOutputStyleEditorHeight: CGFloat = 82
    @State private var userIdentityEditorHeight: CGFloat = 92
    @State private var incrementalSystemPromptEditorHeight: CGFloat = 118
    @FocusState private var isVocabularyFieldFocused: Bool
    @State private var systemPromptEditorHeight: CGFloat = 192
    @State private var userMessageEditorHeight: CGFloat = 118
    @State private var isResizingPromptEditor = false
    @State private var correctionDebugBackend = CorrectionSettingsStore.backend
    @State private var correctionDebugModel = LocalLLMPostProcessor.configuredModel
    @State private var correctionDebugInput = ""
    @State private var correctionDebugOutput = ""
    @State private var correctionDebugDurationText = ""
    @State private var correctionDebugError: String?
    @State private var correctionDebugTraceURL: URL?
    @State private var isRunningCorrectionDebug = false
    @State private var runningASRDemoProviders: Set<ASRProvider> = []
    @State private var editingRemoteModelProfile: RemoteLLMModelProfile?
    @State private var isAddingRemoteModelProfile = false

    var body: some View {
        VStack(spacing: 0) {
            tabBar
                .padding(.top, 12)
                .padding(.horizontal, 18)

            Divider()
                .padding(.top, 12)

            tabContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .frame(width: Self.panelWidth, height: Self.panelHeight)
        .onReceive(NotificationCenter.default.publisher(for: .douvoVocabularyDidChange)) { _ in
            model.refreshVocabularyAndAutoLearning()
        }
        .onReceive(NotificationCenter.default.publisher(for: .douvoAutoVocabularyQueueDidChange)) { _ in
            model.refreshVocabularyAndAutoLearning()
        }
        .overlay(alignment: .bottom) {
            if let settingsToast {
                SettingsToastView(toast: settingsToast)
                    .padding(.bottom, 16)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
                    .zIndex(1)
            }
        }
    }

    private var tabBar: some View {
        HStack(spacing: 8) {
            ForEach(SettingsTab.allCases) { tab in
                settingsTabItem(tab)
            }
        }
        .frame(maxWidth: .infinity)
    }

    private func settingsTabItem(_ tab: SettingsTab) -> some View {
        Button {
            model.capturingShortcut = nil
            model.shortcutErrorMessage = nil
            onEndCapture()
            selectedTab = tab
        } label: {
            VStack(spacing: 5) {
                CompatibleSystemImage(systemName: tab.iconName, fallbackSystemName: tab.fallbackIconName)
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(tabIconColor(for: tab))
                    .frame(width: 20, height: 18, alignment: .center)
                Text(tab.title)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundColor(selectedTab == tab ? .primary : .secondary)
                    .frame(height: 13, alignment: .center)
            }
            .frame(width: 68, height: 48)
            .background(tabBackground(for: tab), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .focusable(false)
    }

    private func tabBackground(for tab: SettingsTab) -> Color {
        selectedTab == tab ? tab.iconTint.opacity(0.16) : Color.clear
    }

    private func tabIconColor(for tab: SettingsTab) -> Color {
        selectedTab == tab ? tab.iconTint : tab.iconTint.opacity(0.62)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .general:
            generalTab
        case .account:
            accountTab
        case .features:
            featuresTab
        case .ai:
            aiTab
        case .diagnose:
            diagnoseTab
        case .about:
            aboutTab
        }
    }

    private var generalTab: some View {
        settingsPage {
            VStack(alignment: .leading, spacing: Self.settingsGroupSpacing) {
                settingsTitle(L10n.text(en: "Startup", zh: "启动"))

                settingsSection {
                    settingsListRow(L10n.text(en: "Launch at Login", zh: "开机自启动")) {
                        Toggle("", isOn: launchAtLoginBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                settingsTitle(L10n.text(en: "Shortcuts", zh: "快捷键"))

                settingsSection {
                    settingsListRow(L10n.text(en: "Short Press", zh: "短按")) {
                        shortcutButtons(
                            slot: .toggle,
                            name: model.toggleShortcutName,
                            resetHelp: L10n.text(en: "Reset short press key", zh: "重置短按按键"),
                            clearHelp: L10n.text(en: "Clear short press key", zh: "清除短按按键"),
                            onReset: {
                                model.capturingShortcut = nil
                                model.shortcutErrorMessage = nil
                                onResetToggle()
                                model.toggleShortcut = HotkeyShortcut.defaultShortcut
                                model.toggleShortcutName = HotkeyShortcut.defaultShortcut.settingsDisplayName
                                onEndCapture()
                            },
                            onClear: {
                                model.capturingShortcut = nil
                                model.shortcutErrorMessage = nil
                                onClearToggle()
                                model.toggleShortcut = nil
                                model.toggleShortcutName = L10n.text(en: "Not Set", zh: "未设置")
                                onEndCapture()
                            }
                        )
                    }

                    settingsDivider()

                    settingsListRow(L10n.text(en: "Hold", zh: "按住说话")) {
                        shortcutButtons(
                            slot: .hold,
                            name: model.holdShortcutName,
                            resetHelp: L10n.text(en: "Reset hold-to-talk key", zh: "重置按住说话按键"),
                            clearHelp: L10n.text(en: "Clear hold-to-talk key", zh: "清除按住说话按键"),
                            onReset: {
                                model.capturingShortcut = nil
                                model.shortcutErrorMessage = nil
                                onResetHold()
                                model.holdShortcut = HotkeyShortcut.defaultHoldShortcut
                                model.holdShortcutName = HotkeyShortcut.defaultHoldShortcut.settingsDisplayName
                                onEndCapture()
                            },
                            onClear: {
                                model.capturingShortcut = nil
                                model.shortcutErrorMessage = nil
                                onClearHold()
                                model.holdShortcut = nil
                                model.holdShortcutName = L10n.text(en: "Not Set", zh: "未设置")
                                onEndCapture()
                            }
                        )
                    }

                }

                if let message = model.shortcutErrorMessage {
                    Text(message)
                        .font(.system(size: 12))
                        .foregroundColor(.red)
                        .padding(.horizontal, 14)
                }

                settingsTitle(L10n.text(en: "Input", zh: "输入"))

                settingsSection {
                    settingsListRow(L10n.text(en: "Microphone", zh: "麦克风")) {
                        Picker("", selection: microphoneBinding) {
                            Text(L10n.text(en: "System Default", zh: "系统默认")).tag(String?.none)
                            ForEach(model.microphoneDevices) { device in
                                Text(device.name).tag(Optional(device.uid))
                            }
                        }
                        .labelsHidden()
                        .id(model.selectedLanguage)
                        .pickerStyle(.menu)
                        .frame(width: Self.settingsRowContentWidth, alignment: .trailing)
                    }
                }

                settingsTitle(L10n.text(en: "Appearance", zh: "外观"))

                settingsSection {
                    settingsListRow(L10n.text(en: "Language", zh: "语言")) {
                        Picker("", selection: languageBinding) {
                            ForEach(AppLanguage.allCases) { language in
                                Text(language.displayName).tag(language)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 180, alignment: .trailing)
                    }

                    settingsDivider()

                    settingsListRow(L10n.text(en: "Overlay Size", zh: "浮窗尺寸")) {
                        Picker("", selection: overlaySizeBinding) {
                            ForEach(OverlayAppearanceStore.Size.allCases) { size in
                                Text(size.displayName).tag(size)
                            }
                        }
                        .id(model.selectedLanguage)
                        .labelsHidden()
                        .pickerStyle(.segmented)
                        .frame(width: 180, alignment: .trailing)
                    }

                    settingsDivider()

                    settingsListRow(L10n.text(en: "Animation", zh: "动画强度")) {
                        Picker("", selection: overlayAnimationIntensityBinding) {
                            ForEach(OverlayAppearanceStore.AnimationIntensity.allCases) { intensity in
                                Text(intensity.displayName).tag(intensity)
                            }
                        }
                        .labelsHidden()
                        .id(model.selectedLanguage)
                        .pickerStyle(.segmented)
                        .frame(width: 220, alignment: .trailing)
                    }

                    settingsDivider()

                    settingsListRow(
                        L10n.text(en: "Background Opacity", zh: "背景不透明度"),
                        labelWidth: 150
                    ) {
                        HStack(spacing: 8) {
                            Slider(
                                value: overlaySurfaceOpacityBinding,
                                in: OverlayAppearanceStore.surfaceOpacityRange,
                                step: 0.05
                            )
                            .controlSize(.small)
                            .frame(width: 156)

                            Text("\(Int((model.overlaySurfaceOpacity * 100).rounded()))%")
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(.secondary)
                                .frame(width: 38, alignment: .trailing)
                        }
                    }

                    settingsDivider()

                    settingsListRow(L10n.text(en: "Cancel Button", zh: "取消按钮")) {
                        Toggle("", isOn: overlayShowsCancelControlBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    settingsDivider()

                    settingsListRow(L10n.text(en: "Submit Button", zh: "提交按钮")) {
                        Toggle("", isOn: overlayShowsSubmitControlBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    settingsDivider()

                    settingsListRow(L10n.text(en: "Border Light", zh: "边框流光")) {
                        Toggle("", isOn: overlayShowsBorderLightBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    settingsDivider()

                    settingsListRow(L10n.text(en: "Waveform Style", zh: "波形样式")) {
                        Picker("", selection: overlayWaveformStyleBinding) {
                            ForEach(OverlayAppearanceStore.WaveformStyle.allCases) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                        .labelsHidden()
                        .id(model.selectedLanguage)
                        .pickerStyle(.segmented)
                        .frame(width: Self.settingsRowContentWidth, alignment: .trailing)
                    }

                    settingsDivider()

                    settingsListRow(
                        L10n.text(en: "Ignore Noise", zh: "忽略底噪"),
                        help: L10n.text(
                            en: "Raises the level that counts as silence.\nHigher values hide more background noise in the waveform.",
                            zh: "提高被视为空白的音量门槛。\n数值越高，波形里越容易忽略环境底噪。"
                        )
                    ) {
                        HStack(spacing: 8) {
                            Slider(
                                value: overlayWaveformNoiseFloorBinding,
                                in: OverlayAppearanceStore.waveformNoiseFloorRange,
                                step: 0.01
                            )
                            .controlSize(.small)

                            Text(String(format: "%.2f", model.overlayWaveformNoiseFloor))
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundColor(.secondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }

    private func shortcutButtons(
        slot: HotkeyShortcutSlot,
        name: String,
        resetHelp: String,
        clearHelp: String,
        onReset: @escaping () -> Void,
        onClear: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Button {
                model.capturingShortcut = slot
                model.shortcutErrorMessage = nil
                onBeginCapture()
            } label: {
                Text(name)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundColor(shortcutForeground(for: name))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .frame(width: 172, height: 24)
                    .background(shortcutBackground(for: slot), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(shortcutBorder(for: slot), lineWidth: 1)
                    )
                    .accessibilityLabel(L10n.text(en: "\(slot.accessibilityName) key \(name)", zh: "\(slot.accessibilityName)按键 \(name)"))
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(L10n.text(en: "Click to set \(slot.helpName) key", zh: "点击设置\(slot.helpName)按键"))

            shortcutIconButton(
                systemName: "arrow.counterclockwise",
                help: resetHelp,
                action: onReset
            )

            shortcutIconButton(
                systemName: "xmark",
                help: clearHelp,
                action: onClear
            )
        }
    }

    private func shortcutIconButton(
        systemName: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12, weight: .medium))
                .foregroundColor(.primary)
                .frame(width: 26, height: 24)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.clear, lineWidth: 1)
        )
        .help(help)
    }

    private func shortcutBackground(for slot: HotkeyShortcutSlot) -> Color {
        model.capturingShortcut == slot ? Color.accentColor.opacity(0.12) : Color.primary.opacity(0.08)
    }

    private func shortcutBorder(for slot: HotkeyShortcutSlot) -> Color {
        model.capturingShortcut == slot ? Color.accentColor.opacity(0.75) : Color.clear
    }

    private func shortcutForeground(for name: String) -> Color {
        name == L10n.text(en: "Not Set", zh: "未设置") || name == "Not Set" || name == "未设置" ? .secondary : .primary
    }

    private var languageBinding: Binding<AppLanguage> {
        Binding(
            get: { model.selectedLanguage },
            set: { newValue in
                model.selectedLanguage = newValue
                onSelectLanguage(newValue)
            }
        )
    }

    private var aiDependentFeaturesEnabled: Bool {
        model.localPostProcessingEnabled
    }

    private var microphoneBinding: Binding<String?> {
        Binding(
            get: { model.selectedMicrophoneUID },
            set: { newValue in
                model.selectedMicrophoneUID = newValue
                onSelectMicrophone(newValue)
            }
        )
    }

    private var launchAtLoginBinding: Binding<Bool> {
        Binding(
            get: { model.launchAtLoginEnabled },
            set: { newValue in
                do {
                    try LaunchAtLoginStore.setEnabled(newValue)
                    model.launchAtLoginEnabled = LaunchAtLoginStore.isEnabled
                } catch {
                    model.launchAtLoginEnabled = LaunchAtLoginStore.isEnabled
                    model.shortcutErrorMessage = L10n.text(
                        en: "Launch at login failed: \(error.localizedDescription)",
                        zh: "设置开机自启动失败：\(error.localizedDescription)"
                    )
                }
            }
        )
    }

    private var copyResultWhenInsertionFailsBinding: Binding<Bool> {
        Binding(
            get: { model.copyResultWhenInsertionFails },
            set: { newValue in
                model.copyResultWhenInsertionFails = newValue
                TextInsertionSettingsStore.copyResultWhenInsertionFails = newValue
            }
        )
    }

    private var checksFocusedTextInputBeforeRecordingBinding: Binding<Bool> {
        Binding(
            get: { model.checksFocusedTextInputBeforeRecording },
            set: { newValue in
                model.checksFocusedTextInputBeforeRecording = newValue
                TextInsertionSettingsStore.checksFocusedTextInputBeforeRecording = newValue
            }
        )
    }

    private var overlayShowsCancelControlBinding: Binding<Bool> {
        Binding(
            get: { model.overlayShowsCancelControl },
            set: { newValue in
                model.overlayShowsCancelControl = newValue
                OverlayAppearanceStore.showsCancelControl = newValue
            }
        )
    }

    private var overlayShowsSubmitControlBinding: Binding<Bool> {
        Binding(
            get: { model.overlayShowsSubmitControl },
            set: { newValue in
                model.overlayShowsSubmitControl = newValue
                OverlayAppearanceStore.showsSubmitControl = newValue
            }
        )
    }

    private var overlayShowsBorderLightBinding: Binding<Bool> {
        Binding(
            get: { model.overlayShowsBorderLight },
            set: { newValue in
                model.overlayShowsBorderLight = newValue
                OverlayAppearanceStore.showsBorderLight = newValue
            }
        )
    }

    private var overlaySizeBinding: Binding<OverlayAppearanceStore.Size> {
        Binding(
            get: { model.selectedOverlaySize },
            set: { newValue in
                model.selectedOverlaySize = newValue
                OverlayAppearanceStore.size = newValue
            }
        )
    }

    private var overlayWaveformStyleBinding: Binding<OverlayAppearanceStore.WaveformStyle> {
        Binding(
            get: { model.selectedWaveformStyle },
            set: { newValue in
                model.selectedWaveformStyle = newValue
                OverlayAppearanceStore.waveformStyle = newValue
            }
        )
    }

    private var overlayAnimationIntensityBinding: Binding<OverlayAppearanceStore.AnimationIntensity> {
        Binding(
            get: { model.overlayAnimationIntensity },
            set: { newValue in
                model.overlayAnimationIntensity = newValue
                OverlayAppearanceStore.animationIntensity = newValue
            }
        )
    }

    private var overlaySurfaceOpacityBinding: Binding<Double> {
        Binding(
            get: { model.overlaySurfaceOpacity },
            set: { newValue in
                model.overlaySurfaceOpacity = newValue
                OverlayAppearanceStore.surfaceOpacity = newValue
            }
        )
    }

    private var overlayWaveformNoiseFloorBinding: Binding<Double> {
        Binding(
            get: { model.overlayWaveformNoiseFloor },
            set: { newValue in
                model.overlayWaveformNoiseFloor = newValue
                OverlayAppearanceStore.waveformNoiseFloor = newValue
            }
        )
    }

    private var androidASRContextBinding: Binding<Bool> {
        Binding(
            get: { model.sendContextToAndroidASR },
            set: { newValue in
                model.sendContextToAndroidASR = newValue
                AndroidASRSettingsStore.sendContext = newValue
            }
        )
    }

    private var androidPersonalLexiconBinding: Binding<Bool> {
        Binding(
            get: { model.androidPersonalLexiconEnabled },
            set: { newValue in
                model.androidPersonalLexiconEnabled = newValue
                AndroidASRSettingsStore.personalLexiconEnabled = newValue
            }
        )
    }

    private var accountTab: some View {
        settingsPage {
            VStack(alignment: .leading, spacing: Self.settingsGroupSpacing) {
                settingsTitle(L10n.text(en: "Doubao", zh: "豆包"))

                settingsSection {
                    settingsListRow(
                        L10n.text(en: "Recognition", zh: "识别方式"),
                        help: L10n.text(
                            en: "Select one or more routes. Multiple routes run in parallel and use AI to merge their results. Chatterfly uses its speech service and can use your installed input method login.",
                            zh: "可选择一个或多个渠道。多选时会并行识别，并用 AI 合并结果。Chatterfly 可使用其语音服务和已安装输入法的登录态。"
                        )
                    ) {
                        ASRProviderSelectionMenu(
                            selection: model.selectedASRProviders,
                            loginStatuses: model.providerLoginStatuses,
                            onSelectionChanged: { selection in
                                model.selectedASRProviders = selection
                                onSelectASRProviders(selection)
                            }
                        )
                        .frame(width: 220, height: 22, alignment: .trailing)
                    }

                    if model.selectedASRProviders.usesAndroidASR {
                        settingsDivider()

                        settingsListRow(L10n.text(en: "Context", zh: "上下文")) {
                            Toggle("", isOn: androidASRContextBinding)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                        }

                        settingsDivider()

                        settingsListRow(
                            L10n.text(en: "Personal Lexicon", zh: "个人词库"),
                            help: L10n.text(
                                en: "Uploads these terms to Doubao and enables its personal lexicon for Android recognition. Uploaded terms may remain on the Doubao service after local removal; turn this off to stop using them.",
                                zh: "将词条上传到豆包，并在 Android 识别中启用个人词库。上传后的词条在本地删除后仍可能保留在豆包服务端；关闭此开关可停止使用。"
                            )
                        ) {
                            Toggle("", isOn: androidPersonalLexiconBinding)
                                .labelsHidden()
                                .toggleStyle(.switch)
                                .controlSize(.small)
                                .disabled(vocabularyPhrases.isEmpty)
                        }
                    }

                    settingsDivider()

                    settingsListRow(L10n.text(en: "Account", zh: "账号")) {
                        if model.selectedASRProviders == ASRProviderSelection(.android) {
                            Button(L10n.text(en: "Reset Android Login", zh: "重置 Android 登录信息")) {
                                resetAndroidCredentials()
                            }
                            .focusable(false)
                            .help(L10n.text(en: "Clear cached Android IME credentials. They will be recreated on the next recording.", zh: "清除缓存的 Android 输入法凭据，下次录音会重新创建。"))
                        } else if model.selectedASRProviders.requiresAICorrection {
                            HStack(spacing: 8) {
                                if model.loginStatus == .loggedIn {
                                    Button(L10n.text(en: "Refresh Missing", zh: "刷新缺失渠道"), action: onRepairLogin)
                                        .focusable(false)

                                    Button(L10n.text(en: "Log Out", zh: "退出登录")) {
                                        onLogout()
                                        model.loginStatus = .notLoggedIn
                                    }
                                    .focusable(false)
                                } else {
                                    Button(L10n.text(en: "Log In", zh: "登录"), action: onLogin)
                                        .focusable(false)
                                }

                                if model.selectedASRProviders.usesAndroidASR {
                                    Button(L10n.text(en: "Reset Android", zh: "重置 Android")) {
                                        resetAndroidCredentials()
                                    }
                                    .focusable(false)
                                    .help(L10n.text(en: "Clear cached Android IME credentials. They will be recreated on the next recording.", zh: "清除缓存的 Android 输入法凭据，下次录音会重新创建。"))
                                }
                            }
                        } else if model.selectedASRProviders == ASRProviderSelection(.bageshuo) {
                            HStack(spacing: 8) {
                                if model.loginStatus == .loggedIn {
                                    Button(L10n.text(en: "Refresh Bage Shuo", zh: "刷新叭哥说登录"), action: onRepairLogin)
                                        .focusable(false)

                                    Button(L10n.text(en: "Log Out", zh: "退出登录")) {
                                        onLogout()
                                        model.loginStatus = .notLoggedIn
                                    }
                                    .focusable(false)
                                } else {
                                    Button(L10n.text(en: "Log In", zh: "登录"), action: onLogin)
                                        .focusable(false)
                                }
                            }
                        } else if model.loginStatus == .loggedIn {
                            HStack(spacing: 8) {
                                Button(L10n.text(en: "Refresh Login", zh: "刷新登录"), action: onRepairLogin)
                                    .focusable(false)

                                Button(L10n.text(en: "Log Out", zh: "退出登录")) {
                                    onLogout()
                                    model.loginStatus = .notLoggedIn
                                }
                                .focusable(false)
                            }
                        } else {
                            Button(L10n.text(en: "Log In", zh: "登录"), action: onLogin)
                                .focusable(false)
                        }
                    }

                }
            }
        }
    }

    private func resetAndroidCredentials() {
        DoubaoAndroidCredentialStore.clear()
        presentSettingsToast(
            L10n.text(
                en: "Android credentials reset. They will be recreated on the next recording.",
                zh: "Android 凭据已重置，下次录音会重新生成。"
            ),
            kind: .success
        )
    }

    private func copyLoginDebugInfo() {
        onCopyLoginDebugInfo()
        presentSettingsToast(L10n.text(en: "Login debug info copied.", zh: "登录调试信息已复制。"), kind: .success)
    }

    private func copyLogPath() {
        onCopyLogPath()
        presentSettingsToast(L10n.text(en: "Log path copied.", zh: "日志路径已复制。"), kind: .success)
    }

    private var featuresTab: some View {
        settingsPage {
            VStack(alignment: .leading, spacing: Self.settingsGroupSpacing) {
                settingsTitle(L10n.text(en: "Output", zh: "输出"))

                settingsSection {
                    correctionListRow(L10n.text(en: "Punctuation", zh: "标点"), contentAlignment: .trailing) {
                        Picker("", selection: punctuationStyleBinding) {
                            ForEach(PunctuationStyle.allCases) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                        .labelsHidden()
                        .id(model.selectedLanguage)
                        .pickerStyle(.menu)
                        .frame(width: Self.correctionContentWidth, alignment: .trailing)
                    }

                    settingsDivider()

                    correctionListRow(
                        L10n.text(en: "Vocabulary", zh: "词库"),
                        help: L10n.text(
                            en: "Add words, names, or phrases Douvo should recognize and preserve. Click a term to edit misrecognition aliases, or enter 'Term <= alias1, alias2'.",
                            zh: "添加人名、术语或常用短语，帮助 Douvo 更稳定地识别和保留。点击词条可编辑常见误识别，或直接输入「词条 <= 误识别1, 误识别2」。"
                        ),
                        height: nil
                    ) {
                        vocabularyChipEditor
                    }

                    settingsDivider()

                    correctionListRow(
                        height: 48,
                        labelWidth: 148,
                        contentAlignment: .trailing,
                        label: {
                            aiRequiredLabel(
                                L10n.text(en: "Remove Filler Words", zh: "去水词"),
                                isEnabled: aiDependentFeaturesEnabled
                            )
                        }
                    ) {
                        Toggle("", isOn: removeFillerWordsBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(!aiDependentFeaturesEnabled)
                            .opacity(aiDependentFeaturesEnabled ? 1 : Self.disabledFeatureOpacity)
                    }

                    settingsDivider()

                    correctionListRow(
                        height: 48,
                        labelWidth: 148,
                        contentAlignment: .trailing,
                        label: {
                            aiRequiredLabel(
                                L10n.text(en: "Soften Emotion", zh: "弱化情绪"),
                                isEnabled: aiDependentFeaturesEnabled
                            )
                        }
                    ) {
                        Toggle("", isOn: softenEmotionalLanguageBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(!aiDependentFeaturesEnabled)
                            .opacity(aiDependentFeaturesEnabled ? 1 : Self.disabledFeatureOpacity)
                    }

                    settingsDivider()

                    correctionListRow(
                        height: 48,
                        labelWidth: 148,
                        contentAlignment: .trailing,
                        label: {
                            aiRequiredLabel(
                                L10n.text(en: "Output Style", zh: "输出风格"),
                                isEnabled: aiDependentFeaturesEnabled
                            )
                        }
                    ) {
                        Picker("", selection: outputStyleBinding) {
                            ForEach(LocalLLMOutputStyle.allCases) { style in
                                Text(style.displayName).tag(style)
                            }
                        }
                        .labelsHidden()
                        .id(model.selectedLanguage)
                        .pickerStyle(.menu)
                        .frame(width: Self.correctionRowContentWidth(labelWidth: 148), alignment: .trailing)
                        .disabled(!aiDependentFeaturesEnabled)
                        .opacity(aiDependentFeaturesEnabled ? 1 : Self.disabledFeatureOpacity)
                    }

                    if model.localOutputStyle == .custom {
                        settingsDivider()

                        correctionListRow(
                            height: nil,
                            labelWidth: 148,
                            label: {
                                aiRequiredLabel(
                                    L10n.text(en: "Custom", zh: "自定义"),
                                    isEnabled: aiDependentFeaturesEnabled
                                )
                            }
                        ) {
                            promptTextEditor(
                                text: customOutputStyleInstructionBinding,
                                height: $customOutputStyleEditorHeight,
                                placeholder: L10n.text(en: "Describe how AI should rewrite, translate, or format the transcript.", zh: "描述 AI 应如何改写、翻译或格式化转写文本。")
                            )
                            .disabled(!aiDependentFeaturesEnabled)
                            .opacity(aiDependentFeaturesEnabled ? 1 : Self.disabledFeatureOpacity)
                        }
                    } else {
                        settingsDivider()

                        correctionListRow(
                            height: 48,
                            labelWidth: 148,
                            contentAlignment: .trailing,
                            label: {
                                aiRequiredLabel(
                                    L10n.text(en: "Style Strength", zh: "风格强度"),
                                    isEnabled: aiDependentFeaturesEnabled
                                )
                            }
                        ) {
                            Picker("", selection: outputStyleStrengthBinding) {
                                ForEach(LocalLLMOutputStyleStrength.allCases) { strength in
                                    Text(strength.displayName).tag(strength)
                                }
                            }
                            .labelsHidden()
                            .id(model.selectedLanguage)
                            .pickerStyle(.segmented)
                            .frame(width: 168, alignment: .trailing)
                            .disabled(!aiDependentFeaturesEnabled || model.localOutputStyle == .original)
                            .opacity(aiDependentFeaturesEnabled ? 1 : Self.disabledFeatureOpacity)
                        }
                    }
                }

                settingsTitle(
                    L10n.text(en: "Context", zh: "上下文"),
                    help: L10n.text(
                        en: "Used for Android recognition and AI correction.",
                        zh: "用于 Android 识别和 AI 矫正。"
                    )
                )

                settingsSection {
                    correctionListRow(
                        L10n.text(en: "Current Time", zh: "当前时间"),
                        contentAlignment: .trailing
                    ) {
                        Toggle("", isOn: includeCurrentTimeContextBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    settingsDivider()

                    correctionListRow(
                        L10n.text(en: "Frontmost App", zh: "前台应用"),
                        contentAlignment: .trailing
                    ) {
                        Toggle("", isOn: includeFrontmostAppContextBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }

                    settingsDivider()

                    correctionListRow(
                        L10n.text(en: "Window Title", zh: "窗口标题"),
                        labelWidth: 120,
                        contentAlignment: .trailing
                    ) {
                        Toggle("", isOn: includeWindowTitleContextBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(!model.includeFrontmostAppContext)
                    }

                    settingsDivider()

                    correctionListRow(
                        L10n.text(en: "Recent Dictation", zh: "最近口述"),
                        labelWidth: 120,
                        contentAlignment: .trailing
                    ) {
                        Toggle("", isOn: includeRecentDictationContextBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                settingsTitle(L10n.text(en: "Insertion", zh: "插入"))

                settingsSection {
                    correctionListRow(
                        L10n.text(en: "Input Check", zh: "输入框检查"),
                        labelWidth: 160,
                        contentAlignment: .trailing
                    ) {
                        Toggle("", isOn: checksFocusedTextInputBeforeRecordingBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .help(L10n.text(en: "Check whether the focused element can accept text before recording starts.", zh: "录音开始前检查当前焦点是否可输入文字。"))
                    }

                    settingsDivider()

                    correctionListRow(
                        L10n.text(en: "Copy on Failure", zh: "失败时复制"),
                        labelWidth: 160,
                        contentAlignment: .trailing
                    ) {
                        Toggle("", isOn: copyResultWhenInsertionFailsBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                settingsTitle(L10n.text(en: "Editing", zh: "编辑"))

                settingsSection {
                    correctionListRow(
                        height: 48,
                        labelWidth: 160,
                        contentAlignment: .trailing,
                        label: {
                            aiRequiredLabel(
                                L10n.text(en: "Selection Editing", zh: "选区编辑"),
                                isEnabled: aiDependentFeaturesEnabled,
                                help: L10n.text(
                                    en: "When text is selected, your speech becomes an edit instruction for that selection.",
                                    zh: "存在选中文本时，把语音当作对选区的编辑指令。"
                                )
                            )
                        }
                    ) {
                        Toggle("", isOn: selectionEditingEnabledBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(!aiDependentFeaturesEnabled)
                            .opacity(aiDependentFeaturesEnabled ? 1 : Self.disabledFeatureOpacity)
                            .help(L10n.text(en: "When selected text exists, use speech as an edit instruction instead of replacing the selection.", zh: "存在选中文本时，将语音作为编辑指令，而不是直接替换选区。"))
                    }
                }

                settingsTitle(L10n.text(en: "Translation", zh: "翻译"))

                settingsSection {
                    correctionListRow(
                        height: 48,
                        labelWidth: 160,
                        contentAlignment: .trailing,
                        label: {
                            aiRequiredLabel(
                                L10n.text(en: "Shortcut", zh: "快捷键"),
                                isEnabled: aiDependentFeaturesEnabled
                            )
                        }
                    ) {
                        shortcutButtons(
                            slot: .translation,
                            name: model.translationShortcutName,
                            resetHelp: L10n.text(en: "Clear translation key", zh: "清除翻译按键"),
                            clearHelp: L10n.text(en: "Clear translation key", zh: "清除翻译按键"),
                            onReset: {
                                model.capturingShortcut = nil
                                model.shortcutErrorMessage = nil
                                onResetTranslation()
                                model.translationShortcut = nil
                                model.translationShortcutName = L10n.text(en: "Not Set", zh: "未设置")
                                onEndCapture()
                            },
                            onClear: {
                                model.capturingShortcut = nil
                                model.shortcutErrorMessage = nil
                                onClearTranslation()
                                model.translationShortcut = nil
                                model.translationShortcutName = L10n.text(en: "Not Set", zh: "未设置")
                                onEndCapture()
                            }
                        )
                    }

                    Text(L10n.text(
                        en: "Press during recording to switch to translation mode.",
                        zh: "录音过程中按下以切换为翻译模式。"
                    ))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.9)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.horizontal, 14)
                    .padding(.top, -4)
                    .padding(.bottom, 10)

                    settingsDivider()

                    correctionListRow(
                        height: 48,
                        labelWidth: 160,
                        contentAlignment: .trailing,
                        label: {
                            aiRequiredLabel(
                                L10n.text(en: "Target Language", zh: "目标语言"),
                                isEnabled: aiDependentFeaturesEnabled
                            )
                        }
                    ) {
                        languageMenuPicker(
                            selection: translationTargetLanguageBinding,
                            options: TranslationTargetLanguage.allCases,
                            width: Self.correctionRowContentWidth(labelWidth: 160)
                        )
                        .disabled(!aiDependentFeaturesEnabled)
                        .opacity(aiDependentFeaturesEnabled ? 1 : Self.disabledFeatureOpacity)
                    }
                }
            }
        }
    }

    private var aiTab: some View {
        settingsPage {
            VStack(alignment: .leading, spacing: Self.settingsGroupSpacing) {
                settingsTitle(L10n.text(en: "Status", zh: "状态"))

                settingsSection {
                    correctionListRow(
                        L10n.text(en: "Enable", zh: "启用"),
                        contentAlignment: .trailing
                    ) {
                        Toggle("", isOn: localPostProcessingBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .disabled(!model.canEnablePostProcessing)
                    }
                }

                settingsTitle(L10n.text(en: "Model", zh: "模型"))

                settingsSection {
                    correctionListRow(
                        L10n.text(en: "Run Mode", zh: "运行方式"),
                        help: L10n.text(
                            en: "Local runs a model on this Mac.\nRemote sends text to the provider you configure.",
                            zh: "本地：在这台 Mac 上运行模型。\n远端：把文本发送到你配置的服务商。"
                        ),
                        contentAlignment: .trailing
                    ) {
                        Picker("", selection: correctionBackendBinding) {
                            ForEach(CorrectionBackend.allCases) { backend in
                                Text(backend.displayName).tag(backend)
                            }
                        }
                        .labelsHidden()
                        .id(model.selectedLanguage)
                        .pickerStyle(.segmented)
                        .frame(width: 168, alignment: .trailing)
                    }

                    settingsDivider()

                    if model.correctionBackend == .local {
                        if model.isPanelVisible {
                            LocalModelListSectionView(
                                model: model,
                                localLLMDownloadManager: localLLMDownloadManager,
                                deletingLocalModels: deletingLocalModels,
                                validatingLocalModels: validatingLocalModels,
                                isAddingLocalModel: isAddingLocalModel,
                                onAddFolder: addLocalModelFolder,
                                onSelectModel: selectLocalModel,
                                onDeleteModel: deleteLocalModel,
                                onRemoveModel: removeLocalModel,
                                onValidateModel: validateLocalModel,
                                onDismissToast: dismissSettingsToast,
                                onPresentToast: presentSettingsToast
                            )
                        }
                    } else {
                        remoteModelSettings
                    }
                }

                settingsTitle(L10n.text(en: "Advanced", zh: "高级"))

                settingsSection {
                    correctionListRow(
                        height: nil,
                        label: {
                            correctionRowLabel(
                                L10n.text(en: "User Identity", zh: "用户身份"),
                                help: L10n.text(
                                    en: "Long-term context about you, your domain, terminology, or writing preferences.",
                                    zh: "长期使用的个人背景、领域、术语偏好或写作习惯。"
                                ),
                                helpLink: Self.advancedPromptDocumentationLink(anchor: "user-identity")
                            )
                        }
                    ) {
                        promptTextEditor(
                            text: localUserIdentityBinding,
                            height: $userIdentityEditorHeight,
                            placeholder: L10n.text(en: "Describe your role, domain, terminology preferences, or writing context.", zh: "描述你的身份、领域、术语偏好或写作场景。")
                        )
                    }

                    settingsDivider()

                    correctionListRow(
                        height: nil,
                        label: {
                            correctionRowLabel(
                                L10n.text(en: "Extra Rules", zh: "补充规则"),
                                help: L10n.text(
                                    en: "Adds a small rule block after the built-in system prompt without replacing it.",
                                    zh: "在内置系统提示词后追加一小段规则，不会替换内置提示词。"
                                ),
                                helpLink: Self.advancedPromptDocumentationLink(anchor: "extra-rules")
                            )
                        }
                    ) {
                        promptTextEditor(
                            text: localIncrementalSystemPromptBinding,
                            height: $incrementalSystemPromptEditorHeight,
                            placeholder: L10n.text(en: "Append rules to the system prompt", zh: "追加系统提示词片段")
                        )
                    }

                    settingsDivider()

                    correctionListRow(
                        height: nil,
                        labelWidth: 120,
                        label: {
                            correctionRowLabel(
                                L10n.text(en: "System Prompt", zh: "系统提示词"),
                                help: L10n.text(
                                    en: "Advanced override for the full AI behavior instructions. Leave blank to use Douvo's built-in prompt.",
                                    zh: "高级设置：覆盖完整 AI 行为指令。留空则使用 Douvo 内置提示词。"
                                ),
                                helpLink: Self.advancedPromptDocumentationLink(anchor: "system-prompt")
                            )
                        }
                    ) {
                        promptTextEditor(
                            text: localSystemPromptBinding,
                            height: $systemPromptEditorHeight,
                            width: Self.correctionRowContentWidth(labelWidth: 120),
                            placeholder: L10n.text(en: "Use the built-in system prompt", zh: "使用内置系统提示词")
                        )
                    }

                    settingsDivider()

                    correctionListRow(
                        height: nil,
                        labelWidth: 120,
                        label: {
                            correctionRowLabel(
                                L10n.text(en: "User Message", zh: "用户消息"),
                                help: L10n.text(
                                    en: "Wraps the recognized text before sending it to AI.",
                                    zh: "发送给 AI 前，用来包装识别文本。"
                                ),
                                helpLink: Self.advancedPromptDocumentationLink(anchor: "user-message-template")
                            )
                        }
                    ) {
                        promptTextEditor(
                            text: localUserPromptTemplateBinding,
                            height: $userMessageEditorHeight,
                            width: Self.correctionRowContentWidth(labelWidth: 120),
                            placeholder: L10n.text(en: "Use the built-in user message", zh: "使用内置用户消息")
                        )
                    }
                }
            }
        }
        .onAppear {
            model.refreshLocalModelStatus()
        }
    }

    private func selectLocalModel(_ localModel: LocalLLMModel) {
        if let validatingModel = validatingLocalModels.first, validatingModel != localModel {
            presentSettingsToast(
                L10n.text(
                    en: "Finish validating \(validatingModel.displayName) before switching models.",
                    zh: "请等待 \(validatingModel.displayName) 验证完成后，再切换模型。"
                ),
                kind: .info
            )
            return
        }

        model.selectedLocalLLMModel = localModel
        LocalLLMSettingsStore.selectedModel = localModel
        model.refreshLocalModelStatus()
        dismissSettingsToast()
        Task {
            await LocalLLMPostProcessor.shared.retainOnly(localModel, reason: "settings_select")
        }
        prewarmLocalModelIfNeeded(localModel, reason: "select")
    }

    private var remoteModelSettings: some View {
        VStack(alignment: .leading, spacing: 0) {
            remoteModelList

            if editingRemoteModelProfile != nil {
                settingsDivider()
                remoteModelEditor
            }
        }
    }

    private var remoteModelEditor: some View {
        VStack(alignment: .leading, spacing: 0) {
            correctionListRow(L10n.text(en: "Name", zh: "名称")) {
                TextField(L10n.text(en: "Remote model", zh: "远端模型"), text: remoteLLMProfileNameBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .frame(width: Self.correctionContentWidth)
            }

            settingsDivider()

            correctionListRow(
                L10n.text(en: "Provider", zh: "服务商"),
                help: L10n.text(
                    en: "Choose a preset provider.\nUse Custom if your endpoint is OpenAI-compatible.",
                    zh: "选择预设服务商。\n如果你的接口兼容 OpenAI 格式，可以选自定义。"
                ),
                contentAlignment: .trailing
            ) {
                Picker("", selection: remoteLLMProviderBinding) {
                    ForEach(RemoteLLMProvider.allCases) { provider in
                        Text(provider.displayName).tag(provider)
                    }
                }
                .labelsHidden()
                .id(model.selectedLanguage)
                .pickerStyle(.menu)
                .frame(width: Self.correctionContentWidth, alignment: .trailing)
            }

            settingsDivider()

            correctionListRow(
                L10n.text(en: "API URL", zh: "接口地址"),
                help: L10n.text(
                    en: "The base endpoint for chat completions, usually ending in /v1.",
                    zh: "聊天补全接口的基础地址，通常以 /v1 结尾。"
                )
            ) {
                TextField("https://api.example.com/v1", text: remoteLLMBaseURLBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .frame(width: Self.correctionContentWidth)
            }

            settingsDivider()

            correctionListRow(
                L10n.text(en: "Model ID", zh: "模型 ID"),
                help: L10n.text(
                    en: "The provider's model identifier, such as gpt-4o or deepseek-chat.",
                    zh: "服务商提供的模型标识，例如 gpt-4o 或 deepseek-chat。"
                )
            ) {
                TextField("model-id", text: remoteLLMModelBinding)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
                    .frame(width: Self.correctionContentWidth)
            }

            settingsDivider()

            correctionListRow(
                L10n.text(en: "API Key", zh: "API 密钥"),
                help: L10n.text(
                    en: "Stored in Keychain.\nPaste a new key only when adding or replacing it.",
                    zh: "会保存在钥匙串中。\n只有添加或替换密钥时才需要粘贴。"
                )
            ) {
                SecureCredentialField(text: remoteLLMAPIKeyBinding, placeholder: L10n.text(en: "Paste key to replace saved key", zh: "粘贴新 key 以替换已保存的 key"))
                    .frame(width: Self.correctionContentWidth)
            }

            settingsDivider()

            remoteModelEditorFooter
        }
        .background(Color.primary.opacity(0.025), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    private var remoteModelEditorFooter: some View {
        HStack(spacing: 8) {
            Spacer()

            Button(action: cancelRemoteModelEditing) {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(L10n.text(en: "Cancel", zh: "取消"))

            Button(action: saveRemoteModelProfile) {
                Image(systemName: isAddingRemoteModelProfile ? "plus" : "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(!canSaveEditingRemoteModelProfile)
            .help(isAddingRemoteModelProfile ? L10n.text(en: "Add remote model", zh: "添加远端模型") : L10n.text(en: "Save remote model", zh: "保存远端模型"))
        }
        .padding(.horizontal, 14)
        .frame(height: 44)
    }

    private var remoteModelList: some View {
        let profiles = model.remoteLLMProfiles
        return VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L10n.text(en: "Models", zh: "模型"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                Button {
                    addRemoteModelProfile()
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .disabled(editingRemoteModelProfile != nil)
                .help(L10n.text(en: "Add a remote model", zh: "添加远端模型"))
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 2)

            VStack(spacing: 0) {
                if profiles.isEmpty, editingRemoteModelProfile == nil {
                    Text(L10n.text(en: "No Models", zh: "没有模型"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 14)
                        .frame(height: 42)
                } else {
                    ForEach(profiles) { profile in
                        remoteModelRow(profile)
                        if profile.id != profiles.last?.id {
                            Rectangle()
                                .fill(Color.primary.opacity(0.06))
                                .frame(height: 1)
                                .padding(.leading, 40)
                                .padding(.trailing, 10)
                        }
                    }
                }
            }
        }
    }

    private func remoteModelRow(_ profile: RemoteLLMModelProfile) -> some View {
        let isSelected = model.selectedRemoteLLMProfile?.id == profile.id

        return HStack(spacing: 8) {
            Button {
                selectRemoteModelProfile(profile)
            } label: {
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(isSelected ? .accentColor : .secondary)
                    .frame(width: 22, height: 22)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(L10n.text(en: "Use \(profile.displayName) for final processing", zh: "使用 \(profile.displayName) 进行最终处理"))

            VStack(alignment: .leading, spacing: 2) {
                Text(profile.displayName)
                    .font(.system(size: 13))
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .help(profile.displayName)

                Text(remoteModelDetailText(profile))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 2) {
                if validatingRemoteModelIDs.contains(profile.id) {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 28, height: 28)
                } else {
                    Button {
                        validateRemoteLLMConfiguration(for: profile)
                    } label: {
                        Image(systemName: "speedometer")
                            .font(.system(size: 13, weight: .medium))
                            .foregroundColor(profile.hasModelConfiguration ? .secondary : .secondary.opacity(0.45))
                            .frame(width: 28, height: 28)
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .disabled(validatingRemoteModelIDs.contains(profile.id) || !profile.hasModelConfiguration)
                    .help(L10n.text(en: "Validate \(profile.displayName)", zh: "验证 \(profile.displayName)"))
                }

                Button {
                    editRemoteModelProfile(profile)
                } label: {
                    Image(systemName: "pencil")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(L10n.text(en: "Edit \(profile.displayName)", zh: "编辑 \(profile.displayName)"))

                Button {
                    removeRemoteModelProfile(profile)
                } label: {
                    Image(systemName: "xmark.circle")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(.secondary)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help(L10n.text(en: "Remove \(profile.displayName) from the model list", zh: "从模型列表中移除 \(profile.displayName)"))
            }
            .frame(width: 88, alignment: .trailing)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private var localPostProcessingBinding: Binding<Bool> {
        Binding(
            get: {
                model.localPostProcessingEnabled && model.canEnablePostProcessing
            },
            set: { newValue in
                let enabled = newValue && model.canEnablePostProcessing
                model.localPostProcessingEnabled = enabled
                CorrectionSettingsStore.postProcessingEnabled = enabled
                if enabled {
                    prewarmLocalModelIfNeeded(model.selectedLocalLLMModel, reason: "enable")
                } else {
                    Task {
                        await LocalLLMPostProcessor.shared.releaseAll(reason: "settings_disable")
                    }
                }
            }
        )
    }

    private var correctionBackendBinding: Binding<CorrectionBackend> {
        Binding(
            get: {
                model.correctionBackend
            },
            set: { newValue in
                model.correctionBackend = newValue
                CorrectionSettingsStore.backend = newValue
                if model.localPostProcessingEnabled, !model.canEnablePostProcessing {
                    model.localPostProcessingEnabled = false
                    CorrectionSettingsStore.postProcessingEnabled = false
                }
                if newValue == .local, model.localPostProcessingEnabled {
                    prewarmLocalModelIfNeeded(model.selectedLocalLLMModel, reason: "backend")
                } else if newValue == .remote {
                    Task {
                        await LocalLLMPostProcessor.shared.releaseAll(reason: "settings_remote_backend")
                    }
                }
            }
        )
    }

    private var remoteLLMProviderBinding: Binding<RemoteLLMProvider> {
        Binding(
            get: {
                editingRemoteModelProfile?.provider ?? .custom
            },
            set: { newValue in
                var profile = editingRemoteModelProfile ?? RemoteLLMModelProfile.custom()
                profile.provider = newValue
                if newValue != .custom {
                    profile.displayName = newValue.displayName
                    profile.baseURL = newValue.defaultBaseURL
                    profile.model = newValue.defaultModel
                }
                editingRemoteModelProfile = profile
            }
        )
    }

    private var remoteLLMProfileNameBinding: Binding<String> {
        Binding(
            get: {
                editingRemoteModelProfile?.displayName ?? ""
            },
            set: { newValue in
                var profile = editingRemoteModelProfile ?? RemoteLLMModelProfile.custom()
                profile.displayName = newValue
                editingRemoteModelProfile = profile
            }
        )
    }

    private var remoteLLMBaseURLBinding: Binding<String> {
        Binding(
            get: {
                editingRemoteModelProfile?.baseURL ?? ""
            },
            set: { newValue in
                var profile = editingRemoteModelProfile ?? RemoteLLMModelProfile.custom()
                profile.baseURL = newValue
                editingRemoteModelProfile = profile
            }
        )
    }

    private var remoteLLMModelBinding: Binding<String> {
        Binding(
            get: {
                editingRemoteModelProfile?.model ?? ""
            },
            set: { newValue in
                var profile = editingRemoteModelProfile ?? RemoteLLMModelProfile.custom()
                profile.model = newValue
                editingRemoteModelProfile = profile
            }
        )
    }

    private var remoteLLMAPIKeyBinding: Binding<String> {
        Binding(
            get: {
                model.remoteLLMAPIKey
            },
            set: { newValue in
                model.remoteLLMAPIKey = newValue
            }
        )
    }

    private var canSaveEditingRemoteModelProfile: Bool {
        guard let profile = editingRemoteModelProfile else { return false }
        return profile.hasModelConfiguration
    }

    private func validateRemoteLLMConfiguration(for profile: RemoteLLMModelProfile) {
        guard !validatingRemoteModelIDs.contains(profile.id) else { return }
        validatingRemoteModelIDs.insert(profile.id)
        dismissSettingsToast()
        let configuration = remoteLLMConfiguration(for: profile)
        let startedAt = ProcessInfo.processInfo.systemUptime

        Task {
            do {
                _ = try await RemoteLLMPostProcessor.shared.validate(
                    configuration: configuration
                )
                await MainActor.run {
                    validatingRemoteModelIDs.remove(profile.id)
                    presentSettingsToast(
                        L10n.text(en: "Remote model validated in \(Self.milliseconds(since: startedAt)) ms.", zh: "远端模型验证通过，耗时 \(Self.milliseconds(since: startedAt)) ms。"),
                        kind: .success
                    )
                }
            } catch {
                await MainActor.run {
                    validatingRemoteModelIDs.remove(profile.id)
                    presentSettingsToast(L10n.text(en: "Remote validation failed: \(error.localizedDescription)", zh: "远端验证失败：\(error.localizedDescription)"), kind: .error)
                }
            }
        }
    }

    private func remoteLLMConfiguration(for profile: RemoteLLMModelProfile) -> RemoteLLMConfiguration {
        RemoteLLMConfiguration(
            provider: profile.provider,
            baseURL: profile.baseURL,
            apiKey: RemoteLLMCredentialStore.shared.apiKey(profile: profile) ?? "",
            model: profile.model,
            timeoutSeconds: RemoteLLMSettingsStore.timeoutSeconds,
            temperature: RemoteLLMSettingsStore.temperature,
            reasoningMode: .disabled
        )
    }

    private func selectRemoteModelProfile(_ profile: RemoteLLMModelProfile) {
        model.selectedRemoteLLMProfile = profile
        RemoteLLMSettingsStore.selectedProfile = profile
        model.remoteLLMAPIKey = ""
        dismissSettingsToast()
    }

    private func addRemoteModelProfile() {
        editingRemoteModelProfile = RemoteLLMModelProfile.custom()
        isAddingRemoteModelProfile = true
        model.remoteLLMAPIKey = ""
        dismissSettingsToast()
    }

    private func editRemoteModelProfile(_ profile: RemoteLLMModelProfile) {
        editingRemoteModelProfile = profile
        isAddingRemoteModelProfile = false
        model.remoteLLMAPIKey = ""
        dismissSettingsToast()
    }

    private func cancelRemoteModelEditing() {
        editingRemoteModelProfile = nil
        isAddingRemoteModelProfile = false
        model.remoteLLMAPIKey = ""
        dismissSettingsToast()
    }

    private func saveRemoteModelProfile() {
        guard var profile = editingRemoteModelProfile else { return }
        let trimmedName = profile.displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.displayName = trimmedName.isEmpty ? remoteModelFallbackName(profile) : trimmedName
        guard profile.hasModelConfiguration else { return }

        do {
            let trimmedKey = model.remoteLLMAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedKey.isEmpty {
                try RemoteLLMCredentialStore.shared.setAPIKey(trimmedKey, profile: profile)
            }
            RemoteLLMSettingsStore.selectedProfile = profile
            model.selectedRemoteLLMProfile = profile
            refreshRemoteModelProfiles()
            editingRemoteModelProfile = nil
            let wasAdding = isAddingRemoteModelProfile
            isAddingRemoteModelProfile = false
            model.remoteLLMAPIKey = ""
            presentSettingsToast(wasAdding ? L10n.text(en: "Remote model added.", zh: "远端模型已添加。") : L10n.text(en: "Remote model saved.", zh: "远端模型已保存。"), kind: .success)
        } catch {
            presentSettingsToast(L10n.text(en: "Saving remote API key failed: \(error.localizedDescription)", zh: "保存远端 API key 失败：\(error.localizedDescription)"), kind: .error)
        }
    }

    private func removeRemoteModelProfile(_ profile: RemoteLLMModelProfile) {
        RemoteLLMSettingsStore.removeProfile(profile)
        model.selectedRemoteLLMProfile = RemoteLLMSettingsStore.selectedProfile
        refreshRemoteModelProfiles()
        if editingRemoteModelProfile?.id == profile.id {
            editingRemoteModelProfile = nil
            isAddingRemoteModelProfile = false
        }
        model.remoteLLMAPIKey = ""
        presentSettingsToast(L10n.text(en: "Removed remote model from the list.", zh: "已从列表移除远端模型。"), kind: .info)
        if model.localPostProcessingEnabled, !model.canEnablePostProcessing {
            model.localPostProcessingEnabled = false
            CorrectionSettingsStore.postProcessingEnabled = false
        }
    }

    private func remoteModelFallbackName(_ profile: RemoteLLMModelProfile) -> String {
        let trimmedModel = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedModel.isEmpty {
            return trimmedModel
        }
        return profile.provider.displayName
    }

    private func refreshRemoteModelProfiles() {
        model.remoteLLMProfiles = RemoteLLMSettingsStore.profiles
    }

    private func remoteModelDetailText(_ profile: RemoteLLMModelProfile) -> String {
        let trimmedModel = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty else {
            return profile.provider.displayName
        }
        return "\(profile.provider.displayName) · \(trimmedModel)"
    }

    private var punctuationStyleBinding: Binding<PunctuationStyle> {
        Binding(
            get: {
                model.localPunctuationStyle
            },
            set: { newValue in
                model.localPunctuationStyle = newValue
                LocalLLMSettingsStore.punctuationStyle = newValue
            }
        )
    }

    private var removeFillerWordsBinding: Binding<Bool> {
        Binding(
            get: {
                model.localRemoveFillerWords
            },
            set: { newValue in
                model.localRemoveFillerWords = newValue
                LocalLLMSettingsStore.removeFillerWords = newValue
            }
        )
    }

    private var softenEmotionalLanguageBinding: Binding<Bool> {
        Binding(
            get: {
                model.localSoftenEmotionalLanguage
            },
            set: { newValue in
                model.localSoftenEmotionalLanguage = newValue
                LocalLLMSettingsStore.softenEmotionalLanguage = newValue
            }
        )
    }

    private var outputStyleBinding: Binding<LocalLLMOutputStyle> {
        Binding(
            get: {
                model.localOutputStyle
            },
            set: { newValue in
                model.localOutputStyle = newValue
                LocalLLMSettingsStore.outputStyle = newValue
            }
        )
    }

    private var outputStyleStrengthBinding: Binding<LocalLLMOutputStyleStrength> {
        Binding(
            get: {
                model.localOutputStyleStrength
            },
            set: { newValue in
                model.localOutputStyleStrength = newValue
                LocalLLMSettingsStore.outputStyleStrength = newValue
            }
        )
    }

    private var customOutputStyleInstructionBinding: Binding<String> {
        Binding(
            get: {
                model.localCustomOutputStyleInstruction
            },
            set: { newValue in
                model.localCustomOutputStyleInstruction = newValue
                model.schedulePromptWrite(key: "customOutputStyleInstruction") {
                    LocalLLMSettingsStore.customOutputStyleInstruction = newValue
                }
            }
        )
    }

    private var includeCurrentTimeContextBinding: Binding<Bool> {
        Binding(
            get: {
                model.includeCurrentTimeContext
            },
            set: { newValue in
                model.includeCurrentTimeContext = newValue
                LocalLLMSettingsStore.includeCurrentTimeContext = newValue
            }
        )
    }

    private var includeFrontmostAppContextBinding: Binding<Bool> {
        Binding(
            get: {
                model.includeFrontmostAppContext
            },
            set: { newValue in
                model.includeFrontmostAppContext = newValue
                LocalLLMSettingsStore.includeFrontmostAppContext = newValue
                if !newValue, model.includeWindowTitleContext {
                    model.includeWindowTitleContext = false
                    LocalLLMSettingsStore.includeWindowTitleContext = false
                }
            }
        )
    }

    private var includeWindowTitleContextBinding: Binding<Bool> {
        Binding(
            get: {
                model.includeWindowTitleContext
            },
            set: { newValue in
                let enabled = newValue && model.includeFrontmostAppContext
                model.includeWindowTitleContext = enabled
                LocalLLMSettingsStore.includeWindowTitleContext = enabled
            }
        )
    }

    private var includeRecentDictationContextBinding: Binding<Bool> {
        Binding(
            get: {
                model.includeRecentDictationContext
            },
            set: { newValue in
                model.includeRecentDictationContext = newValue
                LocalLLMSettingsStore.includeRecentDictationContext = newValue
            }
        )
    }

    private var selectionEditingEnabledBinding: Binding<Bool> {
        Binding(
            get: {
                model.selectionEditingEnabled
            },
            set: { newValue in
                model.selectionEditingEnabled = newValue
                LocalLLMSettingsStore.selectionEditingEnabled = newValue
            }
        )
    }

    private var translationTargetLanguageBinding: Binding<TranslationTargetLanguage> {
        Binding(
            get: {
                model.translationTargetLanguage
            },
            set: { newValue in
                model.translationTargetLanguage = newValue
                LocalLLMSettingsStore.translationTargetLanguage = newValue
            }
        )
    }

    private var vocabularyChipEditor: some View {
        VStack(alignment: .leading, spacing: 8) {
            FlowLayout(spacing: 6, rowSpacing: 6) {
                ForEach(model.vocabularyEntries) { entry in
                    VocabularyChip(
                        title: entry.term,
                        aliases: entry.aliases,
                        isAutoLearned: entry.source == .autoLearned,
                        onEdit: {
                            editingVocabularyTermDraft = entry.term
                            editingVocabularyAliasesDraft = entry.aliases.joined(separator: ", ")
                            editingVocabularyEntry = entry
                        },
                        onRemove: {
                            removeVocabularyEntry(entry)
                        }
                    )
                    .popover(
                        isPresented: Binding(
                            get: { editingVocabularyEntry?.id == entry.id },
                            set: { isPresented in
                                if !isPresented, editingVocabularyEntry?.id == entry.id {
                                    editingVocabularyEntry = nil
                                }
                            }
                        ),
                        arrowEdge: .bottom
                    ) {
                        vocabularyEntryEditorPopover(for: entry)
                    }
                }

                TextField(L10n.text(en: "Add term", zh: "添加词条"), text: $vocabularyDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                    .foregroundColor(.primary)
                    .frame(width: 112, height: 24)
                    .padding(.horizontal, 8)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                    )
                    .focused($isVocabularyFieldFocused)
                    .onSubmit {
                        commitVocabularyDraft()
                    }
                    .onChange(of: isVocabularyFieldFocused) { _, isFocused in
                        if !isFocused {
                            commitVocabularyDraft()
                        }
                    }
            }
            .frame(width: Self.correctionContentWidth, alignment: .leading)

            Text(
                model.bageshuoVocabularyWordCount > 0
                    ? L10n.text(
                        en: "Bage Shuo terms synced: \(model.bageshuoVocabularyWordCount)",
                        zh: "已同步叭哥说词条：\(model.bageshuoVocabularyWordCount)"
                    )
                    : L10n.text(
                        en: "No Bage Shuo terms synced",
                        zh: "尚未同步叭哥说词条"
                    )
            )
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .frame(width: Self.correctionContentWidth, alignment: .leading)

            if !model.autoVocabularySnapshot.suggestions.isEmpty {
                Button {
                    selectedTab = .diagnose
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles")
                            .font(.system(size: 10, weight: .semibold))
                        Text(
                            L10n.text(
                                en: "\(model.autoVocabularySnapshot.suggestions.count) learned term suggestions ready — Review in Diagnose",
                                zh: "发现 \(model.autoVocabularySnapshot.suggestions.count) 个待确认词条 — 前往诊断页审核"
                            )
                        )
                        .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundColor(.accentColor)
                }
                .buttonStyle(.plain)
                .focusable(false)
            }
        }
    }

    private func vocabularyEntryEditorPopover(for entry: VocabularyEntry) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text(en: "Edit Vocabulary Term", zh: "编辑词条"))
                .font(.system(size: 12, weight: .semibold))

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text(en: "Term", zh: "标准词条"))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField(L10n.text(en: "Term", zh: "标准词条"), text: $editingVocabularyTermDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text(en: "Common Misrecognitions (comma-separated)", zh: "常见误识别（逗号分隔）"))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField(
                    L10n.text(en: "e.g. cloud code, 克劳德", zh: "例如：cloud code, 克劳德"),
                    text: $editingVocabularyAliasesDraft
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.text(en: "Cancel", zh: "取消")) {
                    editingVocabularyEntry = nil
                }
                .focusable(false)

                Button(L10n.text(en: "Save", zh: "保存")) {
                    let parsedAliases = Self.parseAliasDraft(editingVocabularyAliasesDraft)
                    let updated = VocabularyStore.update(
                        originalTerm: entry.term,
                        term: editingVocabularyTermDraft,
                        aliases: parsedAliases
                    )
                    applyUpdatedVocabularyEntries(updated)
                    editingVocabularyEntry = nil
                }
                .keyboardShortcut(.defaultAction)
                .focusable(false)
                .disabled(editingVocabularyTermDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 260)
    }

    private var vocabularyPhrases: [String] {
        model.vocabularyEntries.map(\.term)
    }

    private func commitVocabularyDraft() {
        let parsed = VocabularyStore.parseEntries(from: vocabularyDraft, defaultSource: .manual)
        guard !parsed.isEmpty else {
            vocabularyDraft = ""
            return
        }

        var updated = model.vocabularyEntries
        for entry in parsed {
            updated = VocabularyStore.upsert(
                term: entry.term,
                aliases: entry.aliases,
                source: .manual
            )
        }

        applyUpdatedVocabularyEntries(updated)
        vocabularyDraft = ""
    }

    private func removeVocabularyEntry(_ entry: VocabularyEntry) {
        let updated = VocabularyStore.remove(term: entry.term)
        applyUpdatedVocabularyEntries(updated)
    }

    private func applyUpdatedVocabularyEntries(_ entries: [VocabularyEntry]) {
        model.vocabularyEntries = entries
        model.localVocabulary = LocalLLMSettingsStore.vocabulary
        onBageshuoVocabularyChanged()
    }

    private static func parseAliasDraft(_ raw: String) -> [String] {
        let separators = CharacterSet.newlines.union(CharacterSet(charactersIn: ",，、;；"))
        return raw
            .components(separatedBy: separators)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    private var localSystemPromptBinding: Binding<String> {
        Binding(
            get: {
                model.localSystemPrompt
            },
            set: { newValue in
                model.localSystemPrompt = newValue
                model.schedulePromptWrite(key: "customSystemPrompt") {
                    LocalLLMSettingsStore.customSystemPrompt = newValue
                }
            }
        )
    }

    private var localIncrementalSystemPromptBinding: Binding<String> {
        Binding(
            get: {
                model.localIncrementalSystemPrompt
            },
            set: { newValue in
                model.localIncrementalSystemPrompt = newValue
                model.schedulePromptWrite(key: "incrementalSystemPrompt") {
                    LocalLLMSettingsStore.incrementalSystemPrompt = newValue
                }
            }
        )
    }

    private var localUserIdentityBinding: Binding<String> {
        Binding(
            get: {
                model.localUserIdentity
            },
            set: { newValue in
                model.localUserIdentity = newValue
                model.schedulePromptWrite(key: "userIdentity") {
                    LocalLLMSettingsStore.userIdentity = newValue
                }
            }
        )
    }

    private var localUserPromptTemplateBinding: Binding<String> {
        Binding(
            get: {
                model.localUserPromptTemplate
            },
            set: { newValue in
                model.localUserPromptTemplate = newValue
                model.schedulePromptWrite(key: "customUserPromptTemplate") {
                    LocalLLMSettingsStore.customUserPromptTemplate = newValue
                }
            }
        )
    }

    private func promptTextEditor(
        text: Binding<String>,
        height: Binding<CGFloat>,
        width: CGFloat = Self.correctionContentWidth,
        placeholder: String = ""
    ) -> some View {
        ResizablePromptTextEditor(
            text: text,
            height: height,
            isResizing: $isResizingPromptEditor,
            width: width,
            placeholder: placeholder
        )
    }

    private func addLocalModelFolder() {
        guard !isAddingLocalModel else { return }

        let panel = NSOpenPanel()
        panel.title = L10n.text(en: "Choose Local MLX Model Folder", zh: "选择本地 MLX 模型文件夹")
        panel.prompt = L10n.text(en: "Add Model", zh: "添加模型")
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false

        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }

        isAddingLocalModel = true
        dismissSettingsToast()

        Task {
            let result = await Task.detached(priority: .userInitiated) {
                do {
                    let localModel: LocalLLMModel? = try LocalLLMSettingsStore.addCustomModelDirectory(url)
                    return (model: localModel, errorMessage: nil as String?)
                } catch {
                    return (model: nil as LocalLLMModel?, errorMessage: error.localizedDescription)
                }
            }.value

            await MainActor.run {
                isAddingLocalModel = false

                if let localModel = result.model {
                    model.selectedLocalLLMModel = localModel
                    LocalLLMSettingsStore.selectedModel = localModel
                    presentSettingsToast(L10n.text(en: "Added local model: \(localModel.displayName)", zh: "已添加本地模型：\(localModel.displayName)"), kind: .success)
                    model.refreshLocalModelStatus()
                } else {
                    presentSettingsToast(L10n.text(en: "Add local model failed: \(result.errorMessage ?? "Unknown error")", zh: "添加本地模型失败：\(result.errorMessage ?? "未知错误")"), kind: .error)
                }
            }
        }
    }

    private func removeLocalModel(_ selectedModel: LocalLLMModel) {
        let wasSelected = model.selectedLocalLLMModel == selectedModel
        LocalLLMSettingsStore.removeCustomModel(selectedModel)
        if wasSelected {
            model.selectedLocalLLMModel = LocalLLMSettingsStore.selectedModel
        }
        presentSettingsToast(L10n.text(en: "Removed local model from the list.", zh: "已从列表移除本地模型。"), kind: .info)
        model.refreshLocalModelStatus()
    }

    private func deleteLocalModel(_ selectedModel: LocalLLMModel) {
        guard selectedModel.isHuggingFaceModel else { return }
        let selectedIsDownloaded = model.isLocalModelDownloaded(selectedModel)
        let isDownloading = localLLMDownloadManager.isDownloading(selectedModel)
        let isDeleting = deletingLocalModels.contains(selectedModel)
        let downloadedCount = model.downloadedLocalModelCount
        let canDelete = Self.canDeleteLocalModel(
            selectedModel,
            correctionBackend: model.correctionBackend,
            localPostProcessingEnabled: model.localPostProcessingEnabled,
            isDownloaded: selectedIsDownloaded,
            isDownloading: isDownloading,
            isDeleting: isDeleting,
            isValidating: !validatingLocalModels.isEmpty,
            downloadedCount: downloadedCount
        )
        AppLog.info("Local LLM delete button pressed model=\(selectedModel.repositoryID) downloaded=\(selectedIsDownloaded) downloading=\(isDownloading) deleting=\(isDeleting) enabled=\(model.localPostProcessingEnabled) downloadedCount=\(downloadedCount) canDelete=\(canDelete)")
        guard canDelete else {
            AppLog.info("Local LLM delete button ignored model=\(selectedModel.repositoryID)")
            presentSettingsToast(
                Self.deleteHelpText(
                    for: selectedModel,
                    correctionBackend: model.correctionBackend,
                    localPostProcessingEnabled: model.localPostProcessingEnabled,
                    validatingModel: validatingLocalModels.first,
                    downloadedCount: downloadedCount
                ),
                kind: .error
            )
            return
        }

        deletingLocalModels.insert(selectedModel)
        dismissSettingsToast()

        Task {
            do {
                AppLog.info("Local LLM delete task started model=\(selectedModel.repositoryID)")
                try await onDeleteLocalLLMModel(selectedModel)
                await MainActor.run {
                    deletingLocalModels.remove(selectedModel)
                    selectFallbackModelIfNeeded(afterDeleting: selectedModel)
                    dismissSettingsToast()
                    model.refreshLocalModelStatus()
                }
                AppLog.info("Local LLM delete task finished model=\(selectedModel.repositoryID)")
            } catch {
                AppLog.error("Local LLM delete task failed model=\(selectedModel.repositoryID) error=\(error.localizedDescription)")
                await MainActor.run {
                    deletingLocalModels.remove(selectedModel)
                    presentSettingsToast(L10n.text(en: "Delete failed: \(error.localizedDescription)", zh: "删除失败：\(error.localizedDescription)"), kind: .error)
                    model.refreshLocalModelStatus()
                }
            }
        }
    }

    private func prewarmLocalModelIfNeeded(_ selectedModel: LocalLLMModel, reason: String) {
        guard model.correctionBackend == .local,
              model.localPostProcessingEnabled,
              model.isLocalModelDownloaded(selectedModel)
        else {
            return
        }

        Task {
            let startedAt = ProcessInfo.processInfo.systemUptime
            AppLog.info("Local LLM prewarm start reason=settings_\(reason) model=\(selectedModel.repositoryID)")
            do {
                try await LocalLLMPostProcessor.shared.preload(selectedModel)
                AppLog.info("Local LLM prewarm complete reason=settings_\(reason) model=\(selectedModel.repositoryID) ms=\(Self.milliseconds(since: startedAt))")
            } catch {
                AppLog.error("Local LLM prewarm failed reason=settings_\(reason) model=\(selectedModel.repositoryID) error=\(error.localizedDescription)")
            }
        }
    }

    private func validateLocalModel(_ selectedModel: LocalLLMModel) {
        guard model.isLocalModelDownloaded(selectedModel),
              validatingLocalModels.isEmpty else { return }
        validatingLocalModels.insert(selectedModel)
        dismissSettingsToast()
        let startedAt = ProcessInfo.processInfo.systemUptime

        Task {
            do {
                let result = try await LocalLLMPostProcessor.shared.correctedTextWithTrace(
                    for: "OK",
                    model: selectedModel,
                    requiresEnabled: false,
                    generationProfile: LocalLLMGenerationProfile(
                        reasoningMode: .disabled,
                        maxTokens: 8
                    ),
                    savePromptSnapshot: false
                )
                await MainActor.run {
                    validatingLocalModels.remove(selectedModel)
                    if Self.isFailedLocalValidationOutcome(result.metadata["outcome"]) {
                        let reason = result.metadata["error"] ?? result.metadata["reason"] ?? L10n.text(en: "Model response was not usable.", zh: "模型响应不可用。")
                        presentSettingsToast(L10n.text(en: "Local validation failed: \(reason)", zh: "本地验证失败：\(reason)"), kind: .error)
                    } else {
                        presentSettingsToast(
                            L10n.text(en: "Local model validated in \(Self.milliseconds(since: startedAt)) ms.", zh: "本地模型验证通过，耗时 \(Self.milliseconds(since: startedAt)) ms。"),
                            kind: .success
                        )
                    }
                    model.refreshLocalModelStatus()
                }
            } catch {
                await MainActor.run {
                    validatingLocalModels.remove(selectedModel)
                    presentSettingsToast(L10n.text(en: "Local validation failed: \(error.localizedDescription)", zh: "本地验证失败：\(error.localizedDescription)"), kind: .error)
                    model.refreshLocalModelStatus()
                }
            }
        }
    }

    private static func isFailedLocalValidationOutcome(_ outcome: String?) -> Bool {
        outcome == "failed" || outcome == "skipped" || outcome == "rejected"
    }

    private func presentSettingsToast(_ message: String, kind: SettingsToastKind) {
        let toast = SettingsToast(message: message, kind: kind)
        withAnimation(.easeOut(duration: 0.16)) {
            settingsToast = toast
        }

        Task { @MainActor in
            try? await Task.sleep(for: .seconds(4))
            guard settingsToast?.id == toast.id else { return }
            dismissSettingsToast()
        }
    }

    private func dismissSettingsToast() {
        withAnimation(.easeIn(duration: 0.14)) {
            settingsToast = nil
        }
    }

    private func selectFallbackModelIfNeeded(afterDeleting deletedModel: LocalLLMModel) {
        guard model.selectedLocalLLMModel == deletedModel else { return }

        if let fallbackModel = model.downloadedLocalModels.first(where: { $0 != deletedModel }) {
            model.selectedLocalLLMModel = fallbackModel
            LocalLLMSettingsStore.selectedModel = fallbackModel
        } else if model.correctionBackend == .local {
            model.localPostProcessingEnabled = false
            CorrectionSettingsStore.postProcessingEnabled = false
        }
    }

    static func canDeleteLocalModel(
        _ selectedModel: LocalLLMModel,
        correctionBackend: CorrectionBackend,
        localPostProcessingEnabled: Bool,
        isDownloaded: Bool,
        isDownloading: Bool,
        isDeleting: Bool,
        isValidating: Bool,
        downloadedCount: Int
    ) -> Bool {
        guard selectedModel.isHuggingFaceModel else { return false }
        guard isDownloaded,
              !isDownloading,
              !isDeleting,
              !isValidating
        else {
            return false
        }

        if correctionBackend == .local, localPostProcessingEnabled, downloadedCount <= 1 {
            return false
        }

        return true
    }

    static func deleteHelpText(
        for selectedModel: LocalLLMModel,
        correctionBackend: CorrectionBackend,
        localPostProcessingEnabled: Bool,
        validatingModel: LocalLLMModel?,
        downloadedCount: Int
    ) -> String {
        guard selectedModel.isHuggingFaceModel else {
            return L10n.text(en: "Local folders are only removed from this list; files are not deleted.", zh: "本地文件夹只会从列表移除，不会删除文件。")
        }
        if let validatingModel {
            return L10n.text(en: "Finish validating \(validatingModel.displayName) before deleting a model.", zh: "请等待 \(validatingModel.displayName) 验证完成后，再删除模型。")
        }
        if correctionBackend == .local, localPostProcessingEnabled, downloadedCount <= 1 {
            return L10n.text(en: "Turn off AI Post-processing or download another model before deleting this one.", zh: "删除前请先关闭 AI 后处理或下载另一个模型。")
        }
        return L10n.text(en: "Delete \(selectedModel.displayName) from the local Hugging Face cache.", zh: "从本地 Hugging Face 缓存删除 \(selectedModel.displayName)。")
    }

    private func compactStatusText(_ text: String, isHealthy: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: isHealthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .medium))
            Text(text)
                .font(.system(size: 12, weight: .medium))
        }
        .foregroundColor(isHealthy ? .green : .orange)
    }

    private var correctionDebugBackendMenu: some View {
        Menu {
            Button {
                correctionDebugBackend = .remote
            } label: {
                correctionDebugMenuItem(
                    title: correctionDebugRemoteTitle,
                    isSelected: correctionDebugBackend == .remote
                )
            }

            Divider()

            ForEach(model.allLocalModels) { localModel in
                Button {
                    correctionDebugBackend = .local
                    correctionDebugModel = localModel
                } label: {
                    correctionDebugMenuItem(
                        title: localModel.displayName,
                        isSelected: correctionDebugBackend == .local && correctionDebugModel == localModel
                    )
                }
            }
        } label: {
            Text(correctionDebugSelectionTitle)
                .lineLimit(1)
                .truncationMode(.tail)
            .font(.system(size: 12))
            .frame(width: 220, alignment: .leading)
        }
        .disabled(isRunningCorrectionDebug)
        .help(correctionDebugSelectionHelp)
    }

    @ViewBuilder
    private func correctionDebugMenuItem(title: String, isSelected: Bool) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .lineLimit(1)

            Spacer(minLength: 16)

            Group {
                if isSelected {
                    Image(systemName: "checkmark")
                } else {
                    Color.clear
                }
            }
            .frame(width: 12, height: 12)
        }
    }

    private var correctionDebugSelectionTitle: String {
        switch correctionDebugBackend {
        case .local:
            return correctionDebugModel.displayName
        case .remote:
            return correctionDebugRemoteTitle
        }
    }

    private var correctionDebugRemoteTitle: String {
        guard let profile = model.selectedRemoteLLMProfile else {
            return L10n.text(en: "Remote", zh: "远端")
        }
        let remoteModel = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !remoteModel.isEmpty else {
            return profile.displayName
        }
        return "\(profile.displayName) · \(remoteModel)"
    }

    private var correctionDebugSelectionBinding: Binding<CorrectionDebugSelection> {
        Binding(
            get: {
                switch correctionDebugBackend {
                case .remote:
                    return .remote
                case .local:
                    return .local(correctionDebugModel)
                }
            },
            set: { selection in
                switch selection {
                case .remote:
                    correctionDebugBackend = .remote
                case .local(let localModel):
                    correctionDebugBackend = .local
                    correctionDebugModel = localModel
                }
            }
        )
    }

    private var correctionDebugSelectionHelp: String {
        switch correctionDebugBackend {
        case .local:
            return correctionDebugModel.displayName
        case .remote:
            return model.selectedRemoteLLMProfile?.baseURL ?? ""
        }
    }

    private var correctionDebugSection: some View {
        VStack(alignment: .leading, spacing: Self.settingsGroupSpacing) {
            HStack(spacing: 8) {
                settingsTitle(L10n.text(en: "Debug Model", zh: "调试模型"))

                Spacer(minLength: 8)

                if isRunningCorrectionDebug {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 16, height: 16)
                }
            }

            settingsSection {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 8) {
                        correctionDebugBackendMenu

                        Spacer(minLength: 8)

                        Button(L10n.text(en: "Run", zh: "运行"), action: runCorrectionDebug)
                            .focusable(false)
                            .disabled(isRunningCorrectionDebug || correctionDebugInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Button(L10n.text(en: "Show in Finder", zh: "在 Finder 中显示"), action: locateCorrectionDebugTrace)
                            .focusable(false)
                            .disabled(correctionDebugTraceURL == nil)
                            .help(L10n.text(en: "Show the latest debug model trace in Finder.", zh: "在 Finder 中显示最新调试模型 trace。"))
                    }
                    .frame(maxWidth: .infinity, alignment: .trailing)

                    debugInputEditor

                    if !correctionDebugOutput.isEmpty {
                        HStack(spacing: 8) {
                            debugTextLabel(L10n.text(en: "AI Output", zh: "AI 输出"))

                            Spacer(minLength: 8)

                            if !correctionDebugDurationText.isEmpty {
                                Text(correctionDebugDurationText)
                                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                                    .foregroundColor(.secondary)
                            }
                        }
                        debugOutputView
                    }

                    if let correctionDebugError {
                        Text(correctionDebugError)
                            .font(.system(size: 11))
                            .foregroundColor(.red)
                            .lineLimit(3)
                    }

                }
                .padding(12)
            }
        }
    }

    private var diagnoseTab: some View {
        settingsPage {
            VStack(alignment: .leading, spacing: Self.settingsGroupSpacing) {
                settingsTitle(L10n.text(en: "System", zh: "系统"))

                settingsSection {
                    settingsListRow(L10n.text(en: "Accessibility", zh: "辅助功能"), height: 44) {
                        statusText(model.isKeyboardCaptureActive ? L10n.text(en: "Active", zh: "已启用") : L10n.text(en: "Needs Permission", zh: "需要授权"), isHealthy: model.isKeyboardCaptureActive)
                    }

                    if !model.isKeyboardCaptureActive {
                        settingsDivider()

                        settingsListRow(L10n.text(en: "Access", zh: "权限"), height: 44) {
                            Button(L10n.text(en: "Request Permission", zh: "请求权限"), action: onRequestAccessibility)
                                .focusable(false)
                        }
                    }

                    settingsDivider()

                    settingsListRow(
                        L10n.text(en: "MLX Runtime", zh: "MLX 运行时"),
                        help: L10n.text(
                            en: "Checks whether the local AI runtime needed for on-device models is available.",
                            zh: "检查运行本地 AI 模型所需的本机推理运行时是否可用。"
                        ),
                        height: 44
                    ) {
                        if let diagnostic = model.mlxRuntimeDiagnostic {
                            statusText(
                                diagnostic.message,
                                isHealthy: diagnostic.isAvailable
                            )
                        } else {
                            Text(L10n.text(en: "Checking...", zh: "检查中..."))
                                .font(.system(size: 12))
                                .foregroundColor(.secondary)
                        }
                    }

                    settingsDivider()

                    settingsListRow(
                        L10n.text(en: "Recognition", zh: "语音识别"),
                        help: L10n.text(
                            en: "Test each recognition route independently with the bundled demo clip.",
                            zh: "分别用内置示例音频测试每一个识别渠道。"
                        ),
                        height: nil
                    ) {
                        VStack(alignment: .trailing, spacing: 6) {
                            ForEach(ASRProvider.allCases) { provider in
                                HStack(spacing: 8) {
                                    Text(provider.displayName)
                                        .frame(width: 90, alignment: .leading)

                                    Spacer(minLength: 0)

                                    Button {
                                        runASRDemoDiagnostic(for: provider)
                                    } label: {
                                        Text(
                                            runningASRDemoProviders.contains(provider)
                                                ? L10n.text(en: "Testing...", zh: "测试中...")
                                                : L10n.text(en: "Test", zh: "测试")
                                        )
                                        .lineLimit(1)
                                        .minimumScaleFactor(0.8)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                                    }
                                    .focusable(false)
                                    .frame(width: 78, height: 24)
                                    .disabled(
                                        runningASRDemoProviders.contains(provider)
                                            || !canRunASRDemo(provider)
                                    )
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }
                        }
                    }

                    settingsDivider()

                    settingsListRow(L10n.text(en: "Log", zh: "日志"), height: 44) {
                        HStack(spacing: 8) {
                            Button(L10n.text(en: "Open Log", zh: "打开日志"), action: onOpenLog)
                                .focusable(false)

                            Button(L10n.text(en: "Export Logs", zh: "导出日志"), action: onExportLogs)
                                .focusable(false)

                            Button(L10n.text(en: "Copy Log Path", zh: "复制日志路径"), action: copyLogPath)
                                .focusable(false)
                        }
                    }

                    settingsDivider()

                    settingsListRow(
                        L10n.text(en: "Account", zh: "账号"),
                        height: 44
                    ) {
                        Button(L10n.text(en: "Copy Login Diagnostics", zh: "复制登录诊断信息"), action: copyLoginDebugInfo)
                            .focusable(false)
                            .disabled(model.selectedASRProviders.requiresLogin && !model.isLoggedIn)
                    }
                }

                if let error = model.keyboardCaptureError, !model.isKeyboardCaptureActive {
                    Text(error)
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .lineLimit(2)
                        .padding(.horizontal, 14)
                }

                autoVocabularySection

                correctionDebugSection
            }
        }
        .onAppear {
            model.refreshMLXRuntimeDiagnostic()
            model.refreshVocabularyAndAutoLearning()
            Task {
                let extracting = await VocabularyExtractionCoordinator.shared.currentIsExtracting()
                await MainActor.run {
                    model.isExtractingVocabulary = extracting
                }
            }
        }
    }

    private var autoVocabularyEnabledBinding: Binding<Bool> {
        Binding(
            get: { model.autoVocabularyEnabled },
            set: { newValue in
                model.autoVocabularyEnabled = newValue
                AutoVocabularySettingsStore.enabled = newValue
            }
        )
    }

    private var autoVocabularyAutoExtractBinding: Binding<Bool> {
        Binding(
            get: { model.autoVocabularyAutoExtractEnabled },
            set: { newValue in
                model.autoVocabularyAutoExtractEnabled = newValue
                AutoVocabularySettingsStore.autoExtractEnabled = newValue
            }
        )
    }

    private var autoVocabularyBatchThresholdBinding: Binding<Int> {
        Binding(
            get: { model.autoVocabularyBatchThreshold },
            set: { newValue in
                model.autoVocabularyBatchThreshold = newValue
                AutoVocabularySettingsStore.batchThreshold = newValue
            }
        )
    }

    private var autoVocabularySection: some View {
        let snapshot = model.autoVocabularySnapshot
        let pendingEdits = snapshot.pendingEdits
        let suggestions = snapshot.suggestions

        return VStack(alignment: .leading, spacing: Self.settingsGroupSpacing) {
            HStack(spacing: 8) {
                settingsTitle(L10n.text(en: "Auto Vocabulary Learning", zh: "自动词库学习"))

                Spacer(minLength: 8)

                if model.isExtractingVocabulary {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 16, height: 16)
                }
            }

            settingsSection {
                settingsListRow(
                    L10n.text(en: "Capture Edits", zh: "记录输入修改"),
                    help: L10n.text(
                        en: "Automatically observes corrections you make right after dictation in editable text fields. Skips password fields and terminals.",
                        zh: "在语音插入文本后自动观测你在输入框中的手动修改；自动跳过密码框和终端。"
                    ),
                    height: 44
                ) {
                    Toggle("", isOn: autoVocabularyEnabledBinding)
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .controlSize(.small)
                }

                settingsDivider()

                settingsListRow(
                    L10n.text(en: "Auto Batch Extract", zh: "累计自动提取"),
                    help: L10n.text(
                        en: "When captured edits reach the batch threshold and Douvo is idle, automatically run AI extraction to suggest new terms.",
                        zh: "当累计修改条数达到阈值且系统空闲时，自动调用 AI 批量提取候选词条。"
                    ),
                    height: 44
                ) {
                    HStack(spacing: 10) {
                        Picker("", selection: autoVocabularyBatchThresholdBinding) {
                            ForEach([3, 5, 8, 10], id: \.self) { count in
                                Text(L10n.text(en: "\(count) edits", zh: "\(count) 条")).tag(count)
                            }
                        }
                        .labelsHidden()
                        .pickerStyle(.menu)
                        .frame(width: 84)
                        .disabled(!model.autoVocabularyAutoExtractEnabled)

                        Toggle("", isOn: autoVocabularyAutoExtractBinding)
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                    }
                }

                settingsDivider()

                settingsListRow(
                    L10n.text(en: "Extraction Queue", zh: "提取队列"),
                    help: L10n.text(
                        en: "Trigger AI vocabulary extraction immediately from all pending captured edits.",
                        zh: "立即将当前待提取的修改记录交给 AI 批量提取词库建议。"
                    ),
                    height: nil
                ) {
                    VStack(alignment: .trailing, spacing: 6) {
                        HStack(spacing: 8) {
                            Text(
                                L10n.text(
                                    en: "Pending: \(pendingEdits.count) · Suggestions: \(suggestions.count)",
                                    zh: "待提取：\(pendingEdits.count) 条 · 待确认：\(suggestions.count) 条"
                                )
                            )
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.secondary)

                            Button(
                                model.isExtractingVocabulary
                                    ? L10n.text(en: "Extracting...", zh: "提取中...")
                                    : L10n.text(en: "Extract Now", zh: "立即提取词库")
                            ) {
                                runManualVocabularyExtraction()
                            }
                            .focusable(false)
                            .disabled(model.isExtractingVocabulary || pendingEdits.isEmpty)

                            if !pendingEdits.isEmpty {
                                Button(L10n.text(en: "Clear", zh: "清空")) {
                                    CorrectionPendingQueue.shared.clearPendingEdits()
                                    model.refreshVocabularyAndAutoLearning()
                                }
                                .focusable(false)
                                .disabled(model.isExtractingVocabulary)
                            }
                        }

                        if let summary = snapshot.lastExtractionSummary, !summary.isEmpty {
                            Text(summary)
                                .font(.system(size: 11))
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }

                        if let error = snapshot.lastExtractionError, !error.isEmpty {
                            Text(error)
                                .font(.system(size: 11))
                                .foregroundColor(.red)
                                .lineLimit(2)
                        }
                    }
                }

                if !pendingEdits.isEmpty {
                    settingsDivider()

                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.text(en: "Pending Captured Edits", zh: "待提取的修改记录"))
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.secondary)

                        ForEach(Array(pendingEdits.suffix(6).reversed())) { edit in
                            HStack(spacing: 8) {
                                Text("\(edit.changedBefore) → \(edit.changedAfter)")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundColor(.primary)
                                    .lineLimit(1)
                                    .truncationMode(.tail)

                                Spacer(minLength: 4)

                                if !edit.appName.isEmpty {
                                    Text(edit.appName)
                                        .font(.system(size: 10))
                                        .foregroundColor(.secondary)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }

                                Button {
                                    CorrectionPendingQueue.shared.deleteEdit(id: edit.id)
                                    model.refreshVocabularyAndAutoLearning()
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .bold))
                                        .foregroundColor(.secondary)
                                }
                                .buttonStyle(.plain)
                                .focusable(false)
                                .help(L10n.text(en: "Delete edit", zh: "删除此记录"))
                            }
                            .padding(.vertical, 2)
                        }

                        if pendingEdits.count > 6 {
                            Text(
                                L10n.text(
                                    en: "Showing latest 6 of \(pendingEdits.count) pending edits.",
                                    zh: "显示最近 6 条（共 \(pendingEdits.count) 条待提取）。"
                                )
                            )
                            .font(.system(size: 10))
                            .foregroundColor(.secondary)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                settingsDivider()

                VStack(alignment: .leading, spacing: 8) {
                    DisclosureGroup(isExpanded: $isManualCorrectionExpanded) {
                        VStack(alignment: .leading, spacing: 8) {
                            let recentHistory = Array(TranscriptHistoryStore.load().suffix(8).reversed())
                            if !recentHistory.isEmpty {
                                HStack(spacing: 6) {
                                    Menu(L10n.text(en: "Fill from Recent History", zh: "从最近转写填充")) {
                                        ForEach(recentHistory, id: \.self) { item in
                                            Button(String(item.prefix(48))) {
                                                manualCorrectionOriginal = item
                                                manualCorrectionCorrected = item
                                            }
                                        }
                                    }
                                    .menuStyle(.borderlessButton)
                                    .fixedSize()
                                    .font(.system(size: 11))

                                    Spacer(minLength: 0)
                                }
                            }

                            TextField(
                                L10n.text(en: "Original recognized text", zh: "原识别文本（例如：打开 cloud code）"),
                                text: $manualCorrectionOriginal
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12))

                            HStack(spacing: 8) {
                                TextField(
                                    L10n.text(en: "Corrected text", zh: "修改后文本（例如：打开 Claude Code）"),
                                    text: $manualCorrectionCorrected
                                )
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12))

                                Button(L10n.text(en: "Record", zh: "记录修改")) {
                                    recordManualCorrectionEdit()
                                }
                                .focusable(false)
                                .disabled(
                                    manualCorrectionOriginal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                        || manualCorrectionCorrected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                )
                            }
                        }
                        .padding(.top, 6)
                    } label: {
                        Text(L10n.text(en: "Record Correction Manually (for Terminal / Electron)", zh: "手动记录纠错（适用于终端 / 无法读取的输入框）"))
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.primary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)

                if !suggestions.isEmpty {
                    settingsDivider()

                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            Text(
                                L10n.text(
                                    en: "Pending Suggestions (\(suggestions.count))",
                                    zh: "待确认词条建议（\(suggestions.count)）"
                                )
                            )
                            .font(.system(size: 12, weight: .semibold))

                            Spacer(minLength: 0)

                            if suggestions.count > 1 {
                                Button(L10n.text(en: "Add All", zh: "全部加入")) {
                                    acceptAllSuggestions()
                                }
                                .focusable(false)
                                .controlSize(.small)
                            }

                            Button(L10n.text(en: "Clear", zh: "清空")) {
                                CorrectionPendingQueue.shared.clearSuggestions()
                                model.refreshVocabularyAndAutoLearning()
                            }
                            .focusable(false)
                            .controlSize(.small)
                        }

                        ForEach(suggestions) { suggestion in
                            suggestionRow(suggestion)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                }

                if !snapshot.ignoredTerms.isEmpty {
                    settingsDivider()

                    settingsListRow(
                        L10n.text(en: "Ignored Terms", zh: "已忽略词条"),
                        height: 38
                    ) {
                        HStack(spacing: 8) {
                            Text(
                                L10n.text(
                                    en: "\(snapshot.ignoredTerms.count) ignored",
                                    zh: "已忽略 \(snapshot.ignoredTerms.count) 个"
                                )
                            )
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)

                            Button(L10n.text(en: "Reset", zh: "重置")) {
                                CorrectionPendingQueue.shared.clearIgnoredTerms()
                                model.refreshVocabularyAndAutoLearning()
                            }
                            .focusable(false)
                            .controlSize(.small)
                        }
                    }
                }
            }
        }
    }

    private func suggestionRow(_ suggestion: VocabularySuggestion) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(suggestion.term)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.primary)

                if !suggestion.reason.isEmpty {
                    Text(suggestion.reason)
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                Spacer(minLength: 4)

                Button(L10n.text(en: "Add", zh: "加入词库")) {
                    acceptSuggestion(suggestion)
                }
                .focusable(false)
                .controlSize(.small)

                Button(L10n.text(en: "Edit", zh: "编辑")) {
                    editingSuggestionTermDraft = suggestion.term
                    editingSuggestionAliasesDraft = suggestion.aliases.joined(separator: ", ")
                    editingSuggestion = suggestion
                }
                .focusable(false)
                .controlSize(.small)
                .popover(
                    isPresented: Binding(
                        get: { editingSuggestion?.id == suggestion.id },
                        set: { isPresented in
                            if !isPresented, editingSuggestion?.id == suggestion.id {
                                editingSuggestion = nil
                            }
                        }
                    ),
                    arrowEdge: .bottom
                ) {
                    suggestionEditorPopover(for: suggestion)
                }

                Button(L10n.text(en: "Ignore", zh: "忽略")) {
                    CorrectionPendingQueue.shared.ignoreSuggestion(id: suggestion.id)
                    model.refreshVocabularyAndAutoLearning()
                }
                .focusable(false)
                .controlSize(.small)
            }

            if !suggestion.aliases.isEmpty {
                Text(
                    L10n.text(
                        en: "Aliases: \(suggestion.aliases.joined(separator: ", "))",
                        zh: "常见误识别：\(suggestion.aliases.joined(separator: "、"))"
                    )
                )
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            }

            if !suggestion.evidenceBefore.isEmpty || !suggestion.evidenceAfter.isEmpty {
                Text("\(suggestion.evidenceBefore) → \(suggestion.evidenceAfter)")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary.opacity(0.85))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
        }
        .padding(8)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func suggestionEditorPopover(for suggestion: VocabularySuggestion) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(L10n.text(en: "Review & Add Term", zh: "编辑并加入词库"))
                .font(.system(size: 12, weight: .semibold))

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text(en: "Term", zh: "标准词条"))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField(L10n.text(en: "Term", zh: "标准词条"), text: $editingSuggestionTermDraft)
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12))
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(L10n.text(en: "Common Misrecognitions (comma-separated)", zh: "常见误识别（逗号分隔）"))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                TextField(
                    L10n.text(en: "e.g. cloud code, 克劳德", zh: "例如：cloud code, 克劳德"),
                    text: $editingSuggestionAliasesDraft
                )
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12))
            }

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button(L10n.text(en: "Cancel", zh: "取消")) {
                    editingSuggestion = nil
                }
                .focusable(false)

                Button(L10n.text(en: "Add to Vocabulary", zh: "加入词库")) {
                    let aliases = Self.parseAliasDraft(editingSuggestionAliasesDraft)
                    if let accepted = CorrectionPendingQueue.shared.acceptSuggestion(
                        id: suggestion.id,
                        editedTerm: editingSuggestionTermDraft,
                        editedAliases: aliases
                    ) {
                        let updated = VocabularyStore.upsert(
                            term: accepted.term,
                            aliases: accepted.aliases,
                            source: .autoLearned
                        )
                        applyUpdatedVocabularyEntries(updated)
                        presentSettingsToast(
                            L10n.text(en: "Added \"\(accepted.term)\" to vocabulary.", zh: "已将「\(accepted.term)」加入词库。"),
                            kind: .success
                        )
                    }
                    editingSuggestion = nil
                    model.refreshVocabularyAndAutoLearning()
                }
                .keyboardShortcut(.defaultAction)
                .focusable(false)
                .disabled(editingSuggestionTermDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(12)
        .frame(width: 260)
    }

    private func runManualVocabularyExtraction() {
        guard !model.isExtractingVocabulary else { return }
        dismissSettingsToast()
        model.isExtractingVocabulary = true

        Task {
            let outcome = await VocabularyExtractionCoordinator.shared.extractNow(trigger: .manual)
            await MainActor.run {
                model.isExtractingVocabulary = false
                model.refreshVocabularyAndAutoLearning()

                if let error = outcome.errorDescription {
                    presentSettingsToast(error, kind: .error)
                } else if outcome.skippedReason == "no_pending_edits" {
                    presentSettingsToast(
                        L10n.text(en: "No pending edits to extract.", zh: "当前没有待提取的修改记录。"),
                        kind: .error
                    )
                } else if outcome.addedSuggestionCount > 0 {
                    presentSettingsToast(
                        L10n.text(
                            en: "Extracted \(outcome.addedSuggestionCount) term suggestion(s) from \(outcome.processedEditCount) edit(s).",
                            zh: "已从 \(outcome.processedEditCount) 条修改中提取 \(outcome.addedSuggestionCount) 个候选词条。"
                        ),
                        kind: .success
                    )
                } else {
                    presentSettingsToast(
                        L10n.text(
                            en: "Reviewed \(outcome.processedEditCount) edit(s); no new reusable terms found.",
                            zh: "已分析 \(outcome.processedEditCount) 条修改，未发现新的可复用专名。"
                        ),
                        kind: .success
                    )
                }
            }
        }
    }

    private func recordManualCorrectionEdit() {
        let evaluation = CorrectionDiffFilter.evaluateManualEdit(
            originalText: manualCorrectionOriginal,
            correctedText: manualCorrectionCorrected,
            appName: L10n.text(en: "Manual", zh: "手动")
        )
        switch evaluation {
        case .captured(let edit):
            _ = CorrectionPendingQueue.shared.enqueue(edit)
            manualCorrectionOriginal = ""
            manualCorrectionCorrected = ""
            model.refreshVocabularyAndAutoLearning()
            presentSettingsToast(
                L10n.text(en: "Correction added to extraction queue.", zh: "已将修改加入待提取队列。"),
                kind: .success
            )
        case .unchanged:
            presentSettingsToast(
                L10n.text(en: "Original and corrected text are identical.", zh: "原文和修改后文本完全一致。"),
                kind: .error
            )
        case .pendingDeletion, .ignored:
            presentSettingsToast(
                L10n.text(en: "Edit did not contain a clear term correction.", zh: "这条修改未检测到有效的词条纠错。"),
                kind: .error
            )
        }
    }

    private func acceptSuggestion(_ suggestion: VocabularySuggestion) {
        guard let accepted = CorrectionPendingQueue.shared.acceptSuggestion(id: suggestion.id) else {
            return
        }
        let updated = VocabularyStore.upsert(
            term: accepted.term,
            aliases: accepted.aliases,
            source: .autoLearned
        )
        applyUpdatedVocabularyEntries(updated)
        model.refreshVocabularyAndAutoLearning()
        presentSettingsToast(
            L10n.text(en: "Added \"\(accepted.term)\" to vocabulary.", zh: "已将「\(accepted.term)」加入词库。"),
            kind: .success
        )
    }

    private func acceptAllSuggestions() {
        let allSuggestions = model.autoVocabularySnapshot.suggestions
        guard !allSuggestions.isEmpty else { return }
        var addedCount = 0
        var latestEntries = model.vocabularyEntries
        for suggestion in allSuggestions {
            if let accepted = CorrectionPendingQueue.shared.acceptSuggestion(id: suggestion.id) {
                latestEntries = VocabularyStore.upsert(
                    term: accepted.term,
                    aliases: accepted.aliases,
                    source: .autoLearned
                )
                addedCount += 1
            }
        }
        applyUpdatedVocabularyEntries(latestEntries)
        model.refreshVocabularyAndAutoLearning()
        if addedCount > 0 {
            presentSettingsToast(
                L10n.text(en: "Added \(addedCount) term(s) to vocabulary.", zh: "已将 \(addedCount) 个词条加入词库。"),
                kind: .success
            )
        }
    }

    private func canRunASRDemo(_ provider: ASRProvider) -> Bool {
        provider == .android || model.loginStatus(for: provider) == .loggedIn
    }

    private func runASRDemoDiagnostic(for provider: ASRProvider) {
        guard !runningASRDemoProviders.contains(provider), canRunASRDemo(provider) else { return }
        dismissSettingsToast()
        runningASRDemoProviders.insert(provider)

        Task {
            do {
                let result = try await ASRDemoDiagnosticRunner.run(selection: ASRProviderSelection(provider))
                await MainActor.run {
                    runningASRDemoProviders.remove(provider)
                    presentSettingsToast(
                        result.isHealthy
                            ? L10n.text(en: "\(provider.displayName) demo passed.", zh: "\(provider.displayName) 示例测试通过。")
                            : L10n.text(en: "\(provider.displayName) demo failed.", zh: "\(provider.displayName) 示例测试失败。"),
                        kind: result.isHealthy ? .success : .error
                    )
                }
            } catch {
                await MainActor.run {
                    runningASRDemoProviders.remove(provider)
                    let message = TranscriptionManager.userFacingASRErrorMessage(
                        TranscriptionSessionError(error)
                    )
                    presentSettingsToast(
                        message,
                        kind: .error
                    )
                }
            }
        }
    }

    private var debugInputEditor: some View {
        ZStack(alignment: .topLeading) {
            HighlightedPromptTextEditor(text: $correctionDebugInput)
                .frame(height: 58)

            if correctionDebugInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(L10n.text(en: "Type to test AI output", zh: "输入文本测试 AI 输出"))
                    .font(.system(size: 12))
                    .foregroundColor(.secondary.opacity(0.65))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 6)
                    .allowsHitTesting(false)
            }
        }
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    private var debugOutputView: some View {
        ScrollView {
            Text(correctionDebugOutput.isEmpty ? L10n.text(en: "No output yet.", zh: "还没有输出。") : correctionDebugOutput)
                .font(.system(size: 12))
                .foregroundColor(correctionDebugOutput.isEmpty ? .secondary : .primary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .padding(10)
        }
        .frame(height: 56)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    private func debugTextLabel(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundColor(.secondary)
    }

    private func runCorrectionDebug() {
        let input = correctionDebugInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return }

        isRunningCorrectionDebug = true
        correctionDebugOutput = ""
        correctionDebugDurationText = ""
        correctionDebugError = nil
        correctionDebugTraceURL = nil
        let selectedBackend = correctionDebugBackend
        let selectedModel = correctionDebugModel

        Task {
            let startedAt = Date()
            let startedAtUptime = ProcessInfo.processInfo.systemUptime
            let result = try? await CorrectionPostProcessor.shared.correctedTextWithTrace(
                for: input,
                requiresEnabled: false,
                backend: selectedBackend,
                localModel: selectedModel
            )
            let remoteConfiguration = selectedBackend == .remote
                ? RemoteLLMSettingsStore.currentConfiguration
                : nil
            let traceURL = result.flatMap {
                Self.writeCorrectionDebugTrace(
                    result: $0,
                    input: input,
                    backend: selectedBackend,
                    model: selectedModel,
                    remoteConfiguration: remoteConfiguration,
                    startedAt: startedAt,
                    durationMilliseconds: Self.milliseconds(since: startedAtUptime)
                )
            }
            await MainActor.run {
                isRunningCorrectionDebug = false
                guard let result else {
                    correctionDebugError = L10n.text(en: "AI post-processing failed without a usable result.", zh: "AI 后处理失败，没有可用结果。")
                    return
                }

                correctionDebugOutput = result.text
                correctionDebugDurationText = Self.formattedDebugDuration(result.timings)
                correctionDebugTraceURL = traceURL
                if traceURL == nil {
                    correctionDebugError = L10n.text(en: "AI post-processing completed, but trace file could not be written.", zh: "AI 后处理已完成，但 trace 文件写入失败。")
                }
            }
        }
    }

    private func locateCorrectionDebugTrace() {
        guard let correctionDebugTraceURL else { return }

        NSWorkspace.shared.activateFileViewerSelecting([correctionDebugTraceURL])
    }

    private static func formattedDebugDuration(_ timings: [TraceTiming]) -> String {
        let totalMilliseconds = timings.first { $0.name == "correction.total" }?.milliseconds
            ?? timings.map(\.milliseconds).reduce(0, +)
        guard totalMilliseconds > 0 else { return "" }
        return L10n.text(en: "Total \(totalMilliseconds) ms", zh: "总计 \(totalMilliseconds) ms")
    }

    private static func writeCorrectionDebugTrace(
        result: LocalLLMPostprocessResult,
        input: String,
        backend: CorrectionBackend,
        model: LocalLLMModel,
        remoteConfiguration: RemoteLLMConfiguration?,
        startedAt: Date,
        durationMilliseconds: Int
    ) -> URL? {
        let remotePayload: Any = if let remoteConfiguration {
            [
                "provider": remoteConfiguration.provider.rawValue,
                "base_url_host": URL(string: remoteConfiguration.baseURL)?.host ?? "",
                "model": remoteConfiguration.model,
                "configured": remoteConfiguration.isConfigured
            ]
        } else {
            NSNull()
        }

        let payload: [String: Any] = [
            "trace_id": UUID().uuidString,
            "type": "correction_debug",
            "started_at": ISO8601DateFormatter().string(from: startedAt),
            "duration_ms": durationMilliseconds,
            "outcome": result.metadata["outcome"] ?? "unknown",
            "backend": backend.rawValue,
            "model": [
                "display_name": model.displayName,
                "repository_id": model.repositoryID,
                "downloaded": model.isDownloaded
            ],
            "remote": remotePayload,
            "raw_transcript": input,
            "corrected_output": result.text,
            "metadata": result.metadata,
            "prompts": [
                "system": result.debugInfo.systemPrompt ?? "",
                "user": result.debugInfo.userPrompt ?? ""
            ],
            "responses": [
                "raw": result.debugInfo.rawResponse ?? "",
                "cleaned": result.debugInfo.cleanedResponse ?? ""
            ],
            "timings": result.timings.map(debugPayload(for:))
        ]
        return TraceFileStore.write(payload: payload, prefix: "correction-debug")
    }

    private static func debugPayload(for timing: TraceTiming) -> [String: Any] {
        [
            "name": timing.name,
            "duration_ms": timing.milliseconds,
            "metadata": timing.metadata
        ]
    }

    private static func milliseconds(since start: TimeInterval) -> Int {
        Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
    }

    private var aboutTab: some View {
        settingsPage(scrolls: false, contentAlignment: .center) {
            VStack(spacing: 10) {
                Image(nsImage: Self.aboutIconImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(width: 64, height: 64)
                    .cornerRadius(14)
                    .padding(.bottom, 4)

                Text("Douvo")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.primary)

                Text("v\(model.appVersion)")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)

                Button(L10n.text(en: "Check for Updates…", zh: "检查更新…"), action: onCheckForUpdates)
                    .focusable(false)
                    .disabled(!model.canCheckForUpdates)
                    .padding(.top, 8)

                Link(Self.repositoryURL.absoluteString, destination: Self.repositoryURL)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.top, 2)
            }
        }
    }

    private static let repositoryURL = URL(string: "https://github.com/rhinoc/douvo")!
    private static func advancedPromptDocumentationURL(anchor: String) -> URL {
        let baseURL = L10n.text(
            en: "https://github.com/rhinoc/douvo/blob/main/docs/advanced-prompts.md",
            zh: "https://github.com/rhinoc/douvo/blob/main/docs/advanced-prompts.zh.md"
        )
        return URL(string: "\(baseURL)#\(anchor)")!
    }

    private static func advancedPromptDocumentationLink(anchor: String) -> QuickTooltipLink {
        QuickTooltipLink(
            title: L10n.text(en: "Open docs", zh: "查看文档"),
            url: advancedPromptDocumentationURL(anchor: anchor)
        )
    }

    private func statusText(_ text: String, isHealthy: Bool) -> some View {
        HStack(spacing: 5) {
            Image(systemName: isHealthy ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                .font(.system(size: 11, weight: .medium))

            Text(text)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
        }
        .foregroundColor(isHealthy ? .green : .orange)
    }

    private func aiRequiredLabel(_ title: String, isEnabled: Bool, help: String? = nil) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .lineLimit(1)

            Image(systemName: "sparkles")
                .font(.system(size: 10, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: 14, height: 14)
                .quickTooltip(L10n.text(en: "Requires AI to take effect.", zh: "需要启用 AI 才会生效。"))

            if let help {
                QuickInfoIcon(text: help)
            }
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundColor(isEnabled ? .primary : .secondary)
        .opacity(isEnabled ? 1 : Self.disabledFeatureOpacity)
        .contentShape(Rectangle())
    }

    private static var aboutIconImage: NSImage {
        if let url = Bundle.main.url(forResource: "Douvo", withExtension: "icns"),
           let image = NSImage(contentsOf: url) {
            return image
        }

        let developmentIconURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("assets/Douvo.icns")
        if let image = NSImage(contentsOf: developmentIconURL) {
            return image
        }

        return NSApp.applicationIconImage
    }

    @ViewBuilder
    private func settingsPage<Content: View>(
        scrolls: Bool = true,
        contentAlignment: Alignment = .topLeading,
        @ViewBuilder content: @escaping () -> Content
    ) -> some View {
        if scrolls {
            ScrollView {
                settingsPageContent(alignment: contentAlignment, content: content)
                    .frame(width: Self.panelWidth, alignment: .topLeading)
            }
            .frame(width: Self.panelWidth, alignment: .topLeading)
            .frame(maxHeight: .infinity, alignment: .topLeading)
        } else {
            settingsPageContent(alignment: contentAlignment, content: content)
                .frame(width: Self.panelWidth, alignment: .topLeading)
                .frame(maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func settingsPageContent<Content: View>(
        alignment: Alignment,
        @ViewBuilder content: () -> Content
    ) -> some View {
        content()
            .frame(width: Self.settingsGroupWidth, alignment: alignment)
            .padding(.trailing, Self.settingsScrollContentTrailingPadding)
            .frame(width: Self.settingsScrollContentWidth, alignment: alignment)
            .frame(maxHeight: .infinity, alignment: alignment)
            .padding(.leading, Self.settingsPageLeadingPadding)
            .padding(.trailing, Self.settingsPageTrailingPadding)
            .padding(.top, Self.settingsPageTopPadding)
            .padding(.bottom, Self.settingsPageBottomPadding)
    }

    private func settingsTitle(_ title: String, help: String? = nil) -> some View {
        HStack(spacing: 5) {
            Text(title)

            if let help {
                QuickInfoIcon(text: help)
            }
        }
        .font(.system(size: 12, weight: .semibold))
        .foregroundColor(.secondary)
    }

    private func settingsRow<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        return HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: Self.settingsLabelWidth, alignment: .trailing)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func languageMenuPicker<Option: LanguageMenuOption>(
        selection: Binding<Option>,
        options: [Option],
        width: CGFloat
    ) -> some View {
        Picker("", selection: selection) {
            ForEach(options) { option in
                Text(option.menuTitle).tag(option)
            }
        }
        .labelsHidden()
        .id(model.selectedLanguage)
        .pickerStyle(.menu)
        .frame(width: width, alignment: .trailing)
    }

    private func settingsSection<Content: View>(
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 0) {
            content()
        }
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private func settingsListRow<Content: View>(
        _ title: String,
        help: String? = nil,
        height: CGFloat? = 48,
        labelWidth: CGFloat? = nil,
        contentAlignment: Alignment = .trailing,
        @ViewBuilder trailing: () -> Content
    ) -> some View {
        let resolvedLabelWidth = labelWidth ?? Self.settingsRowLabelWidth

        return HStack(spacing: 12) {
            settingsRowLabel(title, help: help)
                .frame(width: resolvedLabelWidth, alignment: .leading)
                .zIndex(2)

            trailing()
                .frame(width: Self.settingsRowContentWidth(labelWidth: resolvedLabelWidth), alignment: contentAlignment)
                .zIndex(0)
        }
        .padding(.horizontal, 14)
        .frame(height: height)
        .padding(.vertical, height == nil ? 10 : 0)
    }

    private func correctionListRow<Content: View>(
        _ title: String,
        help: String? = nil,
        height: CGFloat? = 48,
        labelWidth: CGFloat = Self.correctionLabelWidth,
        contentAlignment: Alignment = .leading,
        @ViewBuilder trailing: () -> Content
    ) -> some View {
        correctionListRow(
            height: height,
            labelWidth: labelWidth,
            contentAlignment: contentAlignment,
            label: {
                correctionRowLabel(title, help: help)
            },
            trailing: trailing
        )
    }

    private func settingsRowLabel(_ title: String, help: String? = nil) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .lineLimit(1)

            if let help {
                QuickInfoIcon(text: help)
            }

            Spacer(minLength: 0)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundColor(.primary)
    }

    private func correctionRowLabel(_ title: String, help: String? = nil, helpLink: QuickTooltipLink? = nil) -> some View {
        HStack(spacing: 5) {
            Text(title)
                .lineLimit(1)

            if let help {
                QuickInfoIcon(text: help, link: helpLink)
            }

            Spacer(minLength: 0)
        }
        .font(.system(size: 13, weight: .medium))
        .foregroundColor(.primary)
    }

    private func correctionListRow<Label: View, Content: View>(
        height: CGFloat? = 48,
        labelWidth: CGFloat = Self.correctionLabelWidth,
        contentAlignment: Alignment = .leading,
        @ViewBuilder label: () -> Label,
        @ViewBuilder trailing: () -> Content
    ) -> some View {
        let contentWidth = Self.correctionRowContentWidth(labelWidth: labelWidth)

        let rowAlignment: VerticalAlignment = height == nil ? .top : .center
        let labelTopPadding: CGFloat = height == nil ? 4 : 0

        return HStack(alignment: rowAlignment, spacing: 12) {
            label()
                .frame(width: labelWidth, alignment: .leading)
                .padding(.top, labelTopPadding)
                .zIndex(2)

            trailing()
                .frame(width: contentWidth, alignment: contentAlignment)
                .zIndex(0)
        }
        .padding(.horizontal, 14)
        .frame(height: height)
        .padding(.vertical, height == nil ? 10 : 0)
    }

    private func settingsDivider() -> some View {
        Rectangle()
            .fill(Color.primary.opacity(0.06))
            .frame(height: 1)
            .padding(.leading, 14)
            .padding(.trailing, 14)
    }

    private func compactSettingsRow<Content: View>(
        _ label: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Text(label)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
                .frame(width: Self.settingsLabelWidth, alignment: .trailing)

            content()
                .frame(width: Self.settingsContentWidth, alignment: .leading)
        }
    }

    fileprivate static let panelWidth: CGFloat = 480
    fileprivate static let panelHeight: CGFloat = 440
    private static let settingsPageTopPadding: CGFloat = 18
    private static let settingsPageBottomPadding: CGFloat = 22
    private static let settingsLabelWidth: CGFloat = 90
    private static let settingsContentWidth: CGFloat = 320
    private static let settingsGroupWidth: CGFloat = settingsLabelWidth + 12 + settingsContentWidth
    private static let settingsScrollContentTrailingPadding: CGFloat = 18
    private static let settingsScrollContentWidth: CGFloat = settingsGroupWidth + settingsScrollContentTrailingPadding
    private static let settingsPageLeadingPadding: CGFloat = (panelWidth - settingsGroupWidth) / 2
    private static let settingsPageTrailingPadding: CGFloat = panelWidth - settingsPageLeadingPadding - settingsScrollContentWidth
    private static let settingsGroupSpacing: CGFloat = 10
    private static let settingsRowLabelWidth: CGFloat = 112
    private static let settingsRowContentWidth: CGFloat = settingsGroupWidth - 28 - 12 - settingsRowLabelWidth
    private static let correctionLabelWidth: CGFloat = 104
    private static let correctionContentWidth: CGFloat = settingsGroupWidth - 28 - 12 - correctionLabelWidth
    private static let localModelActionColumnWidth = SettingsPanelLayoutMetrics.localModelActionColumnWidth
    private static let localModelDownloadAccessoryWidth = SettingsPanelLayoutMetrics.localModelDownloadAccessoryWidth
    private static let localModelProgressAccessoryWidth: CGFloat = 28
    private static let localModelActivityAccessoryWidth: CGFloat = 110
    private static let localModelProgressTextWidth: CGFloat = 68
    private static let disabledFeatureOpacity: CGFloat = 0.45

    private static func settingsRowContentWidth(labelWidth: CGFloat) -> CGFloat {
        settingsGroupWidth - 28 - 12 - labelWidth
    }

    private static func correctionRowContentWidth(labelWidth: CGFloat) -> CGFloat {
        settingsGroupWidth - 28 - 12 - labelWidth
    }
}

private struct ASRProviderSelectionMenu: View {
    let selection: ASRProviderSelection
    let loginStatuses: [ASRProvider: LoginStatus]
    let onSelectionChanged: (ASRProviderSelection) -> Void
    @State private var isPresented = false
    @State private var hoveredProvider: ASRProvider?

    var body: some View {
        Button {
            isPresented.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(selection.displayName)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .semibold))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            VStack(spacing: 2) {
                ForEach(ASRProvider.allCases) { provider in
                    providerRow(provider)
                }
            }
            .padding(8)
            .frame(width: 248)
        }
        .accessibilityLabel(L10n.text(en: "Recognition routes", zh: "识别渠道"))
        .accessibilityValue(selection.displayName)
    }

    private func providerRow(_ provider: ASRProvider) -> some View {
        let isSelected = selection.providers.contains(provider)
        let isEnabled = !(selection.providers.count == 1 && isSelected)
        let isHealthy = providerStatusIsHealthy(provider)

        return Button {
            toggle(provider)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "checkmark")
                    .font(.system(size: 13, weight: .semibold))
                    .frame(width: 16)
                    .opacity(isSelected ? 1 : 0)

                Text(provider.displayName)
                    .foregroundColor(isEnabled ? .primary : .secondary)

                Spacer(minLength: 12)

                Image(systemName: isHealthy
                    ? "checkmark.circle.fill"
                    : "exclamationmark.triangle.fill")
                    .foregroundColor(
                        isEnabled
                            ? (isHealthy ? .green : .orange)
                            : .secondary
                    )
                    .help(providerStatusText(provider))
            }
            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusable(false)
        .disabled(!isEnabled)
        .background(
            hoveredProvider == provider
                ? Color.primary.opacity(0.08)
                : Color.clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
        .padding(.horizontal, 6)
        .onHover { isHovered in
            hoveredProvider = isHovered ? provider : nil
        }
        .accessibilityLabel(provider.displayName)
        .accessibilityValue(
            L10n.text(
                en: "\(isSelected ? "Selected" : "Not selected"), \(providerStatusText(provider))",
                zh: "\(isSelected ? "已选中" : "未选中")，\(providerStatusText(provider))"
            )
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func toggle(_ provider: ASRProvider) {
        var providers = selection.providers
        if providers.contains(provider) {
            guard providers.count > 1 else { return }
            providers.remove(provider)
        } else {
            providers.insert(provider)
        }
        onSelectionChanged(ASRProviderSelection(providers))
    }

    private func providerStatusText(_ provider: ASRProvider) -> String {
        switch provider {
        case .android:
            L10n.text(en: "Automatic", zh: "自动")
        case .web, .bageshuo, .chatterfly:
            loginStatuses[provider] == .loggedIn
                ? L10n.text(en: "Logged in", zh: "已登录")
                : L10n.text(en: "Not logged in", zh: "未登录")
        }
    }

    private func providerStatusIsHealthy(_ provider: ASRProvider) -> Bool {
        provider == .android || loginStatuses[provider] == .loggedIn
    }
}

private struct LocalModelListSectionView: View {
    @ObservedObject var model: SettingsPanelModel
    @ObservedObject var localLLMDownloadManager: LocalLLMDownloadManager
    let deletingLocalModels: Set<LocalLLMModel>
    let validatingLocalModels: Set<LocalLLMModel>
    let isAddingLocalModel: Bool
    let onAddFolder: () -> Void
    let onSelectModel: (LocalLLMModel) -> Void
    let onDeleteModel: (LocalLLMModel) -> Void
    let onRemoveModel: (LocalLLMModel) -> Void
    let onValidateModel: (LocalLLMModel) -> Void
    let onDismissToast: () -> Void
    let onPresentToast: (String, SettingsToastKind) -> Void

    @State private var activeDownloadingModels: Set<LocalLLMModel> = []

    var body: some View {
        let localModels = model.allLocalModels
        let downloadedIDs = model.downloadedLocalModelIDs
        let downloadedCount = downloadedIDs.count

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(L10n.text(en: "Models", zh: "模型"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(.primary)
                    .lineLimit(1)

                Spacer(minLength: 8)

                if isAddingLocalModel {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 16, height: 16)
                }

                Button(action: onAddFolder) {
                    Image(systemName: "plus")
                        .font(.system(size: 13, weight: .semibold))
                        .frame(width: 24, height: 24)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .disabled(isAddingLocalModel)
                .help(L10n.text(
                    en: "Add a local MLX folder with config, tokenizer, and safetensors files.",
                    zh: "添加包含 config、tokenizer 和 safetensors 文件的本地 MLX 文件夹。"
                ))
            }
            .padding(.horizontal, 14)
            .padding(.top, 10)
            .padding(.bottom, 2)

            VStack(spacing: 0) {
                ForEach(localModels) { localModel in
                    let isDownloaded = downloadedIDs.contains(localModel.id)
                    localModelRow(
                        localModel,
                        isDownloaded: isDownloaded,
                        downloadedCount: downloadedCount
                    )
                    if localModel != localModels.last {
                        Rectangle()
                            .fill(Color.primary.opacity(0.06))
                            .frame(height: 1)
                            .padding(.leading, 40)
                            .padding(.trailing, 10)
                    }
                }
            }
        }
        .onReceive(localLLMDownloadManager.$downloadStates) { states in
            var currentDownloading = Set<LocalLLMModel>()
            for (localModel, state) in states {
                if case .downloading = state {
                    currentDownloading.insert(localModel)
                }
            }
            let finishedOrCleared = activeDownloadingModels.subtracting(currentDownloading)
            activeDownloadingModels = currentDownloading
            if !finishedOrCleared.isEmpty {
                model.refreshLocalModelStatus()
            }
        }
        .onReceive(localLLMDownloadManager.$downloadErrors) { errors in
            guard let failedModel = errors.keys.first,
                  let message = errors[failedModel] else { return }
            onPresentToast(L10n.text(en: "Download failed: \(message)", zh: "下载失败：\(message)"), .error)
            localLLMDownloadManager.clearError(failedModel)
            model.refreshLocalModelStatus()
        }
    }

    private func localModelRow(
        _ localModel: LocalLLMModel,
        isDownloaded: Bool,
        downloadedCount: Int
    ) -> some View {
        let isSelected = model.selectedLocalLLMModel == localModel
        let isDeleting = deletingLocalModels.contains(localModel)
        let downloadState = localLLMDownloadManager.downloadStates[localModel]
        let isDownloading: Bool = {
            if case .downloading = downloadState { return true }
            return false
        }()

        return HStack(spacing: 8) {
            Button {
                onSelectModel(localModel)
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundColor(isSelected ? .accentColor : .secondary)
                        .frame(width: 22, height: 22)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(localModel.displayName)
                            .font(.system(size: 13))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                            .help(localModel.displayName)

                        Text(localModelSubtitleText(localModel, downloadState: downloadState))
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }

                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .frame(maxWidth: .infinity, alignment: .leading)
            .help(L10n.text(en: "Use \(localModel.displayName) for final processing", zh: "使用 \(localModel.displayName) 进行最终处理"))

            if case .downloading(_, let progress) = downloadState {
                downloadingModelAccessory(localModel, progress: progress)
            } else if case .failed(let message) = downloadState {
                failedDownloadAccessory(localModel, message: message)
            } else if isDeleting {
                localModelDeletingView
            } else if localModel.isLocalDirectoryModel {
                localDirectoryModelAccessory(localModel, isDownloaded: isDownloaded)
            } else if isDownloaded {
                downloadedModelAccessory(
                    localModel,
                    isDownloaded: isDownloaded,
                    isDownloading: isDownloading,
                    isDeleting: isDeleting,
                    downloadedCount: downloadedCount
                )
            } else {
                Button {
                    onDismissToast()
                    localLLMDownloadManager.startDownload(localModel)
                } label: {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.accentColor)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .focusable(false)
                .frame(width: SettingsPanelLayoutMetrics.localModelActionColumnWidth, alignment: .trailing)
                .help(L10n.text(en: "Download \(localModel.displayName)", zh: "下载 \(localModel.displayName)"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .contentShape(Rectangle())
    }

    private func localModelDetailText(_ localModel: LocalLLMModel) -> String {
        switch localModel.detailText {
        case "Fastest · smallest":
            L10n.text(en: "Fastest · smallest", zh: "最快 · 最小")
        case "Fast · sharper":
            L10n.text(en: "Fast · sharper", zh: "快速 · 更清晰")
        case "Balanced quality":
            L10n.text(en: "Balanced quality", zh: "质量均衡")
        case "Best quality":
            L10n.text(en: "Best quality", zh: "最佳质量")
        case "English · ASR cleanup":
            L10n.text(en: "English · ASR cleanup", zh: "英文 · ASR 清理")
        case "Chinese · reasoning":
            L10n.text(en: "Chinese · reasoning", zh: "中文 · 推理")
        case "Chinese · quality":
            L10n.text(en: "Chinese · quality", zh: "中文 · 质量")
        case "Local MLX model":
            L10n.text(en: "Local MLX model", zh: "本地 MLX 模型")
        default:
            localModel.detailText
        }
    }

    private func localModelDownloadSizeText(_ localModel: LocalLLMModel) -> String {
        localModel.downloadSizeText == "Local Folder"
            ? L10n.text(en: "Local Folder", zh: "本地文件夹")
            : localModel.downloadSizeText
    }

    private func localModelSubtitleText(_ localModel: LocalLLMModel, downloadState: LocalLLMDownloadState?) -> String {
        if case .failed = downloadState {
            return L10n.text(en: "Download failed · Click retry", zh: "下载失败 · 点击重试")
        }
        return "\(localModelDetailText(localModel)) · \(localModelDownloadSizeText(localModel))"
    }

    private func downloadedModelAccessory(
        _ selectedModel: LocalLLMModel,
        isDownloaded: Bool,
        isDownloading: Bool,
        isDeleting: Bool,
        downloadedCount: Int
    ) -> some View {
        let canDelete = SettingsPanelView.canDeleteLocalModel(
            selectedModel,
            correctionBackend: model.correctionBackend,
            localPostProcessingEnabled: model.localPostProcessingEnabled,
            isDownloaded: isDownloaded,
            isDownloading: isDownloading,
            isDeleting: isDeleting,
            isValidating: !validatingLocalModels.isEmpty,
            downloadedCount: downloadedCount
        )
        return HStack(spacing: 2) {
            localModelValidationAccessory(selectedModel, isDownloaded: isDownloaded)

            Button {
                onDeleteModel(selectedModel)
            } label: {
                Image(systemName: "trash")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(canDelete ? .secondary : .secondary.opacity(0.45))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(!canDelete)
            .help(SettingsPanelView.deleteHelpText(
                for: selectedModel,
                correctionBackend: model.correctionBackend,
                localPostProcessingEnabled: model.localPostProcessingEnabled,
                validatingModel: validatingLocalModels.first,
                downloadedCount: downloadedCount
            ))
        }
        .frame(width: SettingsPanelLayoutMetrics.localModelActionColumnWidth, alignment: .trailing)
    }

    private func localDirectoryModelAccessory(
        _ selectedModel: LocalLLMModel,
        isDownloaded: Bool
    ) -> some View {
        HStack(spacing: isDownloaded ? 2 : 6) {
            if !isDownloaded {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(.orange)
                    .frame(width: 28, height: 28)
                    .help(L10n.text(en: "Local model folder is missing required files", zh: "本地模型文件夹缺少必要文件"))
            } else {
                localModelValidationAccessory(selectedModel, isDownloaded: isDownloaded)
            }

            Button {
                onRemoveModel(selectedModel)
            } label: {
                Image(systemName: "xmark.circle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundColor(validatingLocalModels.isEmpty ? .secondary : .secondary.opacity(0.45))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(!validatingLocalModels.isEmpty)
            .help(removeLocalModelHelpText(for: selectedModel))
        }
        .frame(width: SettingsPanelLayoutMetrics.localModelActionColumnWidth, alignment: .trailing)
    }

    private func removeLocalModelHelpText(for selectedModel: LocalLLMModel) -> String {
        if let validatingModel = validatingLocalModels.first {
            return L10n.text(en: "Finish validating \(validatingModel.displayName) before removing a model.", zh: "请等待 \(validatingModel.displayName) 验证完成后，再移除模型。")
        }
        return L10n.text(en: "Remove \(selectedModel.displayName) from the model list", zh: "从模型列表中移除 \(selectedModel.displayName)")
    }

    @ViewBuilder
    private func localModelValidationAccessory(
        _ selectedModel: LocalLLMModel,
        isDownloaded: Bool
    ) -> some View {
        if validatingLocalModels.contains(selectedModel) {
            ProgressView()
                .controlSize(.small)
                .frame(width: 28, height: 28)
        } else {
            let canValidate = isDownloaded && validatingLocalModels.isEmpty
            Button {
                onValidateModel(selectedModel)
            } label: {
                Image(systemName: "speedometer")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundColor(canValidate ? .secondary : .secondary.opacity(0.45))
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .disabled(!canValidate)
            .help(localModelValidationHelpText(for: selectedModel, isDownloaded: isDownloaded))
        }
    }

    private func localModelValidationHelpText(
        for selectedModel: LocalLLMModel,
        isDownloaded: Bool
    ) -> String {
        if !isDownloaded {
            return L10n.text(en: "Download \(selectedModel.displayName) before validating it.", zh: "请先下载 \(selectedModel.displayName)，再进行验证。")
        }
        if let validatingModel = validatingLocalModels.first {
            return L10n.text(en: "Finish validating \(validatingModel.displayName) before starting another model.", zh: "请等待 \(validatingModel.displayName) 验证完成后，再验证其他模型。")
        }
        return L10n.text(en: "Validate \(selectedModel.displayName)", zh: "验证 \(selectedModel.displayName)")
    }

    private var localModelDeletingView: some View {
        HStack(spacing: 6) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(.small)
                .frame(width: 28, height: 28)

            Text(L10n.text(en: "Deleting", zh: "删除中"))
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .frame(width: SettingsPanelLayoutMetrics.localModelProgressTextWidth, alignment: .leading)
        }
        .frame(width: SettingsPanelLayoutMetrics.localModelDownloadAccessoryWidth, alignment: .trailing)
    }

    private func downloadingModelAccessory(_ selectedModel: LocalLLMModel, progress: Double) -> some View {
        HStack(spacing: 2) {
            CircularDownloadProgress(progress: progress)
                .frame(width: 28, height: 28)

            Button {
                localLLMDownloadManager.cancelDownload(selectedModel)
                model.refreshLocalModelStatus()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(L10n.text(en: "Cancel download", zh: "取消下载"))
        }
        .frame(width: SettingsPanelLayoutMetrics.localModelDownloadAccessoryWidth, alignment: .trailing)
    }

    private func failedDownloadAccessory(_ selectedModel: LocalLLMModel, message: String) -> some View {
        HStack(spacing: 2) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundColor(.orange)
                .frame(width: 28, height: 28)
                .help(message)

            Button {
                onDismissToast()
                localLLMDownloadManager.startDownload(selectedModel)
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.accentColor)
                    .frame(width: 28, height: 28)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(L10n.text(en: "Retry download: \(message)", zh: "重试下载：\(message)"))
        }
        .frame(width: SettingsPanelLayoutMetrics.localModelActionColumnWidth, alignment: .trailing)
    }
}

private struct SecureCredentialField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> FocusableSecureTextField {
        let textField = FocusableSecureTextField()
        textField.delegate = context.coordinator
        textField.stringValue = text
        textField.placeholderString = placeholder
        textField.font = NSFont.systemFont(ofSize: 12)
        textField.isBordered = true
        textField.isBezeled = true
        textField.bezelStyle = .roundedBezel
        textField.drawsBackground = true
        textField.lineBreakMode = .byTruncatingMiddle
        textField.target = context.coordinator
        textField.action = #selector(Coordinator.commit(_:))
        return textField
    }

    func updateNSView(_ textField: FocusableSecureTextField, context: Context) {
        context.coordinator.text = $text
        if textField.stringValue != text {
            textField.stringValue = text
        }
        textField.placeholderString = placeholder
    }

    static func dismantleNSView(_ textField: FocusableSecureTextField, coordinator: Coordinator) {
        textField.delegate = nil
        coordinator.cleanup()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        private weak var activeTextField: NSTextField?
        private nonisolated(unsafe) var keyMonitor: Any?

        init(text: Binding<String>) {
            self.text = text
        }

        deinit {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
            }
        }

        func cleanup() {
            activeTextField = nil
            removeKeyMonitor()
        }

        func controlTextDidBeginEditing(_ notification: Notification) {
            guard let textField = notification.object as? NSTextField else { return }
            activeTextField = textField
            installKeyMonitor()
        }

        func controlTextDidChange(_ notification: Notification) {
            guard let textField = notification.object as? NSTextField else { return }
            text.wrappedValue = textField.stringValue
        }

        func controlTextDidEndEditing(_ notification: Notification) {
            if let textField = notification.object as? NSTextField {
                text.wrappedValue = textField.stringValue
            }
            activeTextField = nil
            removeKeyMonitor()
        }

        @objc func commit(_ sender: NSTextField) {
            text.wrappedValue = sender.stringValue
        }

        private func installKeyMonitor() {
            guard keyMonitor == nil else { return }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                self?.handleKeyDown(event) ?? event
            }
        }

        private func removeKeyMonitor() {
            if let keyMonitor {
                NSEvent.removeMonitor(keyMonitor)
                self.keyMonitor = nil
            }
        }

        private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command),
                  let key = event.charactersIgnoringModifiers?.lowercased(),
                  let textField = activeTextField,
                  textField.window?.firstResponder === textField.currentEditor(),
                  let editor = textField.currentEditor()
            else {
                return event
            }

            switch key {
            case "a":
                editor.selectAll(nil)
                return nil
            case "c":
                editor.copy(nil)
                return nil
            case "v":
                editor.paste(nil)
                text.wrappedValue = textField.stringValue
                return nil
            case "x":
                editor.cut(nil)
                text.wrappedValue = textField.stringValue
                return nil
            default:
                return event
            }
        }
    }
}

private final class FocusableSecureTextField: NSSecureTextField {
    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if currentEditor() == nil {
            selectText(nil)
        }
    }
}

private struct CircularDownloadProgress: View {
    let progress: Double

    private var clampedProgress: CGFloat {
        CGFloat(max(0, min(1, progress)))
    }

    var body: some View {
        ZStack {
            Circle()
                .stroke(Color.secondary.opacity(0.22), lineWidth: 1.75)

            Circle()
                .trim(from: 0, to: clampedProgress)
                .stroke(
                    Color.accentColor,
                    style: StrokeStyle(lineWidth: 1.75, lineCap: .round)
                )
                .rotationEffect(.degrees(-90))
        }
        .frame(width: 14, height: 14)
        .accessibilityLabel(L10n.text(en: "Download progress", zh: "下载进度"))
    }
}

private struct QuickTooltipLink {
    let title: String
    let url: URL
}

private struct QuickInfoIcon: View {
    let text: String
    let link: QuickTooltipLink?

    init(text: String, link: QuickTooltipLink? = nil) {
        self.text = text
        self.link = link
    }

    var body: some View {
        Image(systemName: "info.circle")
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(.secondary)
            .frame(width: 14, height: 14)
            .quickTooltip(text, link: link)
            .accessibilityLabel(L10n.text(en: "Info", zh: "说明"))
    }
}

private struct QuickTooltipModifier: ViewModifier {
    let text: String
    let link: QuickTooltipLink?
    @State private var isHovering = false
    @State private var isHoveringTooltip = false
    @State private var isPresented = false

    private var textWidth: CGFloat {
        let font = NSFont.systemFont(ofSize: Self.fontSize)
        let lines = text
            .components(separatedBy: .newlines)
            + [link?.title].compactMap { $0 }
        let naturalWidth = lines.map {
            ($0 as NSString).size(withAttributes: [.font: font]).width.rounded(.up)
        }
            .max() ?? Self.minimumTextWidth
        return min(max(naturalWidth, Self.minimumTextWidth), Self.maximumTextWidth)
    }

    func body(content: Content) -> some View {
        content
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if isPresented {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(text)
                            .font(.system(size: Self.fontSize))
                            .foregroundColor(.primary)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(width: textWidth, alignment: .leading)

                        if let link {
                            Button {
                                NSWorkspace.shared.open(link.url)
                            } label: {
                                HStack(spacing: 4) {
                                    Text(link.title)

                                    Image(systemName: "arrow.up.right")
                                        .font(.system(size: 9, weight: .semibold))
                                }
                                .font(.system(size: Self.fontSize, weight: .medium))
                            }
                            .buttonStyle(.plain)
                            .foregroundColor(.accentColor)
                            .focusable(false)
                            .contentShape(Rectangle())
                            .pointingHandCursor()
                        }
                    }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 7)
                        .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.16), radius: 10, y: 5)
                        .offset(x: 16, y: -8)
                        .zIndex(100)
                        .transition(.opacity)
                        .onHover { hovering in
                            isHoveringTooltip = hovering
                            if !hovering {
                                scheduleDismiss()
                            }
                        }
                }
            }
            .zIndex(isPresented ? 100 : 0)
            .onHover { hovering in
                isHovering = hovering
                if hovering {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
                        guard isHovering else { return }
                        withAnimation(.easeOut(duration: 0.08)) {
                            isPresented = true
                        }
                    }
                } else {
                    scheduleDismiss()
                }
            }
    }

    private func scheduleDismiss() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
            guard !isHovering, !isHoveringTooltip else { return }
            withAnimation(.easeOut(duration: 0.06)) {
                isPresented = false
            }
        }
    }

    private static let fontSize: CGFloat = 11
    private static let minimumTextWidth: CGFloat = 96
    private static let maximumTextWidth: CGFloat = 260
}

private extension View {
    func quickTooltip(_ text: String, link: QuickTooltipLink? = nil) -> some View {
        modifier(QuickTooltipModifier(text: text, link: link))
    }

    func pointingHandCursor() -> some View {
        modifier(PointingHandCursorModifier())
    }
}

private struct PointingHandCursorModifier: ViewModifier {
    @State private var isPushed = false

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                if hovering, !isPushed {
                    NSCursor.pointingHand.push()
                    isPushed = true
                } else if !hovering, isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
            .onDisappear {
                if isPushed {
                    NSCursor.pop()
                    isPushed = false
                }
            }
    }
}

private struct HighlightedPromptTextEditor: NSViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator {
        Coordinator(text: $text)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = PromptScrollView()
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.verticalScrollElasticity = .none
        scrollView.horizontalScrollElasticity = .none
        scrollView.usesPredominantAxisScrolling = true

        let textView = PromptTextView(frame: .zero)
        textView.delegate = context.coordinator
        textView.drawsBackground = false
        textView.isEditable = true
        textView.isSelectable = true
        textView.isRichText = false
        textView.allowsUndo = true
        textView.font = NSFont.systemFont(ofSize: 12)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.textContainerInset = NSSize(width: 6, height: 6)
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: 0,
            height: CGFloat.greatestFiniteMagnitude
        )
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isContinuousSpellCheckingEnabled = false

        scrollView.documentView = textView
        context.coordinator.applyText(text, to: textView)

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.text = $text
        guard let textView = scrollView.documentView as? NSTextView else {
            return
        }
        context.coordinator.applyText(text, to: textView)
    }

    static func dismantleNSView(_ scrollView: NSScrollView, coordinator: Coordinator) {
        if let textView = scrollView.documentView as? NSTextView {
            textView.delegate = nil
        }
        coordinator.cancelPendingHighlighting()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        private var isApplyingHighlight = false
        private nonisolated(unsafe) var highlightTask: Task<Void, Never>?

        init(text: Binding<String>) {
            self.text = text
        }

        deinit {
            highlightTask?.cancel()
        }

        func cancelPendingHighlighting() {
            highlightTask?.cancel()
            highlightTask = nil
        }

        func textDidChange(_ notification: Notification) {
            guard !isApplyingHighlight,
                  let textView = notification.object as? NSTextView else {
                return
            }

            text.wrappedValue = textView.string
            scheduleHighlighting(for: textView)
        }

        func applyText(_ newText: String, to textView: NSTextView) {
            guard textView.string != newText else {
                return
            }

            cancelPendingHighlighting()
            let selectedRanges = textView.selectedRanges
            isApplyingHighlight = true
            textView.string = newText
            restoreSelection(selectedRanges, in: textView)
            isApplyingHighlight = false
            applyHighlighting(to: textView)
        }

        private func scheduleHighlighting(for textView: NSTextView) {
            highlightTask?.cancel()
            highlightTask = Task { @MainActor [weak self, weak textView] in
                try? await Task.sleep(for: .milliseconds(130))
                guard !Task.isCancelled, let self, let textView else { return }
                self.highlightTask = nil
                self.applyHighlighting(to: textView)
            }
        }

        private func applyHighlighting(to textView: NSTextView) {
            guard !isApplyingHighlight,
                  let textStorage = textView.textStorage else {
                return
            }

            let selectedRanges = textView.selectedRanges
            isApplyingHighlight = true

            textStorage.beginEditing()
            let fullRange = NSRange(location: 0, length: textStorage.length)
            if fullRange.length > 0 {
                textStorage.setAttributes(Self.baseAttributes, range: fullRange)
                highlightTemplateTags(in: textStorage)
            }
            textStorage.endEditing()

            textView.typingAttributes = Self.baseAttributes
            restoreSelection(selectedRanges, in: textView)
            isApplyingHighlight = false
        }

        private func highlightTemplateTags(in textStorage: NSTextStorage) {
            let fullRange = NSRange(location: 0, length: textStorage.length)
            Self.variablePattern?.enumerateMatches(in: textStorage.string, range: fullRange) { result, _, _ in
                guard let range = result?.range else { return }
                textStorage.addAttributes(Self.variableAttributes, range: range)
            }
            Self.controlPattern?.enumerateMatches(in: textStorage.string, range: fullRange) { result, _, _ in
                guard let range = result?.range else { return }
                textStorage.addAttributes(Self.controlAttributes, range: range)
            }
        }

        private func restoreSelection(_ selectedRanges: [NSValue], in textView: NSTextView) {
            let maxLength = (textView.string as NSString).length
            let validRanges = selectedRanges.map { selectedRange in
                let range = selectedRange.rangeValue
                let location = min(range.location, maxLength)
                let length = min(range.length, max(0, maxLength - location))
                return NSValue(range: NSRange(location: location, length: length))
            }

            if !validRanges.isEmpty {
                textView.selectedRanges = validRanges
            }
        }

        private static let variablePattern = try? NSRegularExpression(
            pattern: #"\{\{\s*(original|selected_text|translation_language|vocabularies|vocabulary_reference|recent_dictation_context|punctuation_style|punctuation_instruction|remove_filler_words|soften_emotional_language|output_style_instruction|environment_context|active_app_bundle_id|user_identity)\s*\}\}"#
        )

        private static let controlPattern = try? NSRegularExpression(
            pattern: #"\{\{\s*(#if\s+(original|selected_text|translation_language|vocabularies|vocabulary_reference|recent_dictation_context|punctuation_style|punctuation_instruction|remove_filler_words|soften_emotional_language|output_style_instruction|environment_context|active_app_bundle_id|user_identity)(\s*==\s*"[^"]*")?|else|/if)\s*\}\}"#
        )

        private static let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12),
            .foregroundColor: NSColor.labelColor
        ]

        private static let variableAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.controlAccentColor,
            .backgroundColor: NSColor.controlAccentColor.withAlphaComponent(0.12)
        ]

        private static let controlAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.systemPurple,
            .backgroundColor: NSColor.systemPurple.withAlphaComponent(0.10)
        ]
    }
}

private struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var rowSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        let maxWidth = proposal.width ?? .greatestFiniteMagnitude
        let result = layout(subviews: subviews, maxWidth: maxWidth)
        return result.size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let result = layout(subviews: subviews, maxWidth: bounds.width)
        for placement in result.placements {
            subviews[placement.index].place(
                at: CGPoint(x: bounds.minX + placement.origin.x, y: bounds.minY + placement.origin.y),
                proposal: ProposedViewSize(placement.size)
            )
        }
    }

    private func layout(
        subviews: Subviews,
        maxWidth: CGFloat
    ) -> (placements: [Placement], size: CGSize) {
        var placements: [Placement] = []
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var contentWidth: CGFloat = 0

        for index in subviews.indices {
            let size = subviews[index].sizeThatFits(.unspecified)
            if x > 0, x + size.width > maxWidth {
                y += rowHeight + rowSpacing
                x = 0
                rowHeight = 0
            }

            placements.append(Placement(index: index, origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            contentWidth = max(contentWidth, x - spacing)
        }

        let contentHeight = placements.isEmpty ? 0 : y + rowHeight
        return (placements, CGSize(width: min(contentWidth, maxWidth), height: contentHeight))
    }

    private struct Placement {
        let index: Int
        let origin: CGPoint
        let size: CGSize
    }
}

private struct VocabularyChip: View {
    let title: String
    let aliases: [String]
    let isAutoLearned: Bool
    let onEdit: () -> Void
    let onRemove: () -> Void

    private var tooltipText: String {
        if aliases.isEmpty {
            return L10n.text(
                en: "\(title) — Click to add misrecognition aliases",
                zh: "\(title) — 点击添加常见误识别"
            )
        }
        return L10n.text(
            en: "\(title) (aliases: \(aliases.joined(separator: ", "))) — Click to edit",
            zh: "\(title)（常见误识别：\(aliases.joined(separator: "、"))）— 点击编辑"
        )
    }

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onEdit) {
                HStack(spacing: 4) {
                    if isAutoLearned {
                        Image(systemName: "sparkles")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundColor(.accentColor)
                    }

                    Text(title)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundColor(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    if !aliases.isEmpty {
                        Text("+\(aliases.count)")
                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                            .foregroundColor(.secondary)
                    }
                }
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(tooltipText)

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundColor(.secondary)
                    .frame(width: 12, height: 12)
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help(L10n.text(en: "Remove vocabulary", zh: "移除词条"))
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .frame(maxWidth: 186)
        .frame(height: 24)
        .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .stroke(Color.primary.opacity(0.10), lineWidth: 1)
        )
    }
}

private struct ResizablePromptTextEditor: View {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var isResizing: Bool
    let width: CGFloat
    let placeholder: String
    @State private var dragStartHeight: CGFloat?

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .topLeading) {
                HighlightedPromptTextEditor(text: $text)
                    .frame(height: height)

                if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, !placeholder.isEmpty {
                    Text(placeholder)
                        .font(.system(size: 12))
                        .foregroundColor(.secondary.opacity(0.58))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 6)
                        .frame(width: width, height: height, alignment: .topLeading)
                        .clipped()
                        .allowsHitTesting(false)
                }
            }

            resizeHandle
        }
        .frame(width: width)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
        )
    }

    private var resizeHandle: some View {
        ZStack {
            Capsule()
                .fill(Color.secondary.opacity(0.42))
                .frame(width: 28, height: 3)
        }
        .frame(maxWidth: .infinity)
        .frame(height: 12)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 1)
                .onChanged { value in
                    let startHeight = dragStartHeight ?? height
                    dragStartHeight = startHeight
                    if !isResizing {
                        isResizing = true
                    }

                    let nextHeight = Self.clampedHeight(startHeight + value.translation.height)
                    if abs(height - nextHeight) >= 1 {
                        var transaction = Transaction()
                        transaction.animation = nil
                        withTransaction(transaction) {
                            height = nextHeight
                        }
                    }
                }
                .onEnded { _ in
                    dragStartHeight = nil
                    isResizing = false
                }
        )
        .help(L10n.text(en: "Drag to resize", zh: "拖动调整大小"))
    }

    private static func clampedHeight(_ value: CGFloat) -> CGFloat {
        min(max(value.rounded(), 44), 520)
    }
}

private final class PromptScrollView: NSScrollView {
    override func scrollWheel(with event: NSEvent) {
        guard isEditingDocumentView,
              canScrollDocument(for: event) else {
            forwardScrollWheel(event)
            return
        }

        super.scrollWheel(with: event)
    }

    private var isEditingDocumentView: Bool {
        guard let firstResponder = window?.firstResponder else {
            return false
        }

        if firstResponder === documentView {
            return true
        }

        guard let responderView = firstResponder as? NSView else {
            return false
        }

        return responderView.isDescendant(of: self)
    }

    private func canScrollDocument(for event: NSEvent) -> Bool {
        guard let documentView else {
            return false
        }

        let visibleBounds = contentView.bounds
        let documentBounds = documentView.bounds
        let canScrollVertically = documentBounds.height > visibleBounds.height + 1
        let canScrollHorizontally = documentBounds.width > visibleBounds.width + 1
        let hasVerticalDelta = abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX)

        return hasVerticalDelta ? canScrollVertically : canScrollHorizontally
    }

    private func forwardScrollWheel(_ event: NSEvent) {
        if let outerScrollView {
            outerScrollView.scrollWheel(with: event)
        } else {
            nextResponder?.scrollWheel(with: event)
        }
    }

    private var outerScrollView: NSScrollView? {
        var currentView = superview
        while let view = currentView {
            if let scrollView = view as? NSScrollView {
                return scrollView
            }
            currentView = view.superview
        }
        return nil
    }
}

private final class PromptTextView: NSTextView {
    override var acceptsFirstResponder: Bool {
        true
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command),
              let key = event.charactersIgnoringModifiers?.lowercased(),
              window?.firstResponder === self else {
            return super.performKeyEquivalent(with: event)
        }

        switch key {
        case "a":
            selectAll(nil)
            return true
        case "c":
            copy(nil)
            return true
        case "v":
            paste(nil)
            return true
        case "x":
            cut(nil)
            return true
        case "z" where event.modifierFlags.contains(.shift):
            undoManager?.redo()
            return true
        case "z":
            undoManager?.undo()
            return true
        default:
            return super.performKeyEquivalent(with: event)
        }
    }
}
