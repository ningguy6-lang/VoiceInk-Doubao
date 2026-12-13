import AppKit
import ApplicationServices

enum SelectedTextReading: Sendable {
    case text(String), empty, unavailable
}

@MainActor
enum SelectedTextService {
    private static let selectedTextWordLimit = 2_500
    // Languages without spaces, long URLs and binary-looking selections can
    // otherwise pass the word limit intact. Never send an incomplete selection.
    private static let selectionByteLimit = 64 * 1024

    /// An unavailable selection is simply omitted. Never synthesize a Copy command.
    static func fetchSelectedText(
        isEnabled: Bool,
        hasPermission: () -> Bool = { ControlPermission.isGranted },
        frontmost: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier },
        read: (pid_t) async -> SelectedTextReading = { pid in
            await Task.detached(priority: .userInitiated) {
                SelectionAccessibility.read(processID: pid)
            }.value
        }
    ) async -> String? {
        guard isEnabled, !Task.isCancelled, hasPermission(), let pid = frontmost(),
            pid != ProcessInfo.processInfo.processIdentifier
        else { return nil }
        guard case let .text(text) = await read(pid), !Task.isCancelled, frontmost() == pid else { return nil }
        return normalizedSelection(text)
    }

    /// Words are whitespace-separated; preserve the original formatting within the limit.
    private static func normalizedSelection(_ text: String?) -> String? {
        guard let text, text.utf8.count <= selectionByteLimit, let text = normalized(text) else { return nil }
        let words = text.split(maxSplits: selectedTextWordLimit, whereSeparator: \.isWhitespace)
        guard words.count > selectedTextWordLimit else { return text }
        return String(text[..<words[selectedTextWordLimit - 1].endIndex])
    }

    private static func normalized(_ text: String?) -> String? {
        guard let text else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

private enum SelectionAccessibility {
    private static let timeout: Float = 0.1

    static func read(processID: pid_t) -> SelectedTextReading {
        let app = AXUIElementCreateApplication(processID)
        AXUIElementSetMessagingTimeout(app, timeout)
        guard let element = elementAttribute(kAXFocusedUIElementAttribute as CFString, from: app) else { return .unavailable }
        AXUIElementSetMessagingTimeout(element, timeout)
        var value: CFTypeRef?
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextAttribute as CFString, &value) == .success,
            let text = value as? String {
            if !text.isEmpty { return .text(text) }
        }
        value = nil
        if AXUIElementCopyAttributeValue(element, "AXSelectedTextMarkerRange" as CFString, &value) == .success,
            let range = value {
            var text: CFTypeRef?
            if AXUIElementCopyParameterizedAttributeValue(element, "AXStringForTextMarkerRange" as CFString, range, &text) == .success,
                let selected = text as? String {
                if !selected.isEmpty { return .text(selected) }
            }
        }
        value = nil
        if AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &value) == .success,
            let value, CFGetTypeID(value) == AXValueGetTypeID() {
            var range = CFRange()
            if AXValueGetValue(value as! AXValue, .cfRange, &range), range.location >= 0, range.length >= 0 {
                if range.length == 0 { return .empty }
                else if let rangeValue = AXValueCreate(.cfRange, &range) {
                    var text: CFTypeRef?
                    if AXUIElementCopyParameterizedAttributeValue(element, kAXStringForRangeParameterizedAttribute as CFString, rangeValue, &text) == .success,
                        let selected = text as? String, !selected.isEmpty { return .text(selected) }
                }
            }
        }
        return .unavailable
    }

    private static func elementAttribute(_ name: CFString, from element: AXUIElement) -> AXUIElement? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name, &value) == .success,
            let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }
}
