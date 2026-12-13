// SPDX-License-Identifier: GPL-3.0-or-later
import Darwin
import Foundation

/// Drain even after the limit is reached, otherwise a child can block on a full pipe.
/// A truncated diagnostic is usable. A truncated result is never usable as output.
final class CommandOutputCollector: @unchecked Sendable {
    static let outputLimit = 1_048_576
    static let diagnosticLimit = 16_384

    private let handle: FileHandle
    private let limit: Int
    private let done = DispatchGroup()
    private let source: DispatchSourceRead
    // The source's serial queue is the sole writer. Read only after EOF and cancellation.
    private var buffer = Data()
    private var overflow = false
    private var reachedEOF = false

    init(_ pipe: Pipe, limit: Int = outputLimit) throws {
        handle = pipe.fileHandleForReading
        self.limit = limit
        let fd = handle.fileDescriptor
        let flags = fcntl(fd, F_GETFL)
        guard flags >= 0, fcntl(fd, F_SETFL, flags | O_NONBLOCK) == 0 else {
            throw CustomCommandDeliveryError.incompleteOutput
        }
        let queue = DispatchQueue(label: "com.prakashjoshipax.voiceink.command.output", qos: .utility)
        source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        done.enter()
        source.setEventHandler { [weak self] in self?.readChunk() }
        source.setCancelHandler { [handle, done] in
            try? handle.close()
            done.leave()
        }
        source.resume()
    }

    deinit { source.cancel() }

    func stop() { source.cancel() }

    private func readChunk() {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 16_384) { chunk in
            let size = Darwin.read(handle.fileDescriptor, chunk.baseAddress, chunk.count)
            if size > 0 {
                let count = min(size, limit - buffer.count)
                if count > 0, let start = chunk.baseAddress { buffer.append(start, count: count) }
                if size > count { overflow = true }
            } else if size == 0 {
                reachedEOF = true
                stop()
            } else if errno != EINTR && errno != EAGAIN {
                stop()
            }
        }
    }

    func value(until deadline: DispatchTime, diagnostic: Bool = false) throws -> String {
        guard done.wait(timeout: deadline) == .success, reachedEOF else {
            throw CustomCommandDeliveryError.incompleteOutput
        }
        if diagnostic {
            return String(decoding: buffer, as: UTF8.self) + (overflow ? "\n…（错误信息已截短）" : "")
        }
        guard !overflow else { throw CustomCommandDeliveryError.outputTooLarge }
        return try Self.decode(buffer)
    }

    /// A shortcut can return a file. Avoid following links, opening devices or
    /// loading an entire file. Check actual reads as well as the initial size.
    static func readResult(at url: URL, limit: Int = outputLimit, requireSingleLink: Bool = true) throws -> String {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw CustomCommandDeliveryError.incompleteOutput }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, !requireSingleLink || info.st_nlink == 1 else {
            throw CustomCommandDeliveryError.incompleteOutput
        }
        guard info.st_size <= limit else { throw CustomCommandDeliveryError.outputTooLarge }
        var data = Data()
        while let chunk = try file.read(upToCount: min(65_536, limit + 1 - data.count)), !chunk.isEmpty {
            guard chunk.count <= limit - data.count else { throw CustomCommandDeliveryError.outputTooLarge }
            data.append(chunk)
        }
        guard data.count == info.st_size else { throw CustomCommandDeliveryError.incompleteOutput }
        return try decode(data)
    }

    private static func decode(_ data: Data) throws -> String {
        guard let value = String(data: data, encoding: .utf8), !data.contains(0) else {
            throw CustomCommandDeliveryError.invalidOutput
        }
        return value
    }
}
