import AppKit
import SwiftUI
import os

@MainActor
class MiniWindowManager {
    private var windowController: NSWindowController?
    private var panel: MiniRecorderPanel?

    private let makeView: () -> AnyView
    private let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "MiniWindowManager")

    init(
        engine: VoiceInkEngine,
        recorder: Recorder,
        assistantSession: AssistantSession,
        onRecordButtonTapped: @escaping () -> Void,
        onCloseTapped: @escaping () -> Void,
        onAssistantFollowUp: @escaping (String) -> Void
    ) {
        self.makeView = {
            AnyView(
                MiniRecorderView(
                    stateProvider: engine,
                    recorder: recorder,
                    assistantSession: assistantSession,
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
        var precomputedFrame: NSRect?
        if panel == nil {
            precomputedFrame = initializeWindow(on: screen)
        }
        guard let panel else { return false }
        return panel.show(on: screen, precomputedFrame: precomputedFrame)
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
    private func initializeWindow(on screen: NSScreen?) -> NSRect? {
        deinitializeWindow()
        guard let metrics = MiniRecorderPanel.calculateWindowMetrics(screen: screen) else {
            logger.error("Mini panel not created: no screen available")
            return nil
        }
        let newPanel = MiniRecorderPanel(contentRect: metrics)
        let view = makeView()
        let hostingController = NSHostingController(rootView: view)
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
