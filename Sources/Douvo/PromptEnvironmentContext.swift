import AppKit
import ApplicationServices
import Foundation

struct PromptEnvironmentSnapshot: Sendable, Equatable {
    let text: String
    let activeAppBundleID: String

    static let empty = PromptEnvironmentSnapshot(
        text: "",
        activeAppBundleID: ""
    )
}

enum PromptEnvironmentContext {
    private static let englishWeekdays = [
        "Sunday",
        "Monday",
        "Tuesday",
        "Wednesday",
        "Thursday",
        "Friday",
        "Saturday"
    ]

    static func capture() -> PromptEnvironmentSnapshot {
        capture(focusedSnapshot: nil)
    }

    static func capture(focusedSnapshot: FocusedAXSnapshot?) -> PromptEnvironmentSnapshot {
        var lines: [String] = []
        var activeAppBundleID = ""

        if LocalLLMSettingsStore.includeCurrentTimeContext {
            lines.append(contentsOf: formatCurrentTimeLines(for: Date(), timeZone: .current))
        }

        if LocalLLMSettingsStore.includeFrontmostAppContext {
            let frontmostApp = frontmostAppSnapshot(focusedSnapshot: focusedSnapshot)
            lines.append(contentsOf: frontmostApp.lines)
            activeAppBundleID = frontmostApp.bundleID
        }

        return PromptEnvironmentSnapshot(
            text: lines.joined(separator: "\n"),
            activeAppBundleID: activeAppBundleID
        )
    }

    static func current() -> String {
        capture().text
    }

    static func formatCurrentTimeLines(
        for date: Date,
        timeZone: TimeZone = .current
    ) -> [String] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .weekday],
            from: date
        )
        let year = components.year ?? 0
        let month = components.month ?? 0
        let day = components.day ?? 0
        let hour = components.hour ?? 0
        let minute = components.minute ?? 0
        let weekdayIndex = (components.weekday ?? 1) - 1
        let weekday = englishWeekdays.indices.contains(weekdayIndex)
            ? englishWeekdays[weekdayIndex]
            : "Sunday"

        let formattedTime = String(
            format: "%04d-%02d-%02d %02d:%02d",
            year, month, day, hour, minute
        )

        return [
            "current_time: \(formattedTime)",
            "weekday: \(weekday)",
            "timezone: \(timeZone.identifier)"
        ]
    }

    private static func frontmostAppSnapshot(
        focusedSnapshot: FocusedAXSnapshot?
    ) -> (lines: [String], bundleID: String) {
        guard let app = focusedSnapshot?.app ?? NSWorkspace.shared.frontmostApplication else {
            return ([], "")
        }

        var lines: [String] = []
        if let appName = sanitized(app.localizedName) {
            lines.append("frontmost_app: \(appName)")
        }

        if LocalLLMSettingsStore.includeWindowTitleContext,
           let windowTitle = frontmostWindowTitle(
               for: app,
               preFetchedAppElement: focusedSnapshot?.appElement
           ),
           let sanitizedTitle = sanitized(windowTitle) {
            lines.append("window_title: \(sanitizedTitle)")
        }

        return (lines, sanitized(app.bundleIdentifier) ?? "")
    }

    private static func frontmostWindowTitle(
        for app: NSRunningApplication,
        preFetchedAppElement: AXUIElement? = nil
    ) -> String? {
        let element = preFetchedAppElement ?? AXUIElementCreateApplication(app.processIdentifier)
        TextInputFocusCheck.applyMessagingTimeout(element)

        var focusedWindow: CFTypeRef?
        let focusedResult = AXUIElementCopyAttributeValue(
            element,
            kAXFocusedWindowAttribute as CFString,
            &focusedWindow
        )
        guard focusedResult == .success,
              let window = focusedWindow else {
            return nil
        }
        guard CFGetTypeID(window) == AXUIElementGetTypeID() else {
            return nil
        }

        let windowElement = window as! AXUIElement
        TextInputFocusCheck.applyMessagingTimeout(windowElement)

        var titleValue: CFTypeRef?
        let titleResult = AXUIElementCopyAttributeValue(
            windowElement,
            kAXTitleAttribute as CFString,
            &titleValue
        )
        guard titleResult == .success else {
            return nil
        }

        return titleValue as? String
    }

    private static func sanitized(_ value: String?) -> String? {
        guard let value else { return nil }
        let collapsed = value
            .replacingOccurrences(of: "\r", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !collapsed.isEmpty else { return nil }
        return String(collapsed.prefix(160))
    }
}
