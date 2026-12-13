// SPDX-License-Identifier: GPL-3.0-or-later
import Combine
import Foundation

/// Bound live runs, including user-initiated tests. Never silently enqueue an
/// action for later when the user may be in a different application.
@MainActor
final class ScriptExecutionPool: ObservableObject {
    struct RunningCommand: Identifiable {
        let id: UUID
        let title: String
        let started: Date
    }

    @Published private(set) var runningCommands: [RunningCommand] = []
    static let shared = ScriptExecutionPool()
    static let busyMessage = "已有两个任务在运行，请等其中一个完成后重试。"
    private var jobs: [UUID: Task<Void, Never>] = [:]
    private var closing = false
    var count: Int { jobs.count }

    @discardableResult
    func start(_ operation: @escaping @MainActor (UUID) async -> Void) -> UUID? {
        start(onFinish: { _ in }, operation: operation)
    }

    @discardableResult
    func start(onFinish: @escaping @MainActor (UUID) -> Void,
               operation: @escaping @MainActor (UUID) async -> Void) -> UUID? {
        guard !closing, count < 2 else { return nil }
        let id = UUID()
        jobs[id] = Task { @MainActor in
            defer {
                jobs[id] = nil
                onFinish(id)
            }
            guard !Task.isCancelled else { return }
            await operation(id)
        }
        return id
    }

    /// Fixed actions, AI selections and editor tests all use the same limits.
    /// The UI observer only owns progress and reminders. It never restarts or
    /// pauses a command and is removed before processing the returned text.
    func runCommand(_ command: ModeCustomCommand, id: UUID, context: CustomCommandDeliveryContext,
                    title: String, testing: Bool = false) async throws -> CustomCommandDeliveryResult {
        guard jobs[id]?.isCancelled == false else { throw CancellationError() }
        let entry = RunningCommand(id: id, title: title, started: Date())
        let limit = command.timeLimit
        let reminder = limit.reminderDelay(for: command.sourceKind)
        let start = ContinuousClock.now
        var notificationID: UUID?
        let observer = Task { @MainActor in
            try await Task.sleep(until: start.advanced(by: .seconds(1)), clock: .continuous)
            guard !Task.isCancelled, jobs[id]?.isCancelled == false else { return }
            runningCommands.append(entry)
            if !testing && limit.mode != .unlimited {
                NotificationManager.shared.showNotification(
                    title: "正在运行「\(title)」", type: .info, duration: 4,
                    actionButton: ("停止", { self.cancel(id) })
                )
                notificationID = NotificationManager.shared.notificationID
            }
            guard let reminder else { return }
            try await Task.sleep(until: start.advanced(by: .seconds(reminder)), clock: .continuous)
            guard !Task.isCancelled, jobs[id]?.isCancelled == false else { return }
            NotificationManager.shared.showNotification(
                title: "「\(title)」已运行 \(reminder) 秒，仍在等待完成",
                type: .info, duration: 20, dismissButtonTitle: "继续等待",
                actionButton: ("停止", { self.cancel(id) })
            )
            notificationID = NotificationManager.shared.notificationID
        }
        defer {
            observer.cancel()
            if runningCommands.contains(where: { $0.id == id }) { runningCommands.removeAll { $0.id == id } }
            if let notificationID { NotificationManager.shared.dismissNotification(ifCurrent: notificationID) }
        }
        return try await CustomCommandDeliveryRunner.run(
            customCommand: command, context: context,
            captureOutput: testing || (command.sourceKind == .appleShortcut && command.appleShortcutOutputHandling != .ignore)
        )
    }

    func cancel(_ id: UUID) {
        jobs[id]?.cancel()
    }

    func shutDown() async {
        closing = true
        let running = Array(jobs.values)
        running.forEach { $0.cancel() }
        for job in running { await job.value }
    }
}
