// SPDX-License-Identifier: GPL-3.0-or-later
import Foundation

/// A choice made *after* capture started affects formatting, AI and output only.
/// There is no write to the active/default mode or to the in-flight speech recognizer.
struct RecordingModeSelection: Equatable {
    private(set) var id: UUID?

    mutating func select(_ mode: ModeConfig?, while state: RecordingState, isFollowUp: Bool) {
        guard state == .recording, !isFollowUp, let mode, mode.isEnabled else { return }
        id = mode.id
    }

    func selected(in configurations: [ModeConfig]) -> ModeConfig? {
        guard let id else { return nil }
        return configurations.first { $0.id == id && $0.isEnabled }
    }

    /// Capture this session's settings before stopping the microphone can suspend.
    mutating func finish(in configurations: [ModeConfig]) -> ModeConfig? {
        defer { reset() }
        return selected(in: configurations)
    }

    mutating func reset() {
        id = nil
    }
}
