import AppKit
import ApplicationServices
import Foundation

enum SelectedTextReadResult: Equatable {
    case none
    case text(String)
    case tooLong
}

enum SelectedTextReader {
    static let maxSelectionCharacters = 500
    private static let copyFallbackMaxDelay: TimeInterval = 0.04
    private static let copyFallbackPollInterval: TimeInterval = 0.005
    private static let copyFallbackPollIntervalNanoseconds: UInt64 = 5_000_000

    private static let nonSelectableRoles: Set<String> = [
        "AXButton",
        "AXCheckBox",
        "AXRadioButton",
        "AXPopUpButton",
        "AXMenuButton",
        "AXMenuItem",
        "AXMenuBarItem",
        "AXSlider",
        "AXToolbar",
        "AXTabGroup",
        "AXImage",
        "AXDockItem",
        "AXSplitter",
        "AXScrollBar",
        "AXGrowArea",
        "AXDisclosureTriangle",
        "AXIncrementor",
        "AXProgressIndicator",
        "AXBusyIndicator"
    ]

    private enum AXSelectionProbe {
        case resolved(SelectedTextReadResult)
        case needsCopyFallback(reason: String)
    }

    static func currentSelection(maxCharacters: Int = maxSelectionCharacters) -> SelectedTextReadResult {
        guard let snapshot = FocusedAXSnapshot.capture() else {
            AppLog.info("Selection edit read result=none reason=no_frontmost_app axTrusted=\(AXIsProcessTrusted())")
            return .none
        }
        return currentSelection(from: snapshot, maxCharacters: maxCharacters)
    }

    static func currentSelection(
        from snapshot: FocusedAXSnapshot?,
        maxCharacters: Int = maxSelectionCharacters
    ) -> SelectedTextReadResult {
        guard let snapshot else {
            AppLog.info("Selection edit read result=none reason=no_frontmost_app axTrusted=\(AXIsProcessTrusted())")
            return SelectedTextReadResult.none
        }

        switch probeSelectionViaAX(from: snapshot, maxCharacters: maxCharacters) {
        case .resolved(let result):
            return result
        case .needsCopyFallback(let reason):
            return copyFallbackSelection(maxCharacters: maxCharacters, reason: reason)
        }
    }

    static func currentSelection(
        focusedElement: AXUIElement,
        role: String,
        subrole: String,
        selectedRangeLength: Int? = nil,
        maxCharacters: Int = maxSelectionCharacters
    ) -> SelectedTextReadResult {
        TextInputFocusCheck.applyMessagingTimeout(focusedElement)
        switch probeSelectionViaAX(
            focusedElement: focusedElement,
            role: role,
            subrole: subrole,
            selectedRangeLength: selectedRangeLength,
            axTrusted: AXIsProcessTrusted(),
            maxCharacters: maxCharacters
        ) {
        case .resolved(let result):
            return result
        case .needsCopyFallback(let reason):
            return copyFallbackSelection(maxCharacters: maxCharacters, reason: reason)
        }
    }

    @MainActor
    static func currentSelectionAsync(
        maxCharacters: Int = maxSelectionCharacters
    ) async -> SelectedTextReadResult {
        let snapshot = FocusedAXSnapshot.capture()
        return await currentSelectionAsync(from: snapshot, maxCharacters: maxCharacters)
    }

    @MainActor
    static func currentSelectionAsync(
        from snapshot: FocusedAXSnapshot?,
        maxCharacters: Int = maxSelectionCharacters
    ) async -> SelectedTextReadResult {
        guard let snapshot else {
            AppLog.info("Selection edit read result=none reason=no_frontmost_app axTrusted=\(AXIsProcessTrusted())")
            return SelectedTextReadResult.none
        }

        switch probeSelectionViaAX(from: snapshot, maxCharacters: maxCharacters) {
        case .resolved(let result):
            return result
        case .needsCopyFallback(let reason):
            return await copyFallbackSelectionAsync(maxCharacters: maxCharacters, reason: reason)
        }
    }

    /// Synchronous AX-only selection probe. Returns `nil` only when AX could not determine
    /// the selection and an asynchronous clipboard copy fallback is needed.
    static func fastAXSelection(
        from snapshot: FocusedAXSnapshot?,
        maxCharacters: Int = maxSelectionCharacters
    ) -> SelectedTextReadResult? {
        guard let snapshot else {
            AppLog.info("Selection edit read result=none reason=no_frontmost_app axTrusted=\(AXIsProcessTrusted())")
            return SelectedTextReadResult.none
        }

        switch probeSelectionViaAX(from: snapshot, maxCharacters: maxCharacters) {
        case .resolved(let result):
            return result
        case .needsCopyFallback:
            return nil
        }
    }

    static func isNonSelectableRole(_ role: String) -> Bool {
        nonSelectableRoles.contains(role)
    }

    static func validate(_ text: String?, maxCharacters: Int = maxSelectionCharacters) -> SelectedTextReadResult {
        guard let text else { return .none }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .none }
        guard trimmed.count <= maxCharacters else { return .tooLong }
        return .text(trimmed)
    }

    private struct SelectedTextResult {
        let text: String?
        let axError: AXError

        var axErrorDescription: String {
            SelectedTextReader.axErrorDescription(axError)
        }
    }

    private static func probeSelectionViaAX(
        from snapshot: FocusedAXSnapshot,
        maxCharacters: Int
    ) -> AXSelectionProbe {
        let appName = snapshot.app.localizedName ?? "unknown"
        let bundleIdentifier = snapshot.app.bundleIdentifier ?? "unknown"
        AppLog.info(
            "Selection edit read start app=\(logValue(appName)) bundle=\(logValue(bundleIdentifier)) pid=\(snapshot.app.processIdentifier) axTrusted=\(snapshot.axTrusted)"
        )

        guard snapshot.axTrusted else {
            AppLog.info("Selection edit read result=none reason=accessibility_permission_denied")
            return .resolved(.none)
        }

        guard let focusedElement = snapshot.focusedElement else {
            AppLog.info(
                "Selection edit read result=none reason=focused_element_unavailable focusedAX=\(axErrorDescription(snapshot.focusedError)) focusedType=\(snapshot.focusedValueTypeDescription)"
            )
            return .needsCopyFallback(reason: "focused_element_unavailable")
        }

        return probeSelectionViaAX(
            focusedElement: focusedElement,
            role: snapshot.role,
            subrole: snapshot.subrole,
            selectedRangeLength: snapshot.selectedTextRange?.length,
            axTrusted: snapshot.axTrusted,
            maxCharacters: maxCharacters
        )
    }

    private static func probeSelectionViaAX(
        focusedElement: AXUIElement,
        role: String,
        subrole: String,
        selectedRangeLength: Int?,
        axTrusted: Bool,
        maxCharacters: Int
    ) -> AXSelectionProbe {
        if selectedRangeLength == 0 {
            AppLog.info(
                "Selection edit read result=none reason=empty_selected_range role=\(logValue(role)) subrole=\(logValue(subrole))"
            )
            return .resolved(.none)
        }

        if isNonSelectableRole(role) {
            AppLog.info(
                "Selection edit read result=none reason=non_selectable_role role=\(logValue(role)) subrole=\(logValue(subrole))"
            )
            return .resolved(.none)
        }

        let selectedResult = selectedText(in: focusedElement)
        guard selectedResult.axError == .success else {
            let rangeLength = selectedRangeLength ?? selectedTextRangeLength(in: focusedElement)
            if rangeLength == 0 {
                AppLog.info(
                    "Selection edit read result=none reason=empty_selected_range selectedAX=\(selectedResult.axErrorDescription) role=\(logValue(role)) subrole=\(logValue(subrole))"
                )
                return .resolved(.none)
            }
            guard axTrusted else {
                AppLog.info(
                    "Selection edit read result=none reason=accessibility_permission_denied role=\(logValue(role)) subrole=\(logValue(subrole))"
                )
                return .resolved(.none)
            }
            AppLog.info(
                "Selection edit read result=none reason=selected_text_unavailable selectedAX=\(selectedResult.axErrorDescription) role=\(logValue(role)) subrole=\(logValue(subrole))"
            )
            return .needsCopyFallback(reason: "selected_text_unavailable")
        }

        let result = validate(selectedResult.text, maxCharacters: maxCharacters)
        switch result {
        case .none:
            let rangeLength = selectedRangeLength ?? selectedTextRangeLength(in: focusedElement)
            if rangeLength == 0 {
                AppLog.info(
                    "Selection edit read result=none reason=empty_selected_range role=\(logValue(role)) subrole=\(logValue(subrole))"
                )
                return .resolved(.none)
            }
            guard axTrusted else {
                return .resolved(.none)
            }
            AppLog.info(
                "Selection edit read result=none reason=empty_selected_text role=\(logValue(role)) subrole=\(logValue(subrole))"
            )
            return .needsCopyFallback(reason: "empty_selected_text")
        case .tooLong:
            AppLog.info(
                "Selection edit read result=too_long selectedChars=\(selectedResult.text?.count ?? 0) maxChars=\(maxCharacters) role=\(logValue(role)) subrole=\(logValue(subrole))"
            )
        case .text(let text):
            AppLog.info(
                "Selection edit read result=text selectedChars=\(text.count) role=\(logValue(role)) subrole=\(logValue(subrole))"
            )
        }
        return .resolved(result)
    }

    private static func copyFallbackSelection(
        maxCharacters: Int,
        reason: String
    ) -> SelectedTextReadResult {
        if Thread.isMainThread {
            return MainActor.assumeIsolated {
                copyFallbackSelectionOnMain(maxCharacters: maxCharacters, reason: reason)
            }
        }

        let pasteboard = NSPasteboard.general
        let snapshot = ClipboardPasteboardSnapshot(from: pasteboard)
        AppLog.info(
            "Selection edit copy fallback start reason=\(reason) previousChangeCount=\(snapshot.changeCount) previousItems=\(snapshot.itemCount)"
        )

        postCommandC()
        let deadline = Date().addingTimeInterval(copyFallbackMaxDelay)
        while pasteboard.changeCount == snapshot.changeCount, Date() < deadline {
            RunLoop.current.run(until: min(Date().addingTimeInterval(copyFallbackPollInterval), deadline))
        }

        return finishCopyFallback(
            pasteboard: pasteboard,
            snapshot: snapshot,
            restoreSnapshot: snapshot,
            maxCharacters: maxCharacters
        )
    }

    @MainActor
    private static func copyFallbackSelectionOnMain(
        maxCharacters: Int,
        reason: String
    ) -> SelectedTextReadResult {
        let pasteboard = NSPasteboard.general
        let preservedOriginal = PasteHelper.suspendPendingRestore(in: pasteboard)
        let snapshot = ClipboardPasteboardSnapshot(from: pasteboard)
        AppLog.info(
            "Selection edit copy fallback start reason=\(reason) previousChangeCount=\(snapshot.changeCount) previousItems=\(snapshot.itemCount)"
        )

        postCommandC()
        let deadline = Date().addingTimeInterval(copyFallbackMaxDelay)
        while pasteboard.changeCount == snapshot.changeCount, Date() < deadline {
            RunLoop.current.run(until: min(Date().addingTimeInterval(copyFallbackPollInterval), deadline))
        }

        let didChangeClipboard = pasteboard.changeCount != snapshot.changeCount
        let result = finishCopyFallback(
            pasteboard: pasteboard,
            snapshot: snapshot,
            restoreSnapshot: preservedOriginal ?? snapshot,
            maxCharacters: maxCharacters
        )
        PasteHelper.resumePendingRestore(didReplaceClipboard: didChangeClipboard)
        return result
    }

    @MainActor
    private static func copyFallbackSelectionAsync(
        maxCharacters: Int,
        reason: String
    ) async -> SelectedTextReadResult {
        let pasteboard = NSPasteboard.general
        let preservedOriginal = PasteHelper.suspendPendingRestore(in: pasteboard)
        var didResumePasteRestore = false
        defer {
            if !didResumePasteRestore {
                PasteHelper.resumePendingRestore(didReplaceClipboard: false)
            }
        }

        let snapshot = ClipboardPasteboardSnapshot(from: pasteboard)
        AppLog.info(
            "Selection edit copy fallback async start reason=\(reason) previousChangeCount=\(snapshot.changeCount) previousItems=\(snapshot.itemCount)"
        )

        postCommandC()
        let deadline = ProcessInfo.processInfo.systemUptime + copyFallbackMaxDelay
        while pasteboard.changeCount == snapshot.changeCount,
              ProcessInfo.processInfo.systemUptime < deadline {
            if Task.isCancelled {
                break
            }
            let remainingSeconds = max(0, deadline - ProcessInfo.processInfo.systemUptime)
            let sleepNanoseconds = min(
                copyFallbackPollIntervalNanoseconds,
                UInt64(remainingSeconds * 1_000_000_000)
            )
            if sleepNanoseconds > 0 {
                try? await Task.sleep(nanoseconds: sleepNanoseconds)
            }
        }

        if Task.isCancelled {
            let copiedChangeCount = pasteboard.changeCount
            let didChangeClipboard = copiedChangeCount != snapshot.changeCount
            if didChangeClipboard {
                let copiedText = pasteboard.string(forType: .string)
                let targetSnapshot = preservedOriginal ?? snapshot
                _ = targetSnapshot.restore(
                    to: pasteboard,
                    ifChangeCountIs: copiedChangeCount,
                    andStringIs: copiedText
                )
            }
            didResumePasteRestore = true
            PasteHelper.resumePendingRestore(didReplaceClipboard: didChangeClipboard)
            return .none
        }

        let didChangeClipboard = pasteboard.changeCount != snapshot.changeCount
        let result = finishCopyFallback(
            pasteboard: pasteboard,
            snapshot: snapshot,
            restoreSnapshot: preservedOriginal ?? snapshot,
            maxCharacters: maxCharacters
        )
        didResumePasteRestore = true
        PasteHelper.resumePendingRestore(didReplaceClipboard: didChangeClipboard)
        return result
    }

    private static func finishCopyFallback(
        pasteboard: NSPasteboard,
        snapshot: ClipboardPasteboardSnapshot,
        restoreSnapshot: ClipboardPasteboardSnapshot,
        maxCharacters: Int
    ) -> SelectedTextReadResult {
        let copiedChangeCount = pasteboard.changeCount
        guard copiedChangeCount != snapshot.changeCount else {
            AppLog.info("Selection edit copy fallback result=none reason=clipboard_unchanged")
            return .none
        }

        let copiedText = pasteboard.string(forType: .string)
        let result = validate(copiedText, maxCharacters: maxCharacters)
        let restored = restoreSnapshot.restore(
            to: pasteboard,
            ifChangeCountIs: copiedChangeCount,
            andStringIs: copiedText
        )
        if !restored {
            AppLog.info("Selection edit copy fallback skipped clipboard restore: clipboard changed")
        }

        switch result {
        case .none:
            AppLog.info(
                "Selection edit copy fallback result=none reason=empty_copied_text copiedChangeCount=\(copiedChangeCount)"
            )
        case .tooLong:
            AppLog.info(
                "Selection edit copy fallback result=too_long copiedChars=\(copiedText?.count ?? 0) maxChars=\(maxCharacters) copiedChangeCount=\(copiedChangeCount)"
            )
        case .text(let text):
            AppLog.info(
                "Selection edit copy fallback result=text selectedChars=\(text.count) copiedChangeCount=\(copiedChangeCount)"
            )
        }
        return result
    }

    private static func postCommandC() {
        let source = CGEventSource(stateID: .hidSystemState)
        let keyDown = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: true)
        keyDown?.flags = .maskCommand
        let keyUp = CGEvent(keyboardEventSource: source, virtualKey: 0x08, keyDown: false)
        keyUp?.flags = .maskCommand

        keyDown?.post(tap: .cghidEventTap)
        keyUp?.post(tap: .cghidEventTap)
    }

    private static func selectedText(in element: AXUIElement) -> SelectedTextResult {
        var selectedValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextAttribute as CFString,
            &selectedValue
        )
        guard result == .success else {
            return SelectedTextResult(text: nil, axError: result)
        }
        return SelectedTextResult(text: selectedValue as? String, axError: result)
    }

    private static func selectedTextRangeLength(in element: AXUIElement) -> Int? {
        var rangeValue: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(
            element,
            kAXSelectedTextRangeAttribute as CFString,
            &rangeValue
        )
        guard result == .success, let rangeValue else {
            return nil
        }
        return TextInputFocusCheck.decodeAXTextRange(from: rangeValue)?.length
    }

    private static func axErrorDescription(_ error: AXError) -> String {
        switch error {
        case .success:
            "success"
        case .failure:
            "failure"
        case .illegalArgument:
            "illegal_argument"
        case .invalidUIElement:
            "invalid_ui_element"
        case .invalidUIElementObserver:
            "invalid_ui_element_observer"
        case .cannotComplete:
            "cannot_complete"
        case .attributeUnsupported:
            "attribute_unsupported"
        case .actionUnsupported:
            "action_unsupported"
        case .notificationUnsupported:
            "notification_unsupported"
        case .notImplemented:
            "not_implemented"
        case .notificationAlreadyRegistered:
            "notification_already_registered"
        case .notificationNotRegistered:
            "notification_not_registered"
        case .apiDisabled:
            "api_disabled"
        case .noValue:
            "no_value"
        case .parameterizedAttributeUnsupported:
            "parameterized_attribute_unsupported"
        case .notEnoughPrecision:
            "not_enough_precision"
        @unknown default:
            "unknown_\(error.rawValue)"
        }
    }

    private static func logValue(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
            .replacingOccurrences(of: " ", with: "_")
    }
}
