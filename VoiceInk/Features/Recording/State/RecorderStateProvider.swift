import Foundation

// Protocol for objects that provide live recorder state to the UI.
@MainActor
protocol RecorderStateProvider: AnyObject {
    var recordingState: RecordingState { get }
    var partialTranscript: String { get }
    var isRecordingInstructionSegment: Bool { get }
    var recordingModeSelection: RecordingModeSelection { get }
    var canSwitchModeDuringRecording: Bool { get }
    func switchActiveModeDuringRecording(to modeID: UUID)
    var liveSwitchBannerText: String? { get }
}
