import AppKit
import Foundation

final class HotkeyManager: @unchecked Sendable {
    enum HotkeyEvent: Sendable {
        case toggleRecording
        case holdRecordingStarted
        case holdRecordingEnded
        case translationRequested
        case cancel
    }

    var onHotkeyEvent: ((HotkeyEvent) -> Void)?
    var onShortcutChanged: (() -> Void)?
    var onAvailabilityChanged: ((Bool, String?) -> Void)?

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var retryTimer: Timer?
    private var retryCount = 0
    private let maxRetryCount = 30
    private var toggleTriggerDown = false
    private var holdTriggerDown = false
    private var translationTriggerDown = false
    private var toggleOtherKeyPressed = false
    private var lastToggleTime: TimeInterval = 0
    private var lastTranslationTime: TimeInterval = 0
    private let debounceInterval: TimeInterval = 0.25
    private var shouldConsumeEscape = false
    private var isShortcutHandlingSuspended = false
    private var isEventTapDisabledByApplication = false
    private(set) var isEventTapActive = false {
        didSet {
            if isEventTapActive != oldValue {
                onAvailabilityChanged?(isEventTapActive, lastEventTapError)
            }
        }
    }
    private(set) var lastEventTapError: String? {
        didSet {
            onAvailabilityChanged?(isEventTapActive, lastEventTapError)
        }
    }

    private var persistShortcuts = true

    private(set) var toggleShortcut: HotkeyShortcut? {
        didSet {
            if persistShortcuts {
                HotkeyShortcutStore.saveToggleShortcut(toggleShortcut)
            }
            onShortcutChanged?()
        }
    }

    private(set) var holdShortcut: HotkeyShortcut? {
        didSet {
            if persistShortcuts {
                HotkeyShortcutStore.saveHoldShortcut(holdShortcut)
            }
            onShortcutChanged?()
        }
    }

    private(set) var translationShortcut: HotkeyShortcut? {
        didSet {
            if persistShortcuts {
                HotkeyShortcutStore.saveTranslationShortcut(translationShortcut)
            }
            onShortcutChanged?()
        }
    }

    init() {
        toggleShortcut = HotkeyShortcutStore.loadToggleShortcut()
        holdShortcut = HotkeyShortcutStore.loadHoldShortcut()
        translationShortcut = HotkeyShortcutStore.loadTranslationShortcut()
        if let toggleShortcut, holdShortcut == toggleShortcut {
            AppLog.error("Hold shortcut duplicated toggle shortcut; clearing hold shortcut")
            holdShortcut = nil
            HotkeyShortcutStore.saveHoldShortcut(nil)
        }
        if let translationShortcut, translationShortcut == toggleShortcut || translationShortcut == holdShortcut {
            AppLog.error("Translation shortcut duplicated another shortcut; clearing translation shortcut")
            self.translationShortcut = nil
            HotkeyShortcutStore.saveTranslationShortcut(nil)
        }
        AppLog.info("HotkeyManager init toggleShortcut=\(toggleShortcut?.displayName ?? "none") holdShortcut=\(holdShortcut?.displayName ?? "none") translationShortcut=\(translationShortcut?.displayName ?? "none")")
        Self.requestAccessibilityPermission()
    }

    init(
        toggleShortcut: HotkeyShortcut?,
        holdShortcut: HotkeyShortcut?,
        translationShortcut: HotkeyShortcut?,
        persistShortcuts: Bool = false
    ) {
        self.persistShortcuts = persistShortcuts
        self.toggleShortcut = toggleShortcut
        self.holdShortcut = holdShortcut
        self.translationShortcut = translationShortcut
    }

    static func requestAccessibilityPermission() {
        let options = ["AXTrustedCheckOptionPrompt" as CFString: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func start() {
        if eventTap != nil {
            AppLog.info("Hotkey event tap already active")
            return
        }

        if tryCreateEventTap() {
            retryTimer?.invalidate()
            retryTimer = nil
            retryCount = 0
            return
        }

        Self.requestAccessibilityPermission()
        startRetryTimer()
    }

    private func tryCreateEventTap() -> Bool {
        let mask = (1 << CGEventType.flagsChanged.rawValue)
            | (1 << CGEventType.keyDown.rawValue)
            | (1 << CGEventType.keyUp.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: hotkeyCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            isEventTapActive = false
            lastEventTapError = "Accessibility permission is not active"
            AppLog.error("Hotkey event tap creation failed; accessibility permission is not active")
            return false
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        if let runLoopSource {
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
        CGEvent.tapEnable(tap: tap, enable: true)
        isEventTapActive = true
        lastEventTapError = nil
        AppLog.info("Hotkey event tap active toggleShortcut=\(toggleShortcut?.displayName ?? "none") holdShortcut=\(holdShortcut?.displayName ?? "none") translationShortcut=\(translationShortcut?.displayName ?? "none")")
        return true
    }

    private func startRetryTimer() {
        retryTimer?.invalidate()
        retryCount = 0
        retryTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] timer in
            guard let self else {
                timer.invalidate()
                return
            }

            self.retryCount += 1
            if self.tryCreateEventTap() {
                timer.invalidate()
                self.retryTimer = nil
                self.retryCount = 0
                return
            }

            if self.retryCount >= self.maxRetryCount {
                timer.invalidate()
                self.retryTimer = nil
            }
        }
    }

    func setEscapeHandlingEnabled(_ enabled: Bool) {
        shouldConsumeEscape = enabled
    }

    func setShortcutHandlingSuspended(_ suspended: Bool) {
        guard isShortcutHandlingSuspended != suspended else { return }
        isShortcutHandlingSuspended = suspended
        resetPressedState()
        AppLog.info("Hotkey shortcut handling suspended=\(suspended)")
    }

    func setEventTapEnabled(_ enabled: Bool) {
        guard let eventTap else {
            AppLog.info("Hotkey event tap enable request ignored enabled=\(enabled) reason=not_created")
            return
        }
        if enabled {
            isEventTapDisabledByApplication = false
            guard !CGEvent.tapIsEnabled(tap: eventTap) else { return }
            CGEvent.tapEnable(tap: eventTap, enable: true)
        } else {
            isEventTapDisabledByApplication = true
            guard CGEvent.tapIsEnabled(tap: eventTap) else { return }
            CGEvent.tapEnable(tap: eventTap, enable: false)
        }
        resetPressedState()
        AppLog.info("Hotkey event tap enabled=\(enabled) reason=application")
    }

    @discardableResult
    func resetShortcutToDefault() -> Bool {
        setToggleShortcut(.defaultShortcut)
    }

    @discardableResult
    func resetHoldShortcutToDefault() -> Bool {
        setHoldShortcut(.defaultHoldShortcut)
    }

    @discardableResult
    func setToggleShortcut(_ shortcut: HotkeyShortcut) -> Bool {
        guard shortcut != holdShortcut, shortcut != translationShortcut else {
            AppLog.error("Rejected duplicate toggle shortcut \(shortcut.displayName)")
            return false
        }
        toggleShortcut = shortcut
        resetPressedState()
        AppLog.info("Toggle shortcut set to \(shortcut.displayName) keyCode=\(shortcut.keyCode)")
        return true
    }

    func clearToggleShortcut() {
        toggleShortcut = nil
        resetPressedState()
        AppLog.info("Toggle shortcut cleared")
    }

    @discardableResult
    func setHoldShortcut(_ shortcut: HotkeyShortcut) -> Bool {
        guard shortcut != toggleShortcut, shortcut != translationShortcut else {
            AppLog.error("Rejected duplicate hold shortcut \(shortcut.displayName)")
            return false
        }
        holdShortcut = shortcut
        resetPressedState()
        AppLog.info("Hold shortcut set to \(shortcut.displayName) keyCode=\(shortcut.keyCode)")
        return true
    }

    func clearHoldShortcut() {
        holdShortcut = nil
        resetPressedState()
        AppLog.info("Hold shortcut cleared")
    }

    @discardableResult
    func setTranslationShortcut(_ shortcut: HotkeyShortcut) -> Bool {
        guard shortcut != toggleShortcut, shortcut != holdShortcut else {
            AppLog.error("Rejected duplicate translation shortcut \(shortcut.displayName)")
            return false
        }
        translationShortcut = shortcut
        resetPressedState()
        AppLog.info("Translation shortcut set to \(shortcut.displayName) keyCode=\(shortcut.keyCode)")
        return true
    }

    func clearTranslationShortcut() {
        translationShortcut = nil
        resetPressedState()
        AppLog.info("Translation shortcut cleared")
    }

    func handleEvent(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if isEventTapDisabledByApplication {
                DispatchQueue.main.async {
                    AppLog.info("Hotkey event tap remains disabled reason=application")
                }
                return Unmanaged.passUnretained(event)
            }
            if let eventTap {
                CGEvent.tapEnable(tap: eventTap, enable: true)
            }
            let rawType = type.rawValue
            DispatchQueue.main.async {
                AppLog.error("Hotkey event tap disabled by system; re-enabling type=\(rawType)")
            }
            return Unmanaged.passUnretained(event)
        }

        if isShortcutHandlingSuspended {
            return Unmanaged.passUnretained(event)
        }

        if type == .keyDown {
            return handleKeyDown(event)
        }

        if type == .keyUp {
            return handleKeyUp(event)
        }

        if type == .flagsChanged {
            return handleFlagsChanged(event)
        }

        return Unmanaged.passUnretained(event)
    }

    private func handleKeyDown(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        if toggleTriggerDown, let toggleShortcut, keyCode != toggleShortcut.keyCode {
            toggleOtherKeyPressed = true
        }
        if keyCode == 53, shouldConsumeEscape {
            if event.getIntegerValueField(.keyboardEventAutorepeat) == 0 {
                dispatchHotkeyEvent(.cancel)
            }
            return nil
        }

        if let holdShortcut, !holdShortcut.isModifier, keyCode == holdShortcut.keyCode {
            if !holdTriggerDown {
                holdTriggerDown = true
                dispatchHotkeyEvent(
                    .holdRecordingStarted,
                    logMessage: "Hold shortcut down shortcut=\(holdShortcut.displayName)"
                )
            }
            return nil
        }

        if let translationShortcut, !translationShortcut.isModifier, keyCode == translationShortcut.keyCode {
            if !translationTriggerDown {
                translationTriggerDown = true
                fireTranslationPressed()
            }
            return nil
        }

        guard let toggleShortcut, !toggleShortcut.isModifier, keyCode == toggleShortcut.keyCode else {
            return Unmanaged.passUnretained(event)
        }

        if !toggleTriggerDown {
            toggleTriggerDown = true
            toggleOtherKeyPressed = false
        }
        return nil
    }

    private func handleKeyUp(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        if let holdShortcut, !holdShortcut.isModifier, keyCode == holdShortcut.keyCode, holdTriggerDown {
            holdTriggerDown = false
            dispatchHotkeyEvent(
                .holdRecordingEnded,
                logMessage: "Hold shortcut up shortcut=\(holdShortcut.displayName)"
            )
            return nil
        }

        if let translationShortcut, !translationShortcut.isModifier, keyCode == translationShortcut.keyCode, translationTriggerDown {
            translationTriggerDown = false
            return nil
        }

        guard let toggleShortcut, !toggleShortcut.isModifier, keyCode == toggleShortcut.keyCode, toggleTriggerDown else {
            return Unmanaged.passUnretained(event)
        }

        toggleTriggerDown = false
        fireToggleIfCleanPress()
        return nil
    }

    private func handleFlagsChanged(_ event: CGEvent) -> Unmanaged<CGEvent>? {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)

        if let holdShortcut, holdShortcut.isModifier, keyCode == holdShortcut.keyCode {
            let isDown = holdShortcut.flagIsDown(in: event.flags)
            if isDown, !holdTriggerDown {
                holdTriggerDown = true
                dispatchHotkeyEvent(
                    .holdRecordingStarted,
                    logMessage: "Hold shortcut down shortcut=\(holdShortcut.displayName)"
                )
                return nil
            }

            if !isDown, holdTriggerDown {
                holdTriggerDown = false
                dispatchHotkeyEvent(
                    .holdRecordingEnded,
                    logMessage: "Hold shortcut up shortcut=\(holdShortcut.displayName)"
                )
                return nil
            }

            return nil
        }

        if let translationShortcut, translationShortcut.isModifier, keyCode == translationShortcut.keyCode {
            let isDown = translationShortcut.flagIsDown(in: event.flags)
            if isDown, !translationTriggerDown {
                translationTriggerDown = true
                fireTranslationPressed()
                return nil
            }

            if !isDown, translationTriggerDown {
                translationTriggerDown = false
                return nil
            }

            return nil
        }

        guard let toggleShortcut, toggleShortcut.isModifier, keyCode == toggleShortcut.keyCode else {
            return Unmanaged.passUnretained(event)
        }

        let isDown = toggleShortcut.flagIsDown(in: event.flags)
        if isDown, !toggleTriggerDown {
            toggleTriggerDown = true
            toggleOtherKeyPressed = false
            return nil
        }

        if !isDown, toggleTriggerDown {
            toggleTriggerDown = false
            fireToggleIfCleanPress()
            return nil
        }

        return nil
    }

    private func fireToggleIfCleanPress() {
        guard let toggleShortcut else { return }
        guard !toggleOtherKeyPressed else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastToggleTime > debounceInterval {
            lastToggleTime = now
            let displayName = toggleShortcut.displayName
            guard onHotkeyEvent != nil else {
                DispatchQueue.main.async {
                    AppLog.error("Hotkey toggle dropped: no handler shortcut=\(displayName)")
                }
                return
            }
            dispatchHotkeyEvent(
                .toggleRecording,
                logMessage: "Hotkey toggle fired shortcut=\(displayName) handler=true"
            )
        }
    }

    private func fireTranslationPressed() {
        guard let translationShortcut else { return }
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastTranslationTime > debounceInterval {
            lastTranslationTime = now
            let displayName = translationShortcut.displayName
            guard onHotkeyEvent != nil else {
                DispatchQueue.main.async {
                    AppLog.error("Hotkey translation dropped: no handler shortcut=\(displayName)")
                }
                return
            }
            dispatchHotkeyEvent(
                .translationRequested,
                logMessage: "Hotkey translation requested shortcut=\(displayName) handler=true"
            )
        }
    }

    /// Always dispatch hotkey actions asynchronously so the CGEventTap callback
    /// returns immediately without blocking WindowServer input delivery.
    private func dispatchHotkeyEvent(_ event: HotkeyEvent, logMessage: String? = nil) {
        DispatchQueue.main.async { [weak self] in
            if let logMessage {
                AppLog.info(logMessage)
            }
            self?.onHotkeyEvent?(event)
        }
    }

    private func resetPressedState() {
        toggleTriggerDown = false
        holdTriggerDown = false
        translationTriggerDown = false
        toggleOtherKeyPressed = false
    }
}

private func hotkeyCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let manager = Unmanaged<HotkeyManager>.fromOpaque(userInfo).takeUnretainedValue()
    return manager.handleEvent(type: type, event: event)
}
