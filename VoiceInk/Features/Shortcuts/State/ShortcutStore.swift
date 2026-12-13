import Foundation
import os

/// A mode without an override follows the shared gesture. The backup key already
/// has its own gesture selection, so it only needs an optional timing override.
struct RecordingGestureOverride: Codable, Equatable {
    var mode: RecordingShortcutManager.Mode?
    var doubleTap: RecordingDoubleTapSettings
}

enum ShortcutStore {
    static let shortcutDidChange = Notification.Name("ShortcutStoreShortcutDidChange")
    static let timingDidChange = Notification.Name("ShortcutStoreTimingDidChange")

    private struct CacheState {
        var resolvedShortcuts: [ShortcutAction: Shortcut?] = [:]
        var clearedFlags: [ShortcutAction: Bool] = [:]
    }

    /// Shortcut lookups execute inside SwiftUI view bodies and global event-tap refreshes;
    /// caching resolved entries avoids repeated UserDefaults reads and JSON decoding.
    private static let cache = OSAllocatedUnfairLock(initialState: CacheState())

    private static func gestureKey(_ action: ShortcutAction) -> String {
        "RecordingGesture_\(action.storageName)"
    }

    static func gesture(for action: ShortcutAction) -> RecordingGestureOverride? {
        guard let data = UserDefaults.standard.data(forKey: gestureKey(action)) else { return nil }
        return try? JSONDecoder().decode(RecordingGestureOverride.self, from: data)
    }

    static func setGesture(_ gesture: RecordingGestureOverride?, for action: ShortcutAction) {
        switch action {
        case .mode, .secondaryRecording: break
        default: return
        }
        let previous = self.gesture(for: action)
        guard previous != gesture else { return }
        if let gesture {
            guard shortcut(for: action) != nil, let data = try? JSONEncoder().encode(gesture) else { return }
            UserDefaults.standard.set(data, forKey: gestureKey(action))
        } else {
            UserDefaults.standard.removeObject(forKey: gestureKey(action))
        }
        // Timing is read on the next key press. Only a change in gesture type needs
        // to rebuild the event-tap bindings or update the home card.
        let name = previous?.mode == gesture?.mode ? timingDidChange : shortcutDidChange
        NotificationCenter.default.post(name: name, object: action)
    }

    static func rawShortcut(for action: ShortcutAction) -> Shortcut? {
        guard let data = shortcutData(for: action) else { return nil }
        do {
            return try JSONDecoder().decode(Shortcut.self, from: data)
        } catch {
            ShortcutDiagnostics.storageError(action: action, operation: "decode")
            return nil
        }
    }

    static func shortcut(for action: ShortcutAction) -> Shortcut? {
        guard action.isStored else {
            return nil
        }

        if let cached = cache.withLock({ $0.resolvedShortcuts[action] }) {
            return cached
        }

        let resolved: Shortcut? = isShortcutCleared(for: action) ? nil : rawShortcut(for: action)
        cache.withLock { state in
            state.resolvedShortcuts[action] = resolved
        }
        return resolved
    }

    static func setShortcut(_ shortcut: Shortcut?, for action: ShortcutAction) {
        guard action.isStored else {
            return
        }

        if let shortcut, let error = ShortcutValidator.validationError(for: shortcut, action: action) {
            ShortcutDiagnostics.notice("store action=\(action.storageName) result=rejected reason=\(error.diagnosticReason) shortcut={\(shortcut.diagnosticDescription)}")
            return
        }

        if let shortcut,
            let data = try? JSONEncoder().encode(shortcut)
        {
            UserDefaults.standard.set(data, forKey: action.userDefaultsKey)
            UserDefaults.standard.removeObject(forKey: clearedUserDefaultsKey(for: action))
            ShortcutMigration.removeLegacyCustomRecordingShortcut(for: action)
            ShortcutMigration.removeLegacyKeyboardShortcut(for: action)
            cache.withLock { state in
                state.resolvedShortcuts[action] = shortcut
                state.clearedFlags[action] = false
            }
            ShortcutDiagnostics.notice("store action=\(action.storageName) result=saved shortcut={\(shortcut.diagnosticDescription)}")
        } else {
            if shortcut != nil {
                ShortcutDiagnostics.storageError(action: action, operation: "encode")
            }
            UserDefaults.standard.removeObject(forKey: action.userDefaultsKey)
            UserDefaults.standard.removeObject(forKey: gestureKey(action))
            UserDefaults.standard.set(true, forKey: clearedUserDefaultsKey(for: action))
            ShortcutMigration.removeLegacyCustomRecordingShortcut(for: action)
            ShortcutMigration.removeLegacyKeyboardShortcut(for: action)
            cache.withLock { state in
                state.resolvedShortcuts[action] = Optional<Shortcut>.none
                state.clearedFlags[action] = true
            }
            ShortcutDiagnostics.notice("store action=\(action.storageName) result=cleared")
        }

        NotificationCenter.default.post(
            name: shortcutDidChange,
            object: action
        )
    }

    static func seedShortcut(
        _ shortcut: Shortcut,
        for action: ShortcutAction,
        replacingCleared: Bool = false
    ) {
        guard action.isStored,
            rawShortcut(for: action) == nil,
            replacingCleared || !isShortcutCleared(for: action)
        else {
            return
        }

        setShortcut(shortcut, for: action)
    }

    static func removeShortcutStorage(for action: ShortcutAction) {
        guard action.isStored else {
            return
        }

        UserDefaults.standard.removeObject(forKey: action.userDefaultsKey)
        UserDefaults.standard.removeObject(forKey: gestureKey(action))
        UserDefaults.standard.removeObject(forKey: clearedUserDefaultsKey(for: action))
        ShortcutMigration.removeLegacyCustomRecordingShortcut(for: action)
        ShortcutMigration.removeLegacyKeyboardShortcut(for: action)
        cache.withLock { state in
            state.resolvedShortcuts[action] = Optional<Shortcut>.none
            state.clearedFlags[action] = false
        }
        ShortcutDiagnostics.notice("store action=\(action.storageName) result=removed")
        NotificationCenter.default.post(
            name: shortcutDidChange,
            object: action
        )
    }

    static func invalidateCache(for action: ShortcutAction? = nil) {
        cache.withLock { state in
            if let action {
                state.resolvedShortcuts.removeValue(forKey: action)
                state.clearedFlags.removeValue(forKey: action)
            } else {
                state.resolvedShortcuts.removeAll()
                state.clearedFlags.removeAll()
            }
        }
    }

    static func shortcuts(for actions: [ShortcutAction]) -> [ShortcutAction: Shortcut] {
        actions.reduce(into: [:]) { result, action in
            if let shortcut = shortcut(for: action) {
                result[action] = shortcut
            }
        }
    }

    private static func shortcutData(for action: ShortcutAction) -> Data? {
        UserDefaults.standard.data(forKey: action.userDefaultsKey)
    }

    static func isShortcutCleared(for action: ShortcutAction) -> Bool {
        if let cached = cache.withLock({ $0.clearedFlags[action] }) {
            return cached
        }
        let value = UserDefaults.standard.bool(forKey: clearedUserDefaultsKey(for: action))
        cache.withLock { state in
            state.clearedFlags[action] = value
        }
        return value
    }

    private static func clearedUserDefaultsKey(for action: ShortcutAction) -> String {
        "\(action.userDefaultsKey)_cleared"
    }
}
