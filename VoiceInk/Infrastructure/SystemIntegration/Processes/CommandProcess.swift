// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation

/// One launch, one cancellation signal, one owner for all the descriptors.
/// Blocking waits and shell setup run off the main and cooperative executors.
struct CommandProcess {
    let executable: URL
    let arguments: [String]
    var directory: URL?
    var input: String?
    var captureOutput = true
    var returnFailureOutput = false
    var environment: @Sendable () -> [String: String]? = { nil }

    private final class Lifetime: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private var exited = false
        let wake = DispatchSemaphore(value: 0)
        let terminated = DispatchSemaphore(value: 0)

        var isCancelled: Bool { lock.withLock { cancelled } }
        var shouldStopWriting: Bool { lock.withLock { cancelled || exited } }

        func cancel() {
            lock.withLock { cancelled = true }
            wake.signal()
        }

        func finish() {
            lock.withLock { exited = true }
            terminated.signal()
            wake.signal()
        }
    }

    func run(timeout: TimeInterval?) async throws -> CustomCommandDeliveryResult {
        let lifetime = Lifetime()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let result: CustomCommandDeliveryResult = try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result { try execute(timeout: timeout, lifetime: lifetime) })
                }
            }
            try Task.checkCancellation()
            return result
        } onCancel: {
            lifetime.cancel()
        }
    }

    // Worker-only synchronous tools can also be cancelled by their parent task.
    func runSynchronously(timeout: TimeInterval) throws -> CustomCommandDeliveryResult {
        try Task.checkCancellation()
        return try execute(timeout: timeout, lifetime: Lifetime(), monitorTask: withUnsafeCurrentTask { $0 != nil })
    }

    private func execute(timeout: TimeInterval?, lifetime: Lifetime, monitorTask: Bool = false) throws -> CustomCommandDeliveryResult {
        guard !lifetime.isCancelled else { throw CancellationError() }
        if let timeout, !timeout.isFinite || timeout <= 0 || timeout > 86_400 {
            throw CustomCommandDeliveryError.launchFailed("执行时限无效。")
        }
        // Foundation ultimately passes C strings to exec. Never let a null byte
        // silently change the command, input contract or environment at launch.
        let variables = environment()
        guard !executable.path.utf8.contains(0), directory?.path.utf8.contains(0) != true,
              !arguments.contains(where: { $0.utf8.contains(0) }), input?.utf8.contains(0) != true,
              variables?.contains(where: { $0.key.isEmpty || $0.key.contains("=")
                  || $0.key.utf8.contains(0) || $0.value.utf8.contains(0) }) != true else {
            throw CustomCommandDeliveryError.launchFailed("命令或输入中包含无效字符。")
        }
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        process.environment = variables
        let stdin = input == nil ? nil : Pipe()
        let stdout = captureOutput ? Pipe() : nil
        let stderr = Pipe()
        process.standardInput = stdin ?? FileHandle.nullDevice
        process.standardOutput = stdout ?? FileHandle.nullDevice
        process.standardError = stderr

        let output = try stdout.map { try CommandOutputCollector($0) }
        let errors = try CommandOutputCollector(stderr, limit: CommandOutputCollector.diagnosticLimit)
        defer {
            output?.stop()
            errors.stop()
        }
        process.terminationHandler = { _ in lifetime.finish() }
        guard !lifetime.isCancelled else { throw CancellationError() }
        do {
            try process.run()
        } catch {
            throw CustomCommandDeliveryError.launchFailed(error.localizedDescription)
        }
        if let stdin, let input {
            Self.write(input, to: stdin.fileHandleForWriting, lifetime: lifetime)
        }
        // Unbounded runs sleep until the termination handler or cancellation wakes them.
        let end = timeout.map { DispatchTime.now() + $0 } ?? DispatchTime.distantFuture
        var didTimeout = false
        while lifetime.wake.wait(timeout: monitorTask ? min(end, .now() + 0.2) : end) == .timedOut {
            if monitorTask && Task.isCancelled { lifetime.cancel(); break }
            if DispatchTime.now() >= end { didTimeout = true; break }
        }
        if lifetime.isCancelled || didTimeout {
            Self.stop(process, terminated: lifetime.terminated)
            guard !lifetime.isCancelled, let timeout else { throw CancellationError() }
            throw CustomCommandDeliveryError.timeout(seconds: timeout)
        }

        let deadline = DispatchTime.now() + 1
        let diagnostic = try errors.value(until: deadline, diagnostic: true)
        guard process.terminationStatus == 0 || returnFailureOutput else {
            throw CustomCommandDeliveryError.nonZeroExit(status: process.terminationStatus, stderr: diagnostic)
        }
        return CustomCommandDeliveryResult(
            status: process.terminationStatus, stdout: try output?.value(until: deadline) ?? "", stderr: diagnostic
        )
    }

    private static func write(_ input: String, to handle: FileHandle, lifetime: Lifetime) {
        DispatchQueue.global(qos: .utility).async {
            defer { try? handle.close() }
            let fd = handle.fileDescriptor
            let flags = fcntl(fd, F_GETFL)
            guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0,
                  fcntl(fd, F_SETNOSIGPIPE, 1) == 0 else { return }
            Data(input.utf8).withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
                guard let start = bytes.baseAddress else { return }
                var offset = 0
                while offset < bytes.count && !lifetime.shouldStopWriting {
                    let size = Darwin.write(fd, start + offset, bytes.count - offset)
                    if size > 0 {
                        offset += size
                    } else if size < 0 && errno == EAGAIN {
                        var event = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
                        _ = poll(&event, 1, 50)
                    } else if size == 0 || errno != EINTR {
                        return // A program may intentionally close stdin before consuming it.
                    }
                }
            }
        }
    }

    private static func stop(_ process: Process, terminated: DispatchSemaphore) {
        guard process.isRunning else { return }
        let targets = CommandProcessTree.snapshot(root: process.processIdentifier)
        guard process.isRunning else { return }
        targets.forEach { $0.signalIfCurrent(SIGTERM) }
        if targets.isEmpty { process.terminate() }
        _ = terminated.wait(timeout: .now() + 0.5)
        targets.forEach { $0.signalIfCurrent(SIGKILL) }
        if process.isRunning { _ = terminated.wait(timeout: .now() + 1) }
    }
}

/// Collect descendants without spawning a shell or a pgrep process per child.
/// Compare start times before each signal to avoid acting on a reused PID.
private struct CommandProcessTree {
    let pid: pid_t
    let started: (UInt64, UInt64)

    private static func info(_ pid: pid_t) -> proc_bsdinfo? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard pid > 1, proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info
    }

    static func snapshot(root: pid_t) -> [Self] {
        var targets = [Self]()
        var pending: [(pid_t, pid_t?)] = [(root, nil)]
        var visited = Set<pid_t>()
        var children = [pid_t](repeating: 0, count: 1024)
        while let (pid, parent) = pending.popLast(), visited.count < 4096 {
            guard visited.insert(pid).inserted, let info = info(pid),
                  parent == nil || pid_t(info.pbi_ppid) == parent else { continue }
            targets.append(Self(pid: pid, started: (info.pbi_start_tvsec, info.pbi_start_tvusec)))
            let bytes = Int32(children.count * MemoryLayout<pid_t>.stride)
            let count = proc_listchildpids(pid, &children, bytes)
            if count > 0 {
                for child in children.prefix(Int(count)) where child > 1 { pending.append((child, pid)) }
            }
        }
        return targets.reversed()
    }

    func signalIfCurrent(_ signal: Int32) {
        guard let info = Self.info(pid), (info.pbi_start_tvsec, info.pbi_start_tvusec) == started else { return }
        _ = kill(pid, signal)
    }
}
