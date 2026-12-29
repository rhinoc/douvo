import AppKit
import ApplicationServices
import Foundation

@MainActor
enum PasteHelper {
    private static var pendingTransaction: ClipboardTransaction?
    private static var restoreSuspensionDepth = 0
    private static var deferredRestoreWork: (() -> Void)?
    private static var pendingRestoreID: UUID? {
        pendingTransaction?.id
    }
    static let pasteKeyDelay: TimeInterval = 0.01
    static let earlyRestoreCheckDelay: TimeInterval = 0.20
    static let restoreDelay: TimeInterval = 0.55

    private static let directAXInsertRoles: Set<String> = [
        "AXTextArea",
        "AXTextField",
        "AXComboBox"
    ]

    @discardableResult
    static func copyAndPaste(_ text: String) -> PasteOutcome {
        guard !text.isEmpty else { return .skippedEmpty }
        let focusResult = TextInputFocusCheck.capture(includeValueForFailureCheck: false)
        return copyAndPaste(text, focusResult: focusResult)
    }

    @discardableResult
    static func copyAndPaste(
        _ text: String,
        focusedSnapshot: FocusedAXSnapshot?
    ) -> PasteOutcome {
        guard !text.isEmpty else { return .skippedEmpty }
        let focusResult: TextInputFocusCheck.Result
        if let focusedSnapshot {
            focusResult = TextInputFocusCheck.capture(
                from: focusedSnapshot,
                includeValueForFailureCheck: false
            )
        } else {
            focusResult = TextInputFocusCheck.capture(includeValueForFailureCheck: false)
        }
        return copyAndPaste(text, focusResult: focusResult)
    }

    @discardableResult
    static func copyAndPaste(
        _ text: String,
        focusResult: TextInputFocusCheck.Result
    ) -> PasteOutcome {
        guard !text.isEmpty else { return .skippedEmpty }
        AppLog.info("PasteHelper copyAndPaste chars=\(text.count)")
        guard focusResult.isTextInput else {
            let reason = focusResult.blockedReason ?? "unknown"
            AppLog.info("PasteHelper copyAndPaste blocked reason=\(reason); copying only")
            copyOnly(text)
            return .copiedOnly(reason: reason)
        }

        if case .textInput(let target) = focusResult,
           attemptDirectAXInsertion(text: text, target: target) {
            return .enqueuedPaste
        }

        let copyOnFailure = TextInsertionSettingsStore.copyResultWhenInsertionFails
        let insertionCheck = TextInsertionFailureCheck.capture(
            from: focusResult,
            allowValueFallback: copyOnFailure
        )
        guard let restorePlan = copyForPaste(text) else {
            copyOnly(text)
            return .copiedOnly(reason: "clipboard_write_failed")
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + pasteKeyDelay) {
            guard pendingRestoreID == restorePlan.id else { return }
            postCommandV()
            scheduleAdaptiveRestore(
                restorePlan,
                insertionCheck: insertionCheck,
                keepOnFailure: copyOnFailure
            )
        }
        return .enqueuedPaste
    }

    static func copyOnly(_ text: String) {
        guard !text.isEmpty else { return }
        AppLog.info("PasteHelper copyOnly chars=\(text.count)")
        pendingTransaction = nil
        deferredRestoreWork = nil
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }

    static func isDirectAXInsertCandidate(role: String, subrole: String) -> Bool {
        guard directAXInsertRoles.contains(role) else { return false }
        return subrole != "AXSecureTextField"
    }

    static func verifyDirectAXInsertion(
        insertedUTF16Length: Int,
        before: AXTextMetrics,
        after: AXTextMetrics
    ) -> Bool {
        guard insertedUTF16Length > 0 else { return false }

        if let beforeChars = before.characterCount, let afterChars = after.characterCount {
            let replacedLength = before.selectedRange?.length ?? 0
            let expectedChars = beforeChars - replacedLength + insertedUTF16Length
            if afterChars == expectedChars {
                if afterChars == beforeChars {
                    if let beforeRange = before.selectedRange, let afterRange = after.selectedRange {
                        return afterRange != beforeRange
                    }
                    return false
                }
                return true
            }
            if afterChars != beforeChars {
                if let beforeRange = before.selectedRange, let afterRange = after.selectedRange {
                    return afterRange.location >= beforeRange.location
                }
                return afterChars > beforeChars || replacedLength > 0
            }
            return false
        }

        if let beforeRange = before.selectedRange, let afterRange = after.selectedRange {
            return afterRange.length == 0
                && afterRange.location == beforeRange.location + insertedUTF16Length
        }

        return false
    }

    private static func attemptDirectAXInsertion(
        text: String,
        target: TextInputFocusCheck.EditableTarget
    ) -> Bool {
        guard isDirectAXInsertCandidate(role: target.role, subrole: target.subrole) else {
            return false
        }

        let beforeMetrics = target.textMetrics
        guard beforeMetrics.isAvailable else {
            return false
        }

        TextInputFocusCheck.applyMessagingTimeout(target.element)
        var isSettable = DarwinBoolean(false)
        let settableResult = AXUIElementIsAttributeSettable(
            target.element,
            kAXSelectedTextAttribute as CFString,
            &isSettable
        )
        guard settableResult == .success, isSettable.boolValue else {
            return false
        }

        let setResult = AXUIElementSetAttributeValue(
            target.element,
            kAXSelectedTextAttribute as CFString,
            text as CFTypeRef
        )
        guard setResult == .success else {
            AppLog.info(
                "PasteHelper direct AX insert failed ax=\(TextInputFocusCheck.axErrorDescription(setResult)) role=\(TextInputFocusCheck.logValue(target.role)); falling back to Cmd+V"
            )
            return false
        }

        let afterMetrics = TextInputFocusCheck.readTextMetrics(in: target.element)
        guard verifyDirectAXInsertion(
            insertedUTF16Length: text.utf16.count,
            before: beforeMetrics,
            after: afterMetrics
        ) else {
            AppLog.info(
                "PasteHelper direct AX insert unverified role=\(TextInputFocusCheck.logValue(target.role)) beforeChars=\(beforeMetrics.characterCount.map(String.init) ?? "nil") afterChars=\(afterMetrics.characterCount.map(String.init) ?? "nil"); falling back to Cmd+V"
            )
            return false
        }

        AppLog.info(
            "PasteHelper direct AX insert succeeded chars=\(text.count) role=\(TextInputFocusCheck.logValue(target.role)) subrole=\(TextInputFocusCheck.logValue(target.subrole))"
        )
        return true
    }

    static func copyForPaste(
        _ text: String,
        in pasteboard: NSPasteboard = .general
    ) -> ClipboardTransaction? {
        // If a previous Douvo paste transaction is still on the pasteboard awaiting
        // delayed restore, carry forward its original snapshot rather than capturing
        // the previous dictation as the user's clipboard.
        let preservedOriginal: ClipboardPasteboardSnapshot?
        if let existing = pendingTransaction, existing.matchesCurrentPasteboard(pasteboard) {
            preservedOriginal = existing.originalSnapshot
        } else {
            preservedOriginal = nil
        }

        let transaction = ClipboardTransaction.begin(
            text: text,
            in: pasteboard,
            preservingOriginal: preservedOriginal
        )
        guard let transaction else {
            AppLog.error("PasteHelper clipboard transaction start failed")
            return nil
        }
        pendingTransaction = transaction
        deferredRestoreWork = nil
        AppLog.info(
            "PasteHelper clipboard transaction started id=\(transaction.id.uuidString) previousChangeCount=\(transaction.originalChangeCount) insertedChangeCount=\(transaction.insertedChangeCount) snapshotBytes=\(transaction.originalTotalBytes) truncated=\(transaction.originalWasTruncated) reusedOriginal=\(preservedOriginal != nil)"
        )

        return transaction
    }

    static func suspendPendingRestore(
        in pasteboard: NSPasteboard = .general
    ) -> ClipboardPasteboardSnapshot? {
        restoreSuspensionDepth += 1
        guard let existing = pendingTransaction,
              existing.matchesCurrentPasteboard(pasteboard) else {
            return nil
        }
        return existing.originalSnapshot
    }

    static func resumePendingRestore(didReplaceClipboard: Bool = false) {
        restoreSuspensionDepth = max(0, restoreSuspensionDepth - 1)
        if didReplaceClipboard {
            pendingTransaction = nil
            deferredRestoreWork = nil
            return
        }
        guard restoreSuspensionDepth == 0, let work = deferredRestoreWork else { return }
        deferredRestoreWork = nil
        work()
    }

    static func resetPendingTransactionForTesting() {
        pendingTransaction = nil
        restoreSuspensionDepth = 0
        deferredRestoreWork = nil
    }

    private static func scheduleAdaptiveRestore(
        _ transaction: ClipboardTransaction,
        insertionCheck: TextInsertionFailureCheck,
        keepOnFailure: Bool
    ) {
        let earlyDelay = min(earlyRestoreCheckDelay, restoreDelay)
        let remainingDelay = max(0, restoreDelay - earlyDelay)

        DispatchQueue.main.asyncAfter(deadline: .now() + earlyDelay) {
            guard pendingRestoreID == transaction.id else { return }

            if restoreSuspensionDepth > 0 {
                deferredRestoreWork = {
                    finishDelayedRestore(
                        transaction,
                        insertionCheck: insertionCheck,
                        keepOnFailure: keepOnFailure
                    )
                }
                return
            }

            if insertionCheck.checkStatus() == .changed {
                AppLog.info("PasteHelper early restore verified at \(Int(earlyDelay * 1000))ms")
                restoreClipboardIfUnchanged(transaction)
                return
            }

            guard remainingDelay > 0 else {
                finishDelayedRestore(
                    transaction,
                    insertionCheck: insertionCheck,
                    keepOnFailure: keepOnFailure
                )
                return
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + remainingDelay) {
                guard pendingRestoreID == transaction.id else { return }
                if restoreSuspensionDepth > 0 {
                    deferredRestoreWork = {
                        finishDelayedRestore(
                            transaction,
                            insertionCheck: insertionCheck,
                            keepOnFailure: keepOnFailure
                        )
                    }
                    return
                }
                finishDelayedRestore(
                    transaction,
                    insertionCheck: insertionCheck,
                    keepOnFailure: keepOnFailure
                )
            }
        }
    }

    private static func finishDelayedRestore(
        _ transaction: ClipboardTransaction,
        insertionCheck: TextInsertionFailureCheck,
        keepOnFailure: Bool
    ) {
        guard pendingRestoreID == transaction.id else { return }
        if keepOnFailure, insertionCheck.didInsertionFail() {
            pendingTransaction = nil
            deferredRestoreWork = nil
            AppLog.info("PasteHelper detected insertion failure; keeping inserted text on clipboard")
            return
        }
        restoreClipboardIfUnchanged(transaction)
    }

    @discardableResult
    static func restoreClipboardIfUnchanged(
        _ transaction: ClipboardTransaction,
        in pasteboard: NSPasteboard = .general
    ) -> Bool {
        guard pendingRestoreID == transaction.id else { return false }
        if restoreSuspensionDepth > 0 {
            deferredRestoreWork = {
                _ = restoreClipboardIfUnchanged(transaction, in: pasteboard)
            }
            return false
        }

        guard transaction.restoreIfUnchanged(in: pasteboard) else {
            AppLog.info("PasteHelper skip clipboard restore: clipboard changed")
            pendingTransaction = nil
            deferredRestoreWork = nil
            return false
        }

        pendingTransaction = nil
        deferredRestoreWork = nil
        AppLog.info("PasteHelper clipboard restored previousChangeCount=\(transaction.originalChangeCount)")
        return true
    }

    private static func postCommandV() {
        AppLog.info("PasteHelper posting Command-V")
        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: true)
        keyDown?.flags = .maskCommand
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x09, keyDown: false)
        keyUp?.flags = .maskCommand

        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }
}

enum PasteOutcome: Equatable {
    case skippedEmpty
    case enqueuedPaste
    case copiedOnly(reason: String)

    var traceValue: String {
        switch self {
        case .skippedEmpty:
            "skipped_empty"
        case .enqueuedPaste:
            "enqueued_paste"
        case .copiedOnly:
            "copied_only"
        }
    }
}

enum TextInsertionSettingsStore {
    private enum Key {
        static let copyResultWhenInsertionFails = "textInsertion.copyResultWhenInsertionFails"
        static let checksFocusedTextInputBeforeRecording = "textInsertion.checksFocusedTextInputBeforeRecording"
    }

    static var copyResultWhenInsertionFails: Bool {
        get {
            UserDefaults.standard.bool(forKey: Key.copyResultWhenInsertionFails)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Key.copyResultWhenInsertionFails)
        }
    }

    static var checksFocusedTextInputBeforeRecording: Bool {
        get {
            guard UserDefaults.standard.object(forKey: Key.checksFocusedTextInputBeforeRecording) != nil else {
                return true
            }
            return UserDefaults.standard.bool(forKey: Key.checksFocusedTextInputBeforeRecording)
        }
        set {
            UserDefaults.standard.set(newValue, forKey: Key.checksFocusedTextInputBeforeRecording)
        }
    }
}

struct AXTextRange: Equatable, Sendable {
    let location: Int
    let length: Int
}

struct AXTextMetrics: Equatable, Sendable {
    let characterCount: Int?
    let selectedRange: AXTextRange?

    var isAvailable: Bool {
        characterCount != nil || selectedRange != nil
    }
}

struct FocusedAXSnapshot {
    let axTrusted: Bool
    let app: NSRunningApplication
    let appElement: AXUIElement
    let focusedElement: AXUIElement?
    let focusedError: AXError
    let focusedValueTypeDescription: String
    let role: String
    let subrole: String
    let isEditable: Bool?
    let numberOfCharacters: Int?
    let selectedTextRange: AXTextRange?
    let hasSelectedTextRangeAttribute: Bool

    var textMetrics: AXTextMetrics {
        AXTextMetrics(
            characterCount: numberOfCharacters,
            selectedRange: selectedTextRange
        )
    }

    static func capture(
        messagingTimeout: Float = TextInputFocusCheck.defaultMessagingTimeout
    ) -> FocusedAXSnapshot? {
        guard let app = NSWorkspace.shared.frontmostApplication else {
            return nil
        }

        let axTrusted = AXIsProcessTrusted()
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        TextInputFocusCheck.applyMessagingTimeout(appElement, timeout: messagingTimeout)

        guard axTrusted else {
            return FocusedAXSnapshot(
                axTrusted: false,
                app: app,
                appElement: appElement,
                focusedElement: nil,
                focusedError: .apiDisabled,
                focusedValueTypeDescription: "nil",
                role: "unknown",
                subrole: "unknown",
                isEditable: nil,
                numberOfCharacters: nil,
                selectedTextRange: nil,
                hasSelectedTextRangeAttribute: false
            )
        }

        var focusedValue: CFTypeRef?
        let focusedResult = AXUIElementCopyAttributeValue(
            appElement,
            kAXFocusedUIElementAttribute as CFString,
            &focusedValue
        )
        guard focusedResult == .success,
              let focusedValue,
              CFGetTypeID(focusedValue) == AXUIElementGetTypeID() else {
            return FocusedAXSnapshot(
                axTrusted: true,
                app: app,
                appElement: appElement,
                focusedElement: nil,
                focusedError: focusedResult,
                focusedValueTypeDescription: focusedValue.map(TextInputFocusCheck.cfTypeDescription) ?? "nil",
                role: "unknown",
                subrole: "unknown",
                isEditable: nil,
                numberOfCharacters: nil,
                selectedTextRange: nil,
                hasSelectedTextRangeAttribute: false
            )
        }

        let element = focusedValue as! AXUIElement
        TextInputFocusCheck.applyMessagingTimeout(element, timeout: messagingTimeout)
        let attrs = TextInputFocusCheck.readBatchedFocusAttributes(in: element)
        return FocusedAXSnapshot(
            axTrusted: true,
            app: app,
            appElement: appElement,
            focusedElement: element,
            focusedError: .success,
            focusedValueTypeDescription: "AXUIElement",
            role: attrs.role ?? "unknown",
            subrole: attrs.subrole ?? "unknown",
            isEditable: attrs.isEditable,
            numberOfCharacters: attrs.numberOfCharacters,
            selectedTextRange: attrs.selectedTextRange,
            hasSelectedTextRangeAttribute: attrs.hasSelectedTextRangeAttribute
        )
    }
}

enum TextInputFocusCheck {
    static let defaultMessagingTimeout: Float = 0.15

    struct EditableTarget {
        let pid: pid_t
        let element: AXUIElement
        let previousValue: String?
        let role: String
        let subrole: String
        let previousCharacterCount: Int?
        let previousSelectedRange: AXTextRange?

        var textMetrics: AXTextMetrics {
            AXTextMetrics(
                characterCount: previousCharacterCount,
                selectedRange: previousSelectedRange
            )
        }

        init(
            pid: pid_t,
            element: AXUIElement,
            previousValue: String?,
            role: String,
            subrole: String,
            previousCharacterCount: Int? = nil,
            previousSelectedRange: AXTextRange? = nil
        ) {
            self.pid = pid
            self.element = element
            self.previousValue = previousValue
            self.role = role
            self.subrole = subrole
            self.previousCharacterCount = previousCharacterCount
            self.previousSelectedRange = previousSelectedRange
        }
    }

    struct BatchedFocusAttributes {
        let role: String?
        let subrole: String?
        let isEditable: Bool?
        let numberOfCharacters: Int?
        let selectedTextRange: AXTextRange?
        let hasSelectedTextRangeAttribute: Bool
    }

    enum Result {
        case textInput(EditableTarget)
        case possibleTextInput(EditableTarget, reason: String)
        case notTextInput(role: String, subrole: String)
        case permissionDenied
        case unavailable(reason: String)
        /// The focused element could not be determined (AX API returned no value).
        /// Treat as potentially valid — allow recording to proceed with insertion verification as safety net.
        case focusIndeterminate(reason: String)

        var isTextInput: Bool {
            switch self {
            case .textInput, .possibleTextInput, .focusIndeterminate:
                return true
            case .notTextInput, .permissionDenied, .unavailable:
                return false
            }
        }

        var blockedReason: String? {
            switch self {
            case .textInput, .possibleTextInput, .focusIndeterminate:
                nil
            case .notTextInput:
                "non_text_input"
            case .permissionDenied:
                "accessibility_permission_denied"
            case .unavailable(let reason):
                reason
            }
        }

        var traceMetadata: [String: String] {
            switch self {
            case .textInput(let target):
                [
                    "result": "text_input",
                    "role": target.role,
                    "subrole": target.subrole,
                    "has_text_value": String(target.previousValue != nil),
                    "has_char_count": String(target.previousCharacterCount != nil)
                ]
            case .possibleTextInput(let target, let reason):
                [
                    "result": "possible_text_input",
                    "reason": reason,
                    "role": target.role,
                    "subrole": target.subrole,
                    "has_text_value": String(target.previousValue != nil),
                    "has_char_count": String(target.previousCharacterCount != nil)
                ]
            case .notTextInput(let role, let subrole):
                [
                    "result": "not_text_input",
                    "role": role,
                    "subrole": subrole
                ]
            case .permissionDenied:
                [
                    "result": "permission_denied",
                    "reason": "accessibility_permission_denied"
                ]
            case .unavailable(let reason):
                [
                    "result": "unavailable",
                    "reason": reason
                ]
            case .focusIndeterminate(let reason):
                [
                    "result": "focus_indeterminate",
                    "reason": reason
                ]
            }
        }
    }

    enum Classification: Equatable {
        case textInput
        case possibleTextInput(reason: String)
        case notTextInput
    }

    static func applyMessagingTimeout(
        _ element: AXUIElement,
        timeout: Float = defaultMessagingTimeout
    ) {
        AXUIElementSetMessagingTimeout(element, timeout)
    }

    static func capture() -> Result {
        capture(includeValueForFailureCheck: false)
    }

    static func capture(includeValueForFailureCheck: Bool) -> Result {
        guard AXIsProcessTrusted() else {
            AppLog.info("Text input focus check permission_denied reason=accessibility_permission_denied")
            return .permissionDenied
        }

        guard let snapshot = FocusedAXSnapshot.capture() else {
            AppLog.info("Text input focus check unavailable reason=no_frontmost_app")
            return .unavailable(reason: "no_frontmost_app")
        }

        return capture(from: snapshot, includeValueForFailureCheck: includeValueForFailureCheck)
    }

    static func capture(
        from snapshot: FocusedAXSnapshot,
        includeValueForFailureCheck: Bool = false
    ) -> Result {
        guard snapshot.axTrusted else {
            AppLog.info("Text input focus check permission_denied reason=accessibility_permission_denied")
            return .permissionDenied
        }

        guard let element = snapshot.focusedElement else {
            if snapshot.focusedError == .apiDisabled {
                AppLog.info("Text input focus check permission_denied ax=\(axErrorDescription(snapshot.focusedError))")
                return .permissionDenied
            }
            AppLog.info("Text input focus check focus_indeterminate reason=focused_element_unavailable ax=\(axErrorDescription(snapshot.focusedError))")
            return .focusIndeterminate(reason: "focused_element_unavailable")
        }

        let role = snapshot.role
        let subrole = snapshot.subrole
        let isEditable = snapshot.isEditable == true
        let hasLightweightMetrics = snapshot.numberOfCharacters != nil || snapshot.selectedTextRange != nil

        // Short-circuit for known text roles, editable controls, or controls with text range/count
        // without ever reading full-document kAXValueAttribute.
        var hasTextSelectionAttribute = snapshot.hasSelectedTextRangeAttribute
        var hasTextValue = snapshot.numberOfCharacters != nil
        var previousValue: String?

        let needsExtraProbe = !(isKnownTextInput(role: role) || isEditable || hasTextSelectionAttribute || hasTextValue)
        if needsExtraProbe {
            hasTextSelectionAttribute = hasSelectedTextAttribute(in: element)
        }

        if includeValueForFailureCheck, !hasLightweightMetrics {
            previousValue = attributeString(kAXValueAttribute, in: element)
            if previousValue != nil {
                hasTextValue = true
            }
        }

        switch classification(
            role: role,
            isEditable: isEditable,
            hasTextValue: hasTextValue,
            hasTextSelectionAttribute: hasTextSelectionAttribute
        ) {
        case .textInput:
            AppLog.info(
                "Text input focus check result=text_input role=\(logValue(role)) subrole=\(logValue(subrole)) isEditable=\(isEditable) hasCharCount=\(snapshot.numberOfCharacters != nil) hasRange=\(snapshot.selectedTextRange != nil)"
            )
            return .textInput(
                EditableTarget(
                    pid: snapshot.app.processIdentifier,
                    element: element,
                    previousValue: previousValue,
                    role: role,
                    subrole: subrole,
                    previousCharacterCount: snapshot.numberOfCharacters,
                    previousSelectedRange: snapshot.selectedTextRange
                )
            )
        case .possibleTextInput(let reason):
            AppLog.info(
                "Text input focus check result=possible_text_input reason=\(reason) role=\(logValue(role)) subrole=\(logValue(subrole)) isEditable=\(isEditable) hasCharCount=\(snapshot.numberOfCharacters != nil)"
            )
            return .possibleTextInput(
                EditableTarget(
                    pid: snapshot.app.processIdentifier,
                    element: element,
                    previousValue: previousValue,
                    role: role,
                    subrole: subrole,
                    previousCharacterCount: snapshot.numberOfCharacters,
                    previousSelectedRange: snapshot.selectedTextRange
                ),
                reason: reason
            )
        case .notTextInput:
            AppLog.info(
                "Text input focus check result=not_text_input role=\(logValue(role)) subrole=\(logValue(subrole))"
            )
            return .notTextInput(role: role, subrole: subrole)
        }
    }

    static func classification(
        role: String,
        isEditable: Bool = false,
        hasTextValue: Bool,
        hasTextSelectionAttribute: Bool
    ) -> Classification {
        if isEditable || hasTextValue || isKnownTextInput(role: role) || hasTextSelectionAttribute {
            return .textInput
        }
        if isPossiblyEditableContainer(role: role) {
            return .possibleTextInput(reason: "unconfirmed_editable_container")
        }
        return .notTextInput
    }

    static func readBatchedFocusAttributes(in element: AXUIElement) -> BatchedFocusAttributes {
        let attributes = [
            kAXRoleAttribute,
            kAXSubroleAttribute,
            "AXEditable",
            kAXNumberOfCharactersAttribute,
            kAXSelectedTextRangeAttribute
        ]

        if let map = copyMultipleAttributes(attributes, in: element) {
            let role = map[kAXRoleAttribute] as? String
            let subrole = map[kAXSubroleAttribute] as? String
            let isEditable = map["AXEditable"].flatMap(decodeBool)
            let numberOfCharacters = map[kAXNumberOfCharactersAttribute].flatMap(decodeInt)
            let rangeRef = map[kAXSelectedTextRangeAttribute]
            let selectedTextRange = rangeRef.flatMap(decodeAXTextRange)
            return BatchedFocusAttributes(
                role: role,
                subrole: subrole,
                isEditable: isEditable,
                numberOfCharacters: numberOfCharacters,
                selectedTextRange: selectedTextRange,
                hasSelectedTextRangeAttribute: rangeRef != nil
            )
        }

        // Graceful fallback if the target app does not support batched attribute queries.
        let role = attributeString(kAXRoleAttribute, in: element)
        let subrole = attributeString(kAXSubroleAttribute, in: element)
        let isEditable = attributeBool("AXEditable", in: element)
        let numberOfCharacters = attributeInt(kAXNumberOfCharactersAttribute, in: element)
        let selectedTextRange = attributeTextRange(kAXSelectedTextRangeAttribute, in: element)
        return BatchedFocusAttributes(
            role: role,
            subrole: subrole,
            isEditable: isEditable,
            numberOfCharacters: numberOfCharacters,
            selectedTextRange: selectedTextRange,
            hasSelectedTextRangeAttribute: selectedTextRange != nil
        )
    }

    static func readTextMetrics(in element: AXUIElement) -> AXTextMetrics {
        let attributes = [
            kAXNumberOfCharactersAttribute,
            kAXSelectedTextRangeAttribute
        ]
        if let map = copyMultipleAttributes(attributes, in: element) {
            return AXTextMetrics(
                characterCount: map[kAXNumberOfCharactersAttribute].flatMap(decodeInt),
                selectedRange: map[kAXSelectedTextRangeAttribute].flatMap(decodeAXTextRange)
            )
        }
        return AXTextMetrics(
            characterCount: attributeInt(kAXNumberOfCharactersAttribute, in: element),
            selectedRange: attributeTextRange(kAXSelectedTextRangeAttribute, in: element)
        )
    }

    static func copyMultipleAttributes(
        _ attributes: [String],
        in element: AXUIElement
    ) -> [String: CFTypeRef]? {
        var valuesRef: CFArray?
        let result = AXUIElementCopyMultipleAttributeValues(
            element,
            attributes as CFArray,
            [],
            &valuesRef
        )
        guard result == .success, let valuesRef else {
            return nil
        }
        let count = CFArrayGetCount(valuesRef)
        guard count == attributes.count else {
            return nil
        }
        var map: [String: CFTypeRef] = [:]
        map.reserveCapacity(count)
        for index in 0..<count {
            guard let rawPointer = CFArrayGetValueAtIndex(valuesRef, index) else { continue }
            let value = Unmanaged<CFTypeRef>.fromOpaque(rawPointer).takeUnretainedValue()
            if CFGetTypeID(value) == CFNullGetTypeID() {
                continue
            }
            if CFGetTypeID(value) == AXValueGetTypeID(),
               AXValueGetType(value as! AXValue) == .axError {
                continue
            }
            map[attributes[index]] = value
        }
        return map
    }

    static func decodeAXTextRange(from value: CFTypeRef) -> AXTextRange? {
        guard CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        let axValue = value as! AXValue
        guard AXValueGetType(axValue) == .cfRange else { return nil }
        var range = CFRange()
        guard AXValueGetValue(axValue, .cfRange, &range),
              range.location >= 0,
              range.length >= 0 else {
            return nil
        }
        return AXTextRange(location: range.location, length: range.length)
    }

    private static func decodeBool(from value: CFTypeRef) -> Bool? {
        guard CFGetTypeID(value) == CFBooleanGetTypeID() else { return nil }
        return CFBooleanGetValue((value as! CFBoolean))
    }

    private static func decodeInt(from value: CFTypeRef) -> Int? {
        guard CFGetTypeID(value) == CFNumberGetTypeID() else { return nil }
        return (value as? NSNumber)?.intValue
    }

    static func isKnownTextInput(role: String) -> Bool {
        switch role {
        case "AXTextArea", "AXTextField", "AXComboBox":
            return true
        default:
            return false
        }
    }

    private static func isPossiblyEditableContainer(role: String) -> Bool {
        switch role {
        case "AXWebArea", "AXGroup", "AXScrollArea", "AXGenericElement", "AXLayoutArea", "AXUnknown", "unknown":
            return true
        default:
            return false
        }
    }

    private static func hasSelectedTextAttribute(in element: AXUIElement) -> Bool {
        var value: CFTypeRef?
        let selectedTextResult = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            &value
        )
        return selectedTextResult == .success
    }

    static func attributeString(_ attribute: String, in element: AXUIElement) -> String? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success else { return nil }
        return value as? String
    }

    private static func attributeBool(_ attribute: String, in element: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success, let value else { return nil }
        return decodeBool(from: value)
    }

    private static func attributeInt(_ attribute: String, in element: AXUIElement) -> Int? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success, let value else { return nil }
        return decodeInt(from: value)
    }

    private static func attributeTextRange(_ attribute: String, in element: AXUIElement) -> AXTextRange? {
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard result == .success, let value else { return nil }
        return decodeAXTextRange(from: value)
    }

    static func cfTypeDescription(_ value: CFTypeRef) -> String {
        let typeID = CFGetTypeID(value)
        if typeID == CFStringGetTypeID() {
            return "String"
        }
        if typeID == AXUIElementGetTypeID() {
            return "AXUIElement"
        }
        if typeID == CFArrayGetTypeID() {
            return "Array"
        }
        if typeID == CFBooleanGetTypeID() {
            return "Bool"
        }
        if typeID == CFNumberGetTypeID() {
            return "Number"
        }
        return "CFType(\(typeID))"
    }

    static func axErrorDescription(_ error: AXError) -> String {
        switch error {
        case .success:
            return "success"
        case .failure:
            return "failure"
        case .illegalArgument:
            return "illegalArgument"
        case .invalidUIElement:
            return "invalidUIElement"
        case .invalidUIElementObserver:
            return "invalidUIElementObserver"
        case .cannotComplete:
            return "cannotComplete"
        case .attributeUnsupported:
            return "attributeUnsupported"
        case .actionUnsupported:
            return "actionUnsupported"
        case .notificationUnsupported:
            return "notificationUnsupported"
        case .notImplemented:
            return "notImplemented"
        case .notificationAlreadyRegistered:
            return "notificationAlreadyRegistered"
        case .notificationNotRegistered:
            return "notificationNotRegistered"
        case .apiDisabled:
            return "apiDisabled"
        case .noValue:
            return "noValue"
        case .parameterizedAttributeUnsupported:
            return "parameterizedAttributeUnsupported"
        case .notEnoughPrecision:
            return "notEnoughPrecision"
        @unknown default:
            return "unknown"
        }
    }

    static func logValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
    }
}

enum TextInsertionCheckStatus: Equatable {
    case changed
    case unchanged
    case unavailable
}

enum TextInsertionFailureCheck {
    case unavailable(reason: String)
    case nonTextInput(role: String, subrole: String)
    case textMetrics(pid: pid_t, element: AXUIElement, previousMetrics: AXTextMetrics, role: String, subrole: String)
    case textValue(pid: pid_t, element: AXUIElement, previousValue: String, role: String, subrole: String)

    static func capture(
        from focusResult: TextInputFocusCheck.Result,
        allowValueFallback: Bool = false
    ) -> TextInsertionFailureCheck {
        switch focusResult {
        case .textInput(let target), .possibleTextInput(let target, _):
            if target.textMetrics.isAvailable {
                AppLog.info(
                    "PasteHelper insertion check captured metrics chars=\(target.previousCharacterCount.map(String.init) ?? "nil") hasRange=\(target.previousSelectedRange != nil) role=\(logValue(target.role)) subrole=\(logValue(target.subrole))"
                )
                return .textMetrics(
                    pid: target.pid,
                    element: target.element,
                    previousMetrics: target.textMetrics,
                    role: target.role,
                    subrole: target.subrole
                )
            }
            if allowValueFallback,
               let value = target.previousValue ?? TextInputFocusCheck.attributeString(kAXValueAttribute, in: target.element) {
                AppLog.info(
                    "PasteHelper insertion check captured text value chars=\(value.count) role=\(logValue(target.role)) subrole=\(logValue(target.subrole))"
                )
                return .textValue(
                    pid: target.pid,
                    element: target.element,
                    previousValue: value,
                    role: target.role,
                    subrole: target.subrole
                )
            }
            AppLog.info(
                "PasteHelper insertion check unavailable reason=text_metrics_unavailable role=\(logValue(target.role)) subrole=\(logValue(target.subrole))"
            )
            return .unavailable(reason: "text_metrics_unavailable")
        case .notTextInput(let role, let subrole):
            AppLog.info(
                "PasteHelper insertion check captured non-text input role=\(logValue(role)) subrole=\(logValue(subrole))"
            )
            return .nonTextInput(role: role, subrole: subrole)
        case .permissionDenied:
            AppLog.info("PasteHelper insertion check unavailable reason=accessibility_permission_denied")
            return .unavailable(reason: "accessibility_permission_denied")
        case .unavailable(let reason):
            AppLog.info("PasteHelper insertion check unavailable reason=\(reason)")
            return .unavailable(reason: reason)
        case .focusIndeterminate:
            AppLog.info("PasteHelper insertion check skipped reason=focus_indeterminate")
            return .unavailable(reason: "focus_indeterminate")
        }
    }

    static func metricsDidChange(before: AXTextMetrics, after: AXTextMetrics) -> Bool? {
        var compared = false
        if let beforeChars = before.characterCount, let afterChars = after.characterCount {
            compared = true
            if afterChars != beforeChars {
                return true
            }
        }
        if let beforeRange = before.selectedRange, let afterRange = after.selectedRange {
            compared = true
            if afterRange != beforeRange {
                return true
            }
        }
        return compared ? false : nil
    }

    func checkStatus() -> TextInsertionCheckStatus {
        switch self {
        case .unavailable:
            return .unavailable
        case .nonTextInput:
            return .unchanged
        case .textMetrics(let pid, let element, let previousMetrics, _, _):
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                return .unavailable
            }
            TextInputFocusCheck.applyMessagingTimeout(element)
            let currentMetrics = TextInputFocusCheck.readTextMetrics(in: element)
            guard let changed = Self.metricsDidChange(before: previousMetrics, after: currentMetrics) else {
                return .unavailable
            }
            return changed ? .changed : .unchanged
        case .textValue(let pid, let element, let previousValue, _, _):
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                return .unavailable
            }
            TextInputFocusCheck.applyMessagingTimeout(element)
            guard let currentValue = TextInputFocusCheck.attributeString(kAXValueAttribute, in: element) else {
                return .unavailable
            }
            return currentValue == previousValue ? .unchanged : .changed
        }
    }

    func didInsertionFail() -> Bool {
        switch self {
        case .unavailable(let reason):
            AppLog.info("PasteHelper insertion check skipped reason=\(reason)")
            return false
        case .nonTextInput(let role, let subrole):
            AppLog.info(
                "PasteHelper insertion check failed reason=non_text_input role=\(Self.logValue(role)) subrole=\(Self.logValue(subrole))"
            )
            return true
        case .textMetrics(let pid, let element, let previousMetrics, let role, let subrole):
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                AppLog.info("PasteHelper insertion check skipped reason=frontmost_app_changed")
                return false
            }
            TextInputFocusCheck.applyMessagingTimeout(element)
            let currentMetrics = TextInputFocusCheck.readTextMetrics(in: element)
            guard let changed = Self.metricsDidChange(before: previousMetrics, after: currentMetrics) else {
                AppLog.info(
                    "PasteHelper insertion check skipped reason=current_metrics_unavailable role=\(Self.logValue(role)) subrole=\(Self.logValue(subrole))"
                )
                return false
            }
            let failed = !changed
            AppLog.info(
                "PasteHelper insertion check result=\(failed ? "failed" : "changed") previousChars=\(previousMetrics.characterCount.map(String.init) ?? "nil") currentChars=\(currentMetrics.characterCount.map(String.init) ?? "nil") role=\(Self.logValue(role)) subrole=\(Self.logValue(subrole))"
            )
            return failed
        case .textValue(let pid, let element, let previousValue, let role, let subrole):
            guard NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else {
                AppLog.info("PasteHelper insertion check skipped reason=frontmost_app_changed")
                return false
            }
            TextInputFocusCheck.applyMessagingTimeout(element)
            guard let currentValue = TextInputFocusCheck.attributeString(kAXValueAttribute, in: element) else {
                AppLog.info(
                    "PasteHelper insertion check skipped reason=current_text_value_unavailable role=\(Self.logValue(role)) subrole=\(Self.logValue(subrole))"
                )
                return false
            }
            let failed = currentValue == previousValue
            AppLog.info(
                "PasteHelper insertion check result=\(failed ? "failed" : "changed") previousChars=\(previousValue.count) currentChars=\(currentValue.count) role=\(Self.logValue(role)) subrole=\(Self.logValue(subrole))"
            )
            return failed
        }
    }

    private static func logValue(_ value: String) -> String {
        TextInputFocusCheck.logValue(value)
    }
}
