import AppKit
import SwiftUI
import os

@MainActor
final class NotchRecorderScreenMetrics: ObservableObject {
    @Published var notchSize = NSSize(width: 180, height: 37)
}

class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

class NotchRecorderPanel: KeyablePanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "NotchRecorderPanel")
    let screenMetrics = NotchRecorderScreenMetrics()

    init(contentRect: NSRect, notchSize: NSSize? = nil) {
        if let notchSize {
            screenMetrics.notchSize = notchSize
        }
        super.init(
            contentRect: contentRect,
            styleMask: [.nonactivatingPanel, .fullSizeContentView, .hudWindow],
            backing: .buffered,
            defer: false
        )

        self.isFloatingPanel = true
        self.canHide = false
        self.level = .statusBar + 3
        self.backgroundColor = .clear
        self.isOpaque = false
        self.alphaValue = 1.0
        self.hasShadow = false
        self.isMovableByWindowBackground = false
        self.hidesOnDeactivate = false
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        self.appearance = NSAppearance(named: .darkAqua)
        self.styleMask.remove(.titled)
        self.titlebarAppearsTransparent = true
        self.titleVisibility = .hidden
        self.standardWindowButton(.closeButton)?.isHidden = true
        self.isMovable = false
    }

    /// Returns `nil` when there is no screen at all, so callers can skip showing the panel
    /// instead of placing it at the global origin.
    static func calculateWindowMetrics(screen: NSScreen? = nil) -> (frame: NSRect, notchWidth: CGFloat, notchHeight: CGFloat)? {
        guard let screen = screen ?? RecorderScreenResolver.resolve() else { return nil }

        let safeAreaInsets = screen.safeAreaInsets
        let notchHeight: CGFloat = safeAreaInsets.top > 0 ? safeAreaInsets.top : NSStatusBar.system.thickness

        let notchWidth: CGFloat = {
            if let left = screen.auxiliaryTopLeftArea?.width,
                let right = screen.auxiliaryTopRightArea?.width
            {
                return screen.frame.width - left - right
            }
            return 180
        }()

        let maxSideExpansion: CGFloat = 240
        let sideMargin: CGFloat = 10
        let totalWidth = notchWidth + (maxSideExpansion + sideMargin) * 2

        let maxContentHeight: CGFloat = 430
        let xPosition = screen.frame.midX - (totalWidth / 2)
        let yPosition = screen.frame.maxY - maxContentHeight

        let frame = NSRect(x: xPosition, y: yPosition, width: totalWidth, height: maxContentHeight)
        return (frame, notchWidth, notchHeight)
    }

    @discardableResult
    func show(
        on screen: NSScreen? = nil,
        precomputedMetrics: (frame: NSRect, notchWidth: CGFloat, notchHeight: CGFloat)? = nil
    ) -> Bool {
        guard let metrics = precomputedMetrics ?? NotchRecorderPanel.calculateWindowMetrics(screen: screen) else {
            logger.error("Notch panel show skipped: no screen available")
            return false
        }

        let targetNotchSize = NSSize(width: metrics.notchWidth, height: metrics.notchHeight)
        if screenMetrics.notchSize != targetNotchSize {
            screenMetrics.notchSize = targetNotchSize
        }
        if frame != metrics.frame {
            setFrame(metrics.frame, display: false)
        }
        orderFrontRegardless()
        return true
    }

    deinit {
        logger.debug("Notch panel deallocated")
    }
}

class NotchRecorderHostingController<Content: View>: NSHostingController<Content> {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.wantsLayer = true
        view.layer?.backgroundColor = NSColor.clear.cgColor
    }
}
