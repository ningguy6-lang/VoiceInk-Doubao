import AppKit
import SwiftUI

enum AppWindowLayout {
    static let minimumWidth: CGFloat = 980
    static let defaultWidth: CGFloat = 1180
    static let minimumHeight: CGFloat = 700
    static let defaultHeight: CGFloat = 760
    static let width: CGFloat = defaultWidth
}

enum AppWindowID {
    static let main = "main"
}

/// Tracks whether the main window's SwiftUI content hierarchy should stay mounted.
/// Setting `isContentMounted = false` on close guarantees full UI/ViewGraph teardown
/// for ultra-lightweight background operation.
@MainActor
final class MainWindowLifecycle: ObservableObject {
    static let shared = MainWindowLifecycle()

    @Published private(set) var isContentMounted = false

    private init() {}

    func markOpening() {
        if !isContentMounted {
            isContentMounted = true
        }
    }

    func markClosed() {
        if isContentMounted {
            isContentMounted = false
        }
    }
}

enum WindowDiagnostics {
    static func visibleUserFacingWindows(excluding excludedWindow: NSWindow? = nil) -> [NSWindow] {
        NSApplication.shared.windows.filter { window in
            if let excludedWindow, window == excludedWindow {
                return false
            }

            return window.isVisible && window.level == .normal && window.styleMask.contains(.titled)
        }
    }
}

enum AppPresentationPolicy {
    static func activateForUserFacingWindow() {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    static func restoreAccessoryIfNeededAfterUserFacingWindowClosed() {
        DispatchQueue.main.async {
            let menuBarOnly = UserDefaults.standard.bool(forKey: "IsMenuBarOnly")
            let hasVisibleUserWindows = !WindowDiagnostics.visibleUserFacingWindows().isEmpty

            guard menuBarOnly else { return }
            guard !hasVisibleUserWindows else { return }

            NSApplication.shared.setActivationPolicy(.accessory)
            NSApplication.shared.deactivate()
        }
    }
}

class WindowManager: NSObject {
    static let shared = WindowManager()

    private static let mainWindowIdentifier = NSUserInterfaceItemIdentifier("com.prakashjoshipax.voiceink.mainWindow")
    private static let mainWindowAutosaveName = NSWindow.FrameAutosaveName("VoiceInkMainWindowFrame")

    private weak var mainWindow: NSWindow?
    private var didApplyInitialPlacement = false
    private var shouldShowNextConfiguredMainWindow = false

    private override init() {
        super.init()
    }

    func prepareForUserRequestedMainWindow() {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                MainWindowLifecycle.shared.markOpening()
            }
        } else {
            DispatchQueue.main.async {
                MainWindowLifecycle.shared.markOpening()
            }
        }
        guard !shouldShowNextConfiguredMainWindow else { return }
        shouldShowNextConfiguredMainWindow = true
    }

    func configureWindow(_ window: NSWindow) {
        if let existingWindow = NSApplication.shared.windows.first(where: {
            $0.identifier == Self.mainWindowIdentifier && $0 != window
        }) {
            window.close()
            if shouldShowNextConfiguredMainWindow {
                presentMainWindow(existingWindow)
                shouldShowNextConfiguredMainWindow = false
            } else {
                existingWindow.makeKeyAndOrderFront(nil)
            }
            return
        }

        let requiredStyleMask: NSWindow.StyleMask = [
            .titled, .closable, .miniaturizable, .resizable, .fullSizeContentView,
        ]
        window.styleMask.formUnion(requiredStyleMask)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = .clear
        window.isReleasedWhenClosed = false
        window.title = "VoiceInk"
        window.collectionBehavior = [.fullScreenPrimary]
        window.level = .normal
        window.isOpaque = false
        window.isMovableByWindowBackground = false
        window.minSize = NSSize(width: AppWindowLayout.minimumWidth, height: AppWindowLayout.minimumHeight)
        window.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        window.setFrameAutosaveName(Self.mainWindowAutosaveName)
        applyInitialPlacementIfNeeded(to: window)
        registerMainWindowIfNeeded(window)

        let launchSilently = UserDefaults.standard.bool(forKey: BackgroundWindowSettings.launchSilentlyInMenuBarKey)
        let onboardingDone = UserDefaults.standard.bool(forKey: OnboardingSettings.completedV2Key)
        let menuBarOnly = UserDefaults.standard.bool(forKey: "IsMenuBarOnly")

        if shouldShowNextConfiguredMainWindow {
            shouldShowNextConfiguredMainWindow = false
            presentMainWindow(window)
        } else if onboardingDone && (menuBarOnly || launchSilently) {
            window.close()
        } else {
            MainActor.assumeIsolated {
                MainWindowLifecycle.shared.markOpening()
            }
        }
    }

    func registerMainWindow(_ window: NSWindow) {
        mainWindow = window
        window.identifier = Self.mainWindowIdentifier
        window.delegate = self
    }

    @discardableResult
    func showMainWindow() -> NSWindow? {
        if Thread.isMainThread {
            MainActor.assumeIsolated {
                MainWindowLifecycle.shared.markOpening()
            }
        }
        guard let window = resolveMainWindow() else {
            return nil
        }

        if window.isMiniaturized {
            window.deminiaturize(nil)
        }

        presentMainWindow(window)
        return window
    }

    /// Truly closes the main window so SwiftUI tears down its view graph and releases
    /// transient caches instead of keeping a hidden window alive in memory.
    func closeMainWindow() {
        guard let window = resolveMainWindow() else {
            Task { @MainActor in
                MainWindowLifecycle.shared.markClosed()
            }
            return
        }

        window.close()
    }

    func hideMainWindow() {
        closeMainWindow()
    }

    func currentMainWindow() -> NSWindow? {
        resolveMainWindow()
    }

    private func registerMainWindowIfNeeded(_ window: NSWindow) {
        if window.identifier == nil || window.identifier != Self.mainWindowIdentifier {
            registerMainWindow(window)
        }
    }

    private func applyInitialPlacementIfNeeded(to window: NSWindow) {
        guard !didApplyInitialPlacement else { return }
        if window.setFrameUsingName(Self.mainWindowAutosaveName) {
            enforceMainWindowFrameIfNeeded(on: window, preserveRestoredOrigin: true)
        } else {
            enforceMainWindowFrameIfNeeded(on: window, preserveRestoredOrigin: false)
            window.center()
        }
        didApplyInitialPlacement = true
    }

    private func enforceMainWindowFrameIfNeeded(on window: NSWindow, preserveRestoredOrigin: Bool) {
        let currentFrame = window.frame
        let needsWidthUpgrade = currentFrame.width < AppWindowLayout.minimumWidth
        let needsHeightUpgrade = currentFrame.height < AppWindowLayout.minimumHeight
        guard needsWidthUpgrade || needsHeightUpgrade else {
            return
        }

        let width = needsWidthUpgrade ? AppWindowLayout.defaultWidth : currentFrame.width
        let height = needsHeightUpgrade ? AppWindowLayout.defaultHeight : currentFrame.height
        let x = preserveRestoredOrigin ? currentFrame.origin.x : currentFrame.midX - (width / 2)
        let frame = NSRect(
            x: x,
            y: currentFrame.maxY - height,
            width: width,
            height: height
        )
        window.setFrame(frame, display: true)
    }

    private func resolveMainWindow() -> NSWindow? {
        if let window = mainWindow {
            return window
        }

        if let window = NSApplication.shared.windows.first(where: { $0.identifier == Self.mainWindowIdentifier }) {
            mainWindow = window
            window.delegate = self
            return window
        }

        return nil
    }

    private func presentMainWindow(_ window: NSWindow) {
        MainActor.assumeIsolated {
            MainWindowLifecycle.shared.markOpening()
        }
        AppPresentationPolicy.activateForUserFacingWindow()

        if window.isMiniaturized {
            window.deminiaturize(nil)
        }

        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        if !window.isKeyWindow {
            window.orderFrontRegardless()
        }
    }
}

extension WindowManager: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window.identifier == Self.mainWindowIdentifier {
            mainWindow = nil
            didApplyInitialPlacement = false
            Task { @MainActor in
                MainWindowLifecycle.shared.markClosed()
                ModeFormWarmupStore.shared.releaseTransientCaches()
                TriggerAppIconCache.shared.clear()
                DashboardStatsCache.shared.releaseInMemoryCache()
                URLCache.shared.removeAllCachedResponses()
            }
            AppPresentationPolicy.restoreAccessoryIfNeededAfterUserFacingWindowClosed()
        }
    }
}
