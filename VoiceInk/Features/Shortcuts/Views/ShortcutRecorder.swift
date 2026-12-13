import AppKit
import Carbon.HIToolbox
import SwiftUI

struct ShortcutRecorder: View {
    let action: ShortcutAction
    let defaultShortcut: Shortcut?
    let isCompact: Bool
    let emptyTitle: LocalizedStringKey?
    let showsClearButton: Bool
    let onShortcutChanged: () -> Void

    @StateObject private var recorder = ShortcutRecorderModel()
    @Environment(\.isEnabled) private var isEnabled
    @State private var recorderID = UUID()
    @State private var shortcut: Shortcut?
    @State private var isCleared: Bool

    init(
        action: ShortcutAction,
        defaultShortcut: Shortcut? = nil,
        isCompact: Bool = false,
        emptyTitle: LocalizedStringKey? = nil,
        showsClearButton: Bool = false,
        onShortcutChanged: @escaping () -> Void = {}
    ) {
        self.action = action
        self.defaultShortcut = defaultShortcut
        self.isCompact = isCompact
        self.emptyTitle = emptyTitle
        self.showsClearButton = showsClearButton
        self.onShortcutChanged = onShortcutChanged
        _shortcut = State(initialValue: ShortcutStore.shortcut(for: action))
        _isCleared = State(initialValue: ShortcutStore.isShortcutCleared(for: action))
    }

    var body: some View {
        HStack(spacing: isCompact ? 3 : 5) {
            Button {
                if recorder.isRecording {
                    recorder.cancel()
                } else {
                    NotificationCenter.default.post(
                        name: Self.shortcutRecordingDidStart,
                        object: recorderID
                    )
                    recorder.start(action: action) { newShortcut in
                        shortcut = newShortcut
                        isCleared = false
                        onShortcutChanged()
                    }
                }
            } label: {
                ShortcutVisualization(
                    shortcut: displayedShortcut,
                    isRecording: recorder.isRecording,
                    isCompact: isCompact,
                    emptyTitle: emptyTitle
                )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(accessibilityLabel)
            .help(accessibilityLabel)

            if showsClearButton && displayedShortcut != nil && !recorder.isRecording {
                Button {
                    clearShortcut()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: isCompact ? 11.5 : 13))
                        .symbolRenderingMode(.hierarchical)
                        .foregroundStyle(.secondary)
                        .frame(width: 22, height: 24)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("清除快捷键")
                .accessibilityLabel("清除\(action.displayName)快捷键")
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: ShortcutStore.shortcutDidChange)) { notification in
            guard let changedAction = notification.object as? ShortcutAction, changedAction == action else { return }
            shortcut = ShortcutStore.shortcut(for: action)
            isCleared = ShortcutStore.isShortcutCleared(for: action)
        }
        .onReceive(NotificationCenter.default.publisher(for: Self.shortcutRecordingDidStart)) { notification in
            guard let activeRecorderID = notification.object as? UUID, activeRecorderID != recorderID else { return }
            recorder.cancel()
        }
        .onChange(of: action) { _, newAction in
            recorder.cancel()
            recorderID = UUID()
            shortcut = ShortcutStore.shortcut(for: newAction)
            isCleared = ShortcutStore.isShortcutCleared(for: newAction)
        }
        .onChange(of: isEnabled) { _, enabled in
            if !enabled { recorder.cancel() }
        }
        .onDisappear {
            recorder.cancel()
        }
    }

    private var accessibilityLabel: String {
        if recorder.isRecording {
            return recorder.previewShortcut?.displayString ?? "请按新快捷键，再次点击可取消"
        }

        return "\(action.displayName) · \(displayedShortcut?.displayString ?? "未设置")，点击录入"
    }

    private var displayedShortcut: Shortcut? {
        if recorder.isRecording {
            return recorder.previewShortcut
        }

        if let shortcut {
            return shortcut
        }

        if showsClearButton && isCleared {
            return nil
        }

        return defaultShortcut
    }

    private func clearShortcut() {
        ShortcutStore.setShortcut(nil, for: action)
        shortcut = nil
        isCleared = true
        onShortcutChanged()
    }

    private static let shortcutRecordingDidStart = Notification.Name("ShortcutRecorderRecordingDidStart")
}

struct ShortcutVisualization: View {
    let shortcut: Shortcut?
    let isRecording: Bool
    var isCompact = false
    var emptyTitle: LocalizedStringKey? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let shortcut {
                ForEach(Array(shortcut.displayTokens.enumerated()), id: \.offset) { _, token in
                    ShortcutKeyCap(title: token, isRecording: isRecording, isCompact: isCompact)
                }
            } else {
                Text(
                    isRecording
                        ? LocalizedStringKey("请按键…")
                        : (emptyTitle ?? LocalizedStringKey("Record"))
                )
                .font(.system(size: isCompact ? 11 : 12, weight: .medium))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(isRecording ? Color.primary : WorkspaceSurface.iris)
                .padding(.horizontal, isCompact ? 4 : 6)
            }
        }
        .padding(isCompact ? 2 : 4)
        .frame(minWidth: shortcut == nil ? (isCompact ? 68 : 96) : nil, minHeight: isCompact ? 22 : 26)
        .fixedSize(horizontal: true, vertical: false)
        .background {
            RoundedRectangle(cornerRadius: 6)
                .fill(isRecording ? AppTheme.Accent.fill
                      : shortcut == nil ? WorkspaceSurface.iris.opacity(0.08) : AppTheme.Surface.control)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .stroke(isRecording ? AppTheme.Accent.border
                        : shortcut == nil ? WorkspaceSurface.iris.opacity(0.24) : AppTheme.Border.subtle, lineWidth: 1)
        }
    }
}

private struct ShortcutKeyCap: View {
    let title: String
    let isRecording: Bool
    let isCompact: Bool

    var body: some View {
        Text(title)
            .font(.system(size: isCompact ? 9 : 11, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .foregroundStyle(foregroundColor)
            .padding(.horizontal, isCompact ? 4 : 5)
            .frame(minHeight: isCompact ? 14 : 18)
            .background {
                RoundedRectangle(cornerRadius: isCompact ? 3 : 4)
                    .fill(backgroundColor)
            }
            .overlay {
                RoundedRectangle(cornerRadius: isCompact ? 3 : 4)
                    .stroke(borderColor, lineWidth: 1)
            }
    }

    private var foregroundColor: Color {
        Color(NSColor.textBackgroundColor)
    }

    private var backgroundColor: Color {
        Color(NSColor.labelColor)
    }

    private var borderColor: Color {
        isRecording ? AppTheme.Accent.foreground : foregroundColor.opacity(0.28)
    }
}

@MainActor
final class ShortcutRecorderModel: ObservableObject {
    private static weak var activeRecorder: ShortcutRecorderModel?
    private static var activeRecorderID: UUID?

    private let recorderID = UUID()
    private let notificationCenter: NotificationCenter
    private let recordingWindow: @MainActor () -> NSWindow?
    private var focusObservers: [NSObjectProtocol] = []

    @Published var isRecording = false
    @Published var previewShortcut: Shortcut?

    private var localMonitor: Any?
    private var onCapture: ((Shortcut) -> Void)?
    private var activeAction: ShortcutAction?
    private var pendingModifierShortcut: Shortcut?
    private var peakModifierFlags: NSEvent.ModifierFlags = []

    init(notificationCenter: NotificationCenter = .default,
         recordingWindow: @escaping @MainActor () -> NSWindow? = { NSApp.keyWindow }) {
        self.notificationCenter = notificationCenter
        self.recordingWindow = recordingWindow
    }

    isolated deinit {
        removeRecordingMonitor()
        resetRecordingState()
    }

    func start(action: ShortcutAction, onCapture: @escaping (Shortcut) -> Void) {
        Self.activeRecorder?.cancel()
        cancel()

        activeAction = action
        self.onCapture = onCapture
        isRecording = true
        Self.activeRecorder = self
        Self.activeRecorderID = recorderID
        previewShortcut = nil
        ShortcutDiagnostics.setCaptureAction(action)
        ShortcutDiagnostics.notice("capture action=\(action.storageName) result=started")
        installRecordingMonitor()
        guard localMonitor != nil else {
            cancel()
            return
        }
        observeFocusLoss()
    }

    func cancel() {
        if isRecording {
            ShortcutDiagnostics.notice("capture action=\(activeAction?.storageName ?? "unknown") result=cancelled")
        }
        removeRecordingMonitor()
        resetRecordingState()
    }

    private func finish(with shortcut: Shortcut) {
        guard let activeAction else {
            cancel()
            return
        }

        if let validationError = ShortcutValidator.validationError(for: shortcut, action: activeAction) {
            ShortcutDiagnostics.notice("capture action=\(activeAction.storageName) result=rejected reason=\(validationError.diagnosticReason) shortcut={\(shortcut.diagnosticDescription)}")
            cancel()
            showErrorNotification(validationError.notificationTitle(for: shortcut))
            return
        }

        let capture = onCapture
        ShortcutDiagnostics.notice("capture action=\(activeAction.storageName) result=accepted shortcut={\(shortcut.diagnosticDescription)}")
        removeRecordingMonitor()
        resetRecordingState()

        ShortcutStore.setShortcut(shortcut, for: activeAction)
        capture?(shortcut)
    }

    private func resetRecordingState() {
        removeFocusObservers()
        if Self.activeRecorderID == recorderID {
            Self.activeRecorder = nil
            Self.activeRecorderID = nil
            ShortcutDiagnostics.setCaptureAction(nil)
        }
        isRecording = false
        previewShortcut = nil
        onCapture = nil
        activeAction = nil
        pendingModifierShortcut = nil
        peakModifierFlags = []
    }

    private func observeFocusLoss() {
        let recordingID = recorderID
        var observations: [(Notification.Name, AnyObject?)] = [(NSApplication.didResignActiveNotification, nil)]
        if let window = recordingWindow() {
            observations.append((NSWindow.didResignKeyNotification, window))
        }
        for (name, object) in observations {
            focusObservers.append(notificationCenter.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard Self.activeRecorderID == recordingID else { return }
                    self?.cancel()
                }
            })
        }
    }

    private func removeFocusObservers() {
        for observer in focusObservers {
            notificationCenter.removeObserver(observer)
        }
        focusObservers.removeAll()
    }

    private func showErrorNotification(_ title: String) {
        Task { @MainActor in
            NotificationManager.shared.showNotification(
                title: title,
                type: .error
            )
        }
    }

    private func installRecordingMonitor() {
        localMonitor = NSEvent.addLocalMonitorForEvents(
            matching: [.keyDown, .flagsChanged, .otherMouseDown]
        ) { [weak self] event in
            guard let self else { return event }
            let shouldConsume = self.handleRecordingEvent(event)
            return shouldConsume ? nil : event
        }
        if localMonitor == nil {
            ShortcutDiagnostics.error("capture action=\(activeAction?.storageName ?? "unknown") result=monitor-install-failed")
        }
    }

    private func removeRecordingMonitor() {
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }

    private func handleRecordingEvent(_ event: NSEvent) -> Bool {
        guard isRecording else {
            return false
        }

        switch event.type {
        case .keyDown:
            return handleKeyDown(keyCode: event.keyCode, modifierFlags: event.modifierFlags)
        case .flagsChanged:
            return handleFlagsChanged(keyCode: event.keyCode, modifierFlags: event.modifierFlags)
        case .otherMouseDown:
            return handleMouseDown(buttonNumber: event.buttonNumber, modifierFlags: event.modifierFlags)
        default:
            return false
        }
    }

    private func handleKeyDown(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        let modifiers = Shortcut.normalizedModifierFlags(modifierFlags, forKeyCode: keyCode)

        if keyCode == UInt16(kVK_Escape), modifiers.isEmpty {
            if activeAction == .cancelRecorder {
                let shortcut = Shortcut.key(keyCode: keyCode, modifierFlags: modifiers)
                previewShortcut = shortcut
                finish(with: shortcut)
            } else {
                cancel()
            }
            return true
        }

        guard !Shortcut.isModifierKeyCode(keyCode) else {
            return true
        }

        let shortcut = Shortcut.key(keyCode: keyCode, modifierFlags: modifiers)
        previewShortcut = shortcut
        finish(with: shortcut)
        return true
    }

    private func handleMouseDown(buttonNumber: Int, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        guard let buttonNumber = UInt16(exactly: buttonNumber),
            Shortcut.isSupportedMouseButtonNumber(buttonNumber)
        else {
            return false
        }

        let shortcut = Shortcut.mouseButton(
            buttonNumber: buttonNumber,
            modifierFlags: Shortcut.normalizedModifierFlags(modifierFlags, forKeyCode: nil)
        )
        previewShortcut = shortcut
        finish(with: shortcut)
        return true
    }

    private func handleFlagsChanged(keyCode: UInt16, modifierFlags: NSEvent.ModifierFlags) -> Bool {
        let modifiers = Shortcut.normalizedModifierFlags(modifierFlags, forKeyCode: keyCode)

        if modifiers.isEmpty,
            Shortcut.isFunctionKeyCode(keyCode),
            Shortcut.normalizedModifierFlags(modifierFlags, forKeyCode: nil).contains(.function)
        {
            return true
        }

        if !modifiers.isEmpty {
            peakModifierFlags.formUnion(modifiers)
            let singleModifierKeyCode = Shortcut.modifierKeyCodeForSingleModifierEvent(
                keyCode: keyCode,
                modifiers: peakModifierFlags
            )
            let shortcut = Shortcut.modifierOnly(
                keyCode: singleModifierKeyCode,
                modifierFlags: peakModifierFlags
            )

            pendingModifierShortcut = shortcut
            previewShortcut = shortcut
            return true
        }

        if let pendingModifierShortcut {
            finish(with: pendingModifierShortcut)
        }

        return true
    }
}
