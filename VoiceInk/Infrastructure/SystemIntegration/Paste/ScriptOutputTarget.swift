// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import ApplicationServices

/// Snapshot only identity, never values, selection, window title or clipboard.
/// An inaccessible or ambiguous target must fall back to a user-initiated copy.
struct ScriptOutputTarget: @unchecked Sendable {
    let pid: pid_t
    let window: AXUIElement
    let focus: AXUIElement

    @MainActor
    static func capture() -> Task<ScriptOutputTarget?, Never>? {
        guard let pid = frontmost else { return nil }
        return Task { await readFocus(pid: pid) }
    }

    @MainActor private static var frontmost: pid_t? {
        guard !NSApp.isActive, let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return nil }
        return app.processIdentifier
    }

    @MainActor
    func stillFocused() async -> Bool {
        guard Self.frontmost == pid, !Task.isCancelled,
              let current = await Self.readFocus(pid: pid) else { return false }
        return !Task.isCancelled && Self.frontmost == pid && matches(current)
    }

    func matches(_ other: ScriptOutputTarget?) -> Bool {
        guard let other else { return false }
        return pid == other.pid && CFEqual(window, other.window) && CFEqual(focus, other.focus)
    }

    @concurrent
    private static func readFocus(pid: pid_t) async -> ScriptOutputTarget? {
        guard !Task.isCancelled, ControlPermission.isGranted else { return nil }
        let system = AXUIElementCreateSystemWide()
        let app = AXUIElementCreateApplication(pid)
        func element(_ owner: AXUIElement, _ name: String) -> AXUIElement? {
            AXUIElementSetMessagingTimeout(owner, 0.04)
            var value: CFTypeRef?
            guard AXUIElementCopyAttributeValue(owner, name as CFString, &value) == .success,
                  let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
            return (value as! AXUIElement)
        }
        var targetPID: pid_t = 0
        guard let focus = element(system, kAXFocusedUIElementAttribute),
              AXUIElementGetPid(focus, &targetPID) == .success, targetPID == pid,
              let window = element(app, kAXFocusedWindowAttribute) else { return nil }
        return Self(pid: pid, window: window, focus: focus)
    }
}
