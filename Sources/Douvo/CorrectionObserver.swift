import AppKit
import ApplicationServices
import Foundation

private final class CorrectionObserverCallbackToken: @unchecked Sendable {
    let sessionID: UUID

    init(sessionID: UUID) {
        self.sessionID = sessionID
    }
}

private func correctionAXObserverCallback(
    _ observer: AXObserver,
    _ element: AXUIElement,
    _ notification: CFString,
    _ refcon: UnsafeMutableRawPointer?
) {
    guard let refcon else { return }
    let token = Unmanaged<CorrectionObserverCallbackToken>.fromOpaque(refcon).takeUnretainedValue()
    let sessionID = token.sessionID
    let notificationName = notification as String
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            CorrectionObserver.shared.handleAXNotification(notificationName, sessionID: sessionID)
        }
    }
}

private func correctionEnterKeyCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard type == .keyDown, let userInfo else {
        return Unmanaged.passUnretained(event)
    }

    let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
    guard keyCode == 36 || keyCode == 76 else {
        return Unmanaged.passUnretained(event)
    }

    let blockedModifiers: CGEventFlags = [.maskShift, .maskAlternate, .maskControl]
    guard event.flags.intersection(blockedModifiers).isEmpty else {
        return Unmanaged.passUnretained(event)
    }

    let token = Unmanaged<CorrectionObserverCallbackToken>.fromOpaque(userInfo).takeUnretainedValue()
    let sessionID = token.sessionID
    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            CorrectionObserver.shared.handleReturnKeyPressed(sessionID: sessionID)
        }
    }
    return Unmanaged.passUnretained(event)
}

@MainActor
final class CorrectionObserver {
    static let shared = CorrectionObserver()

    private static let axManualAccessibilityAttribute = "AXManualAccessibility" as CFString
    private static let initialBaselineDelay: TimeInterval = 0.25
    private static let retryBaselineAdditionalDelay: TimeInterval = 0.50
    private static let normalPollInterval: TimeInterval = 1.0
    private static let fastPollInterval: TimeInterval = 0.35
    private static let idleSettleDelay: TimeInterval = 3.5
    private static let maxSessionTimeout: TimeInterval = 35.0
    private static let windowContextRadiusUTF16 = 300
    private static let maxWindowLengthUTF16 = 1200
    private static let maxFullValueCharacters = 8000

    private static let ignoredTerminalBundleIDs: Set<String> = [
        "com.apple.Terminal",
        "com.googlecode.iterm2",
        "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty",
        "org.alacritty",
        "dev.warp.Warp-Stable",
        "com.github.wez.wezterm",
        "com.raphaelamorim.rio"
    ]

    private static let electronChromiumBundleIDs: Set<String> = [
        "com.microsoft.VSCode",
        "com.todesktop.230313mzl4w4u92",
        "com.tinyspeck.slackmacgap",
        "com.google.Chrome",
        "com.anthropic.claudefordesktop",
        "com.electron.lark",
        "com.bytedance.lark",
        "com.figma.Desktop",
        "md.obsidian",
        "notion.id"
    ]

    private static let sensitiveRoles: Set<String> = [
        "AXSecureTextField",
        "AXProtectedContent"
    ]

    private enum TextReadMode {
        case windowed(windowStartUTF16: Int, maxLengthUTF16: Int)
        case fullValue
    }

    private struct TextReadResult {
        let text: String
        let mode: TextReadMode
        let insertionRangeUTF16: NSRange?
    }

    private final class ObservationSession {
        let sessionID = UUID()
        let callbackToken: CorrectionObserverCallbackToken
        let insertedText: String
        let appName: String
        let appBundleID: String
        let pid: pid_t
        let appElement: AXUIElement
        let targetHint: TextInputFocusCheck.EditableTarget?
        let onCaptured: (CapturedCorrectionEdit) -> Void

        var element: AXUIElement?
        var baselineText: String?
        var latestIntactText: String?
        var lastSampledText: String?
        var insertionRangeUTF16: NSRange?
        var readMode: TextReadMode?
        var hasDetectedEdit = false
        var isFastPolling = false
        var modifiedManualAccessibility = false

        var baselineWorkItem: DispatchWorkItem?
        var axObserver: AXObserver?
        var axObserverRegisteredElement: AXUIElement?
        var axObserverAddedToRunLoop = false
        var workspaceObserver: NSObjectProtocol?
        var eventTap: CFMachPort?
        var eventTapRunLoopSource: CFRunLoopSource?
        var pollTimer: Timer?
        var settleTimer: Timer?
        var timeoutTimer: Timer?

        init(
            insertedText: String,
            appName: String,
            appBundleID: String,
            pid: pid_t,
            appElement: AXUIElement,
            targetHint: TextInputFocusCheck.EditableTarget?,
            onCaptured: @escaping (CapturedCorrectionEdit) -> Void
        ) {
            self.callbackToken = CorrectionObserverCallbackToken(sessionID: self.sessionID)
            self.insertedText = insertedText
            self.appName = appName
            self.appBundleID = appBundleID
            self.pid = pid
            self.appElement = appElement
            self.targetHint = targetHint
            self.onCaptured = onCaptured
        }
    }

    private(set) var isObserving: Bool = false
    private var activeSession: ObservationSession?

    private init() {}

    func startObserving(
        insertedText: String,
        target: TextInputFocusCheck.EditableTarget?,
        appName: String,
        appBundleID: String,
        isSelectionEditing: Bool,
        onCaptured: @escaping (CapturedCorrectionEdit) -> Void
    ) {
        cancelActiveObservation(commitIfPossible: true)

        guard AutoVocabularySettingsStore.enabled else { return }
        guard !isSelectionEditing else { return }
        guard AXIsProcessTrusted() else { return }

        let trimmedInserted = insertedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedInserted.count >= 2, insertedText.count <= 600 else { return }

        if let target, Self.isSensitive(role: target.role, subrole: target.subrole) {
            return
        }

        if !appBundleID.isEmpty, Self.ignoredTerminalBundleIDs.contains(appBundleID) {
            return
        }

        let resolvedPID: pid_t
        if let target {
            resolvedPID = target.pid
        } else if let frontmost = NSWorkspace.shared.frontmostApplication {
            resolvedPID = frontmost.processIdentifier
        } else {
            return
        }

        let appElement = AXUIElementCreateApplication(resolvedPID)
        TextInputFocusCheck.applyMessagingTimeout(appElement)

        let session = ObservationSession(
            insertedText: insertedText,
            appName: appName,
            appBundleID: appBundleID,
            pid: resolvedPID,
            appElement: appElement,
            targetHint: target,
            onCaptured: onCaptured
        )

        activeSession = session
        isObserving = true

        scheduleBaselineCapture(for: session, delay: Self.initialBaselineDelay, isRetry: false)
    }

    func cancelActiveObservation(commitIfPossible: Bool) {
        finalizeAndCleanup(commitIfPossible: commitIfPossible)
    }

    fileprivate func handleAXNotification(_ notificationName: String, sessionID: UUID) {
        guard let session = activeSession, session.sessionID == sessionID else { return }
        if notificationName == kAXValueChangedNotification {
            sampleCurrentText(for: session)
        } else if notificationName == kAXFocusedUIElementChangedNotification {
            sampleCurrentText(for: session)
            guard let active = activeSession, active.sessionID == sessionID else { return }
            if active.hasDetectedEdit, let observedElement = active.element {
                var focusedRef: CFTypeRef?
                let status = AXUIElementCopyAttributeValue(
                    active.appElement,
                    kAXFocusedUIElementAttribute as CFString,
                    &focusedRef
                )
                if status == .success,
                   let focusedRef,
                   CFGetTypeID(focusedRef) == AXUIElementGetTypeID(),
                   !CFEqual(focusedRef, observedElement)
                {
                    finalizeAndCleanup(commitIfPossible: true)
                }
            }
        }
    }

    fileprivate func handleReturnKeyPressed(sessionID: UUID) {
        guard let session = activeSession, session.sessionID == sessionID else { return }
        if let element = session.element,
           let baselineText = session.baselineText,
           let read = readWindowedText(from: element, insertedText: session.insertedText, existingMode: session.readMode)
        {
            if CorrectionDiffFilter.isFieldIntact(
                baselineText: baselineText,
                latestText: read.text,
                insertedText: session.insertedText
            ) {
                session.latestIntactText = read.text
            }
        }
        finalizeAndCleanup(commitIfPossible: true)
    }

    private func scheduleBaselineCapture(
        for session: ObservationSession,
        delay: TimeInterval,
        isRetry: Bool
    ) {
        session.baselineWorkItem?.cancel()
        let sessionID = session.sessionID
        let workItem = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                self?.attemptBaselineCapture(sessionID: sessionID, isRetry: isRetry)
            }
        }
        session.baselineWorkItem = workItem
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: workItem)
    }

    private func attemptBaselineCapture(sessionID: UUID, isRetry: Bool) {
        guard let session = activeSession, session.sessionID == sessionID else { return }

        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == session.pid else {
            finalizeAndCleanup(commitIfPossible: false)
            return
        }

        if Self.electronChromiumBundleIDs.contains(session.appBundleID) {
            enableManualAccessibilityIfNeeded(for: session)
        }

        var candidateElement = resolveObservedElement(for: session)
        if candidateElement == nil && !session.modifiedManualAccessibility {
            enableManualAccessibilityIfNeeded(for: session)
            candidateElement = resolveObservedElement(for: session)
        }

        guard var element = candidateElement else {
            if !isRetry {
                scheduleBaselineCapture(for: session, delay: Self.retryBaselineAdditionalDelay, isRetry: true)
            } else {
                finalizeAndCleanup(commitIfPossible: false)
            }
            return
        }

        TextInputFocusCheck.applyMessagingTimeout(element)
        let attrs = TextInputFocusCheck.readBatchedFocusAttributes(in: element)
        if Self.isSensitive(role: attrs.role, subrole: attrs.subrole) {
            finalizeAndCleanup(commitIfPossible: false)
            return
        }

        var baselineRead = readWindowedText(
            from: element,
            insertedText: session.insertedText,
            existingMode: nil
        )

        if baselineRead == nil && !session.modifiedManualAccessibility {
            enableManualAccessibilityIfNeeded(for: session)
            if let refreshedElement = resolveObservedElement(for: session) {
                element = refreshedElement
                TextInputFocusCheck.applyMessagingTimeout(element)
                let refreshedAttrs = TextInputFocusCheck.readBatchedFocusAttributes(in: element)
                if Self.isSensitive(role: refreshedAttrs.role, subrole: refreshedAttrs.subrole) {
                    finalizeAndCleanup(commitIfPossible: false)
                    return
                }
            }
            baselineRead = readWindowedText(
                from: element,
                insertedText: session.insertedText,
                existingMode: nil
            )
        }

        guard let baselineRead,
              CorrectionDiffFilter.containsInsertedText(
                session.insertedText,
                in: baselineRead.text,
                insertionRangeUTF16: baselineRead.insertionRangeUTF16
              )
        else {
            if !isRetry {
                scheduleBaselineCapture(for: session, delay: Self.retryBaselineAdditionalDelay, isRetry: true)
            } else {
                AppLog.info(
                    "CorrectionObserver baseline unavailable app=\(TextInputFocusCheck.logValue(session.appName)) insertedChars=\(session.insertedText.count)"
                )
                finalizeAndCleanup(commitIfPossible: false)
            }
            return
        }

        session.element = element
        session.baselineText = baselineRead.text
        session.latestIntactText = baselineRead.text
        session.lastSampledText = baselineRead.text
        session.insertionRangeUTF16 = baselineRead.insertionRangeUTF16
        session.readMode = baselineRead.mode

        attachMonitors(for: session, element: element)
    }

    private func resolveObservedElement(for session: ObservationSession) -> AXUIElement? {
        if let hintElement = session.targetHint?.element {
            return hintElement
        }
        guard let snapshot = FocusedAXSnapshot.capture(),
              snapshot.app.processIdentifier == session.pid
        else {
            return nil
        }
        return snapshot.focusedElement
    }

    private func enableManualAccessibilityIfNeeded(for session: ObservationSession) {
        guard !session.modifiedManualAccessibility else { return }
        TextInputFocusCheck.applyMessagingTimeout(session.appElement)

        var existingRef: CFTypeRef?
        let readStatus = AXUIElementCopyAttributeValue(
            session.appElement,
            Self.axManualAccessibilityAttribute,
            &existingRef
        )
        let alreadyEnabled: Bool
        if readStatus == .success,
           let existingRef,
           CFGetTypeID(existingRef) == CFBooleanGetTypeID()
        {
            alreadyEnabled = CFBooleanGetValue((existingRef as! CFBoolean))
        } else {
            alreadyEnabled = false
        }

        guard !alreadyEnabled else { return }

        let setStatus = AXUIElementSetAttributeValue(
            session.appElement,
            Self.axManualAccessibilityAttribute,
            kCFBooleanTrue
        )
        if setStatus == .success {
            session.modifiedManualAccessibility = true
        }
    }

    private func attachMonitors(for session: ObservationSession, element: AXUIElement) {
        let sessionID = session.sessionID
        let tokenPointer = Unmanaged.passUnretained(session.callbackToken).toOpaque()

        // 1. AXObserver for value & focused element changes.
        var observer: AXObserver?
        if AXObserverCreate(session.pid, correctionAXObserverCallback, &observer) == .success,
           let observer
        {
            _ = AXObserverAddNotification(
                observer,
                element,
                kAXValueChangedNotification as CFString,
                tokenPointer
            )
            _ = AXObserverAddNotification(
                observer,
                session.appElement,
                kAXFocusedUIElementChangedNotification as CFString,
                tokenPointer
            )
            CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            session.axObserver = observer
            session.axObserverRegisteredElement = element
            session.axObserverAddedToRunLoop = true
        }

        // 2. NSWorkspace app deactivation observer.
        session.workspaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let deactivatedPID = (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?
                .processIdentifier
            MainActor.assumeIsolated {
                self?.handleAppDeactivated(pid: deactivatedPID, sessionID: sessionID)
            }
        }

        // 3. Listen-only CGEventTap for Return / Keypad Enter.
        let keyDownMask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        if let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .listenOnly,
            eventsOfInterest: keyDownMask,
            callback: correctionEnterKeyCallback,
            userInfo: tokenPointer
        ) {
            let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
            if let source {
                CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
                CGEvent.tapEnable(tap: tap, enable: true)
                session.eventTap = tap
                session.eventTapRunLoopSource = source
            } else {
                CFMachPortInvalidate(tap)
            }
        }

        // 4. Fallback polling timer (starts at 1.0s, switches to 0.35s once edits start).
        schedulePollTimer(for: session, interval: Self.normalPollInterval)

        // 5. Max session timeout timer (35.0s).
        session.timeoutTimer = Timer.scheduledTimer(
            withTimeInterval: Self.maxSessionTimeout,
            repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.activeSession?.sessionID == sessionID else { return }
                self.finalizeAndCleanup(commitIfPossible: true)
            }
        }
    }

    private func schedulePollTimer(for session: ObservationSession, interval: TimeInterval) {
        session.pollTimer?.invalidate()
        let sessionID = session.sessionID
        session.pollTimer = Timer.scheduledTimer(
            withTimeInterval: interval,
            repeats: true
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let active = self.activeSession, active.sessionID == sessionID else { return }
                self.sampleCurrentText(for: active)
            }
        }
    }

    private func resetSettleTimer(for session: ObservationSession) {
        session.settleTimer?.invalidate()
        let sessionID = session.sessionID
        session.settleTimer = Timer.scheduledTimer(
            withTimeInterval: Self.idleSettleDelay,
            repeats: false
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.activeSession?.sessionID == sessionID else { return }
                self.finalizeAndCleanup(commitIfPossible: true)
            }
        }
    }

    private func handleAppDeactivated(pid: pid_t?, sessionID: UUID) {
        guard let session = activeSession, session.sessionID == sessionID else { return }
        if pid == nil || pid == session.pid {
            finalizeAndCleanup(commitIfPossible: true)
        }
    }

    private func sampleCurrentText(for session: ObservationSession) {
        guard activeSession?.sessionID == session.sessionID else { return }

        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == session.pid else {
            finalizeAndCleanup(commitIfPossible: true)
            return
        }

        guard let element = session.element, let baselineText = session.baselineText else {
            return
        }

        guard let read = readWindowedText(
            from: element,
            insertedText: session.insertedText,
            existingMode: session.readMode
        ) else {
            if session.hasDetectedEdit {
                finalizeAndCleanup(commitIfPossible: true)
            }
            return
        }

        let currentText = read.text
        let isIntact = CorrectionDiffFilter.isFieldIntact(
            baselineText: baselineText,
            latestText: currentText,
            insertedText: session.insertedText
        )

        if !isIntact {
            if session.hasDetectedEdit {
                finalizeAndCleanup(commitIfPossible: true)
            }
            return
        }

        session.latestIntactText = currentText
        let textChangedSinceLastSample = (currentText != session.lastSampledText)
        session.lastSampledText = currentText

        let evaluation = CorrectionDiffFilter.evaluate(
            insertedText: session.insertedText,
            baselineText: baselineText,
            insertionRangeUTF16: session.insertionRangeUTF16,
            latestText: currentText,
            appName: session.appName,
            appBundleID: session.appBundleID
        )

        switch evaluation {
        case .captured:
            session.hasDetectedEdit = true
            if !session.isFastPolling {
                session.isFastPolling = true
                schedulePollTimer(for: session, interval: Self.fastPollInterval)
            }
            if textChangedSinceLastSample || session.settleTimer == nil {
                resetSettleTimer(for: session)
            }

        case .pendingDeletion:
            session.settleTimer?.invalidate()
            session.settleTimer = nil
            if !session.isFastPolling {
                session.isFastPolling = true
                schedulePollTimer(for: session, interval: Self.fastPollInterval)
            }

        case .unchanged:
            session.settleTimer?.invalidate()
            session.settleTimer = nil

        case .ignored:
            if textChangedSinceLastSample {
                session.settleTimer?.invalidate()
                session.settleTimer = nil
            }
        }
    }

    private func finalizeAndCleanup(commitIfPossible: Bool) {
        guard let session = activeSession else {
            isObserving = false
            return
        }

        activeSession = nil
        isObserving = false
        cleanup(session)

        guard commitIfPossible,
              let baselineText = session.baselineText,
              let candidateText = session.latestIntactText
        else {
            return
        }

        let evaluation = CorrectionDiffFilter.evaluate(
            insertedText: session.insertedText,
            baselineText: baselineText,
            insertionRangeUTF16: session.insertionRangeUTF16,
            latestText: candidateText,
            appName: session.appName,
            appBundleID: session.appBundleID
        )

        if case .captured(let edit) = evaluation {
            AppLog.info(
                "CorrectionObserver captured edit app=\(TextInputFocusCheck.logValue(edit.appName)) beforeChars=\(edit.changedBefore.count) afterChars=\(edit.changedAfter.count) fragmentChars=\(edit.finalFragment.count)"
            )
            session.onCaptured(edit)
        }
    }

    private func cleanup(_ session: ObservationSession) {
        session.baselineWorkItem?.cancel()
        session.baselineWorkItem = nil

        session.pollTimer?.invalidate()
        session.pollTimer = nil

        session.settleTimer?.invalidate()
        session.settleTimer = nil

        session.timeoutTimer?.invalidate()
        session.timeoutTimer = nil

        if let workspaceObserver = session.workspaceObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(workspaceObserver)
            session.workspaceObserver = nil
        }

        if let tap = session.eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let source = session.eventTapRunLoopSource {
                CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            }
            CFMachPortInvalidate(tap)
            session.eventTap = nil
            session.eventTapRunLoopSource = nil
        }

        if let axObserver = session.axObserver {
            if let registeredElement = session.axObserverRegisteredElement {
                _ = AXObserverRemoveNotification(
                    axObserver,
                    registeredElement,
                    kAXValueChangedNotification as CFString
                )
            }
            _ = AXObserverRemoveNotification(
                axObserver,
                session.appElement,
                kAXFocusedUIElementChangedNotification as CFString
            )
            if session.axObserverAddedToRunLoop {
                CFRunLoopRemoveSource(
                    CFRunLoopGetMain(),
                    AXObserverGetRunLoopSource(axObserver),
                    .commonModes
                )
                session.axObserverAddedToRunLoop = false
            }
            session.axObserver = nil
            session.axObserverRegisteredElement = nil
        }

        if session.modifiedManualAccessibility {
            TextInputFocusCheck.applyMessagingTimeout(session.appElement)
            _ = AXUIElementSetAttributeValue(
                session.appElement,
                Self.axManualAccessibilityAttribute,
                kCFBooleanFalse
            )
            session.modifiedManualAccessibility = false
        }
    }

    private func readWindowedText(
        from element: AXUIElement,
        insertedText: String,
        existingMode: TextReadMode?
    ) -> TextReadResult? {
        TextInputFocusCheck.applyMessagingTimeout(element)

        if let existingMode {
            switch existingMode {
            case .windowed(let windowStartUTF16, let maxLengthUTF16):
                let metrics = TextInputFocusCheck.readTextMetrics(in: element)
                if let totalChars = metrics.characterCount {
                    if totalChars == 0 {
                        return TextReadResult(text: "", mode: existingMode, insertionRangeUTF16: nil)
                    }
                    let clampedStart = min(windowStartUTF16, totalChars)
                    let length = min(maxLengthUTF16, max(0, totalChars - clampedStart))
                    if let windowed = Self.readStringForRange(
                        location: clampedStart,
                        length: length,
                        in: element
                    ) {
                        return TextReadResult(text: windowed, mode: existingMode, insertionRangeUTF16: nil)
                    }
                } else if let windowed = Self.readStringForRange(
                    location: windowStartUTF16,
                    length: maxLengthUTF16,
                    in: element
                ) {
                    return TextReadResult(text: windowed, mode: existingMode, insertionRangeUTF16: nil)
                }

                if metrics.characterCount == nil || (metrics.characterCount ?? 0) <= Self.maxFullValueCharacters,
                   let fallback = TextInputFocusCheck.attributeString(kAXValueAttribute, in: element)
                {
                    return TextReadResult(text: fallback, mode: .fullValue, insertionRangeUTF16: nil)
                }
                return nil

            case .fullValue:
                let metrics = TextInputFocusCheck.readTextMetrics(in: element)
                if let totalChars = metrics.characterCount, totalChars > Self.maxFullValueCharacters {
                    return nil
                }
                guard let value = TextInputFocusCheck.attributeString(kAXValueAttribute, in: element) else {
                    return nil
                }
                return TextReadResult(text: value, mode: .fullValue, insertionRangeUTF16: nil)
            }
        }

        // Initial read: Tier 1 windowed read around insertion point.
        let metrics = TextInputFocusCheck.readTextMetrics(in: element)
        let insertedUTF16Len = insertedText.utf16.count

        if let selectedRange = metrics.selectedRange, let totalChars = metrics.characterCount, totalChars > 0 {
            let approxInsertStart = max(0, selectedRange.location - insertedUTF16Len)
            let windowStart = max(0, approxInsertStart - Self.windowContextRadiusUTF16)
            let anchorEnd = max(selectedRange.location + selectedRange.length, approxInsertStart + insertedUTF16Len)
            let desiredEnd = min(totalChars, anchorEnd + Self.windowContextRadiusUTF16)
            let windowLength = min(Self.maxWindowLengthUTF16, max(0, desiredEnd - windowStart))

            if windowLength > 0,
               let windowedText = Self.readStringForRange(
                location: windowStart,
                length: windowLength,
                in: element
               )
            {
                let relStart = max(0, approxInsertStart - windowStart)
                let clampedLen = min(insertedUTF16Len, max(0, windowedText.utf16.count - relStart))
                let estimatedRange = clampedLen > 0
                    ? NSRange(location: relStart, length: clampedLen)
                    : nil
                return TextReadResult(
                    text: windowedText,
                    mode: .windowed(
                        windowStartUTF16: windowStart,
                        maxLengthUTF16: Self.maxWindowLengthUTF16
                    ),
                    insertionRangeUTF16: estimatedRange
                )
            }
        }

        // Tier 2: Full kAXValueAttribute fallback only when document is bounded.
        if metrics.characterCount == nil || (metrics.characterCount ?? 0) <= Self.maxFullValueCharacters,
           let fullText = TextInputFocusCheck.attributeString(kAXValueAttribute, in: element)
        {
            var estimatedRange: NSRange?
            if let selectedRange = metrics.selectedRange {
                let approxStart = max(0, selectedRange.location - insertedUTF16Len)
                let clampedLen = min(insertedUTF16Len, max(0, fullText.utf16.count - approxStart))
                if clampedLen > 0 {
                    estimatedRange = NSRange(location: approxStart, length: clampedLen)
                }
            }
            return TextReadResult(
                text: fullText,
                mode: .fullValue,
                insertionRangeUTF16: estimatedRange
            )
        }

        return nil
    }

    private static func readStringForRange(
        location: Int,
        length: Int,
        in element: AXUIElement
    ) -> String? {
        guard location >= 0, length >= 0 else { return nil }
        var cfRange = CFRange(location: location, length: length)
        guard let rangeValue = AXValueCreate(.cfRange, &cfRange) else {
            return nil
        }
        var result: CFTypeRef?
        let status = AXUIElementCopyParameterizedAttributeValue(
            element,
            kAXStringForRangeParameterizedAttribute as CFString,
            rangeValue,
            &result
        )
        guard status == .success else { return nil }
        return result as? String
    }

    private static func isSensitive(role: String?, subrole: String?) -> Bool {
        if let role, sensitiveRoles.contains(role) {
            return true
        }
        if let subrole, sensitiveRoles.contains(subrole) {
            return true
        }
        return false
    }
}
