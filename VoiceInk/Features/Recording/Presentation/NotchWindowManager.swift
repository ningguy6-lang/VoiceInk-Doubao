import AppKit
import SwiftUI
import os

@MainActor
class NotchWindowManager {
    private var windowController: NSWindowController?
    private var panel: NotchRecorderPanel?

    private let makeView: (NotchRecorderScreenMetrics) -> AnyView
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "NotchWindowManager")

    init(
        engine: VoiceInkEngine,
        recorder: Recorder,
        assistantSession: AssistantSession,
        onRecordButtonTapped: @escaping () -> Void,
        onCloseTapped: @escaping () -> Void,
        onAssistantFollowUp: @escaping (String) -> Void
    ) {
        self.makeView = { screenMetrics in
            AnyView(
                NotchRecorderView(
                    stateProvider: engine,
                    recorder: recorder,
                    assistantSession: assistantSession,
                    screenMetrics: screenMetrics,
                    onRecordButtonTapped: onRecordButtonTapped,
                    onCloseTapped: onCloseTapped,
                    onAssistantFollowUp: onAssistantFollowUp
                )
            )
        }
    }

    /// Builds a fresh panel whenever one is not already on screen.
    ///
    /// The panel and its hosting view used to be created once and then reused for the whole
    /// lifetime of the app, so a window that stopped rendering — after a sleep/wake cycle, a
    /// display reconfiguration, or any other WindowServer hiccup — kept swallowing every later
    /// `orderFrontRegardless()`, and only relaunching VoiceInk brought the recorder back.
    /// A window in that state still reports `isVisible == true` with a sane frame, so there is
    /// nothing reliable to test for from inside the process. Rebuilding unconditionally removes
    /// the question: a stale window can never survive into a second dictation. The cost is one
    /// NSPanel plus one hosting controller per dictation, which is noise next to starting audio
    /// capture and a transcription session in the same code path.
    @discardableResult
    func show(on screen: NSScreen? = nil) -> Bool {
        var precomputedMetrics: (frame: NSRect, notchWidth: CGFloat, notchHeight: CGFloat)?
        if panel == nil {
            precomputedMetrics = initializeWindow(on: screen)
        }
        guard let panel else { return false }
        return panel.show(on: screen, precomputedMetrics: precomputedMetrics)
    }

    /// Tears the window down rather than just ordering it out, so `isVisible` is never used as a
    /// liveness test and no panel is carried across dictations.
    /// Orders out immediately so the screen clears instantly and defers `close()` off the paste critical path.
    func hide() {
        guard let outgoingPanel = panel else {
            deinitializeWindow()
            return
        }
        let outgoingController = windowController
        outgoingPanel.orderOut(nil)
        panel = nil
        windowController = nil
        DispatchQueue.main.async {
            outgoingController?.close()
            _ = outgoingPanel
        }
    }

    func destroyWindow() {
        deinitializeWindow()
    }

    // Rebuilding gives the SwiftUI content a new identity, so view-local state inside it is
    // reset — currently the assistant follow-up draft and its focus. The conversation itself
    // lives in `AssistantSession`, which is owned by the engine and survives.
    @discardableResult
    private func initializeWindow(on screen: NSScreen?) -> (frame: NSRect, notchWidth: CGFloat, notchHeight: CGFloat)? {
        deinitializeWindow()
        guard let metrics = NotchRecorderPanel.calculateWindowMetrics(screen: screen) else {
            logger.error("Notch panel not created: no screen available")
            return nil
        }
        let newPanel = NotchRecorderPanel(
            contentRect: metrics.frame,
            notchSize: NSSize(width: metrics.notchWidth, height: metrics.notchHeight)
        )
        let view = makeView(newPanel.screenMetrics)
        let hostingController = NotchRecorderHostingController(rootView: view)
        newPanel.contentView = hostingController.view
        panel = newPanel
        windowController = NSWindowController(window: newPanel)
        return metrics
    }

    private func deinitializeWindow() {
        panel?.orderOut(nil)
        windowController?.close()
        windowController = nil
        panel = nil
    }

}
