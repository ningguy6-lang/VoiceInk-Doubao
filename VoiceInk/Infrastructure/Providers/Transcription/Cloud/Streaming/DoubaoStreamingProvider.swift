// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-11-30.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import Foundation
import os
import zlib

// MARK: - Volcengine SAUC v3 Binary Protocol Codec

enum DoubaoSAUCProtocol {
    static let protocolVersion: UInt8 = 0x1
    static let headerSizeWords: UInt8 = 0x1 // 1 * 4 = 4 bytes

    // Message types (high nibble of byte 1)
    static let fullClientRequestType: UInt8 = 0x1
    static let audioOnlyRequestType: UInt8 = 0x2
    static let fullServerResponseType: UInt8 = 0x9
    static let serverAckType: UInt8 = 0xB
    static let serverErrorResponseType: UInt8 = 0xF

    // Message type specific flags (low nibble of byte 1)
    static let noSequenceFlag: UInt8 = 0x0
    static let posSequenceFlag: UInt8 = 0x1
    static let negSequenceFlag: UInt8 = 0x2
    static let negWithSequenceFlag: UInt8 = 0x3

    // Serialization (high nibble of byte 2)
    static let serializationNone: UInt8 = 0x0
    static let serializationJSON: UInt8 = 0x1

    // Compression (low nibble of byte 2)
    static let compressionNone: UInt8 = 0x0
    static let compressionGzip: UInt8 = 0x1

    enum ParsedServerFrame: Equatable {
        case response(sequence: Int32?, isLastPackage: Bool, payload: Data)
        case ack(sequence: Int32?)
        case error(code: UInt32, message: String)
    }

    static func buildFullClientRequest(sequence: Int32, jsonPayload: Data) -> Data {
        let (body, compression) = compressIfPossible(jsonPayload)
        var frame = Data(capacity: 12 + body.count)
        frame.append((protocolVersion << 4) | headerSizeWords)
        frame.append((fullClientRequestType << 4) | posSequenceFlag)
        frame.append((serializationJSON << 4) | compression)
        frame.append(0x00)
        appendBigEndian(sequence, to: &frame)
        appendBigEndian(UInt32(body.count), to: &frame)
        frame.append(body)
        return frame
    }

    static func buildAudioRequest(sequence: Int32, audioData: Data, isLast: Bool) -> Data {
        let (body, compression): (Data, UInt8) =
            audioData.isEmpty
            ? (Data(), compressionNone)
            : compressIfPossible(audioData)

        let flags: UInt8 = isLast ? negWithSequenceFlag : posSequenceFlag
        let wireSequence: Int32 = isLast ? -abs(sequence) : abs(sequence)

        var frame = Data(capacity: 12 + body.count)
        frame.append((protocolVersion << 4) | headerSizeWords)
        frame.append((audioOnlyRequestType << 4) | flags)
        frame.append((serializationNone << 4) | compression)
        frame.append(0x00)
        appendBigEndian(wireSequence, to: &frame)
        appendBigEndian(UInt32(body.count), to: &frame)
        frame.append(body)
        return frame
    }

    static func parseServerFrame(_ data: Data) throws -> ParsedServerFrame {
        try data.withUnsafeBytes { rawBuffer in
            let count = rawBuffer.count
            guard count >= 4 else {
                throw StreamingTranscriptionError.serverError("Malformed Doubao frame (too short)")
            }

            let headerWords = Int(rawBuffer[0] & 0x0F)
            let headerLength = headerWords * 4
            guard headerLength >= 4, headerLength <= count else {
                throw StreamingTranscriptionError.serverError("Malformed Doubao frame header length")
            }

            let messageType = (rawBuffer[1] >> 4) & 0x0F
            let flags = rawBuffer[1] & 0x0F
            let compression = rawBuffer[2] & 0x0F

            func readUInt32BE(at offset: Int) -> UInt32 {
                (UInt32(rawBuffer[offset]) << 24)
                    | (UInt32(rawBuffer[offset + 1]) << 16)
                    | (UInt32(rawBuffer[offset + 2]) << 8)
                    | UInt32(rawBuffer[offset + 3])
            }

            var offset = headerLength

            switch messageType {
            case fullServerResponseType:
                var sequence: Int32?
                if (flags & 0x01) != 0 {
                    guard offset + 4 <= count else {
                        throw StreamingTranscriptionError.serverError("Truncated Doubao sequence header")
                    }
                    sequence = Int32(bitPattern: readUInt32BE(at: offset))
                    offset += 4
                }

                let isLastPackage = (flags & 0x02) != 0 || ((sequence ?? 0) < 0)

                guard offset + 4 <= count else {
                    throw StreamingTranscriptionError.serverError("Truncated Doubao payload size")
                }
                let payloadSize = Int(readUInt32BE(at: offset))
                offset += 4

                guard payloadSize >= 0, offset + payloadSize <= count else {
                    throw StreamingTranscriptionError.serverError("Truncated Doubao payload bytes")
                }

                let rawPayload = Data(rawBuffer[offset..<(offset + payloadSize)])
                let decodedPayload: Data
                if compression == compressionGzip, !rawPayload.isEmpty {
                    guard let inflated = gzipDecompress(rawPayload) else {
                        throw StreamingTranscriptionError.serverError("Failed to decompress Doubao gzip payload")
                    }
                    decodedPayload = inflated
                } else {
                    decodedPayload = rawPayload
                }

                return .response(sequence: sequence, isLastPackage: isLastPackage, payload: decodedPayload)

            case serverAckType:
                var sequence: Int32?
                if (flags & 0x01) != 0, offset + 4 <= count {
                    sequence = Int32(bitPattern: readUInt32BE(at: offset))
                }
                return .ack(sequence: sequence)

            case serverErrorResponseType:
                guard offset + 8 <= count else {
                    throw StreamingTranscriptionError.serverError("Truncated Doubao error frame")
                }
                let errorCode = readUInt32BE(at: offset)
                let errorSize = Int(readUInt32BE(at: offset + 4))
                offset += 8

                let available = max(0, count - offset)
                let sliceLength = min(max(0, errorSize), available)
                let rawErrorPayload = Data(rawBuffer[offset..<(offset + sliceLength)])
                let errorPayload: Data
                if compression == compressionGzip, !rawErrorPayload.isEmpty,
                    let inflated = gzipDecompress(rawErrorPayload)
                {
                    errorPayload = inflated
                } else {
                    errorPayload = rawErrorPayload
                }

                let message =
                    String(data: errorPayload, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines) ?? "Unknown streaming server error"
                return .error(code: errorCode, message: message)

            default:
                throw StreamingTranscriptionError.serverError("Unexpected Doubao frame type \(messageType)")
            }
        }
    }

    static func gzipCompress(_ data: Data) -> Data? {
        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            MAX_WBITS + 16,
            8,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else { return nil }
        defer { deflateEnd(&stream) }

        let bound = Int(deflateBound(&stream, uLong(data.count))) + 16
        var output = Data(count: max(bound, 64))

        let status: Int32 = data.withUnsafeBytes { inPtr in
            output.withUnsafeMutableBytes { outPtr in
                stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inPtr.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = uInt(inPtr.count)
                stream.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress
                stream.avail_out = uInt(outPtr.count)
                return deflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END else { return nil }
        output.count = Int(stream.total_out)
        return output
    }

    static func gzipDecompress(_ data: Data) -> Data? {
        guard !data.isEmpty else { return Data() }
        var stream = z_stream()
        let initStatus = inflateInit2_(&stream, MAX_WBITS + 32, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard initStatus == Z_OK else { return nil }
        defer { inflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16_384
        var buffer = [UInt8](repeating: 0, count: chunkSize)
        var result: Int32 = Z_OK

        data.withUnsafeBytes { inPtr in
            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inPtr.bindMemory(to: Bytef.self).baseAddress)
            stream.avail_in = uInt(inPtr.count)

            while result == Z_OK {
                let written: Int = buffer.withUnsafeMutableBytes { outPtr in
                    stream.next_out = outPtr.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    result = inflate(&stream, Z_NO_FLUSH)
                    return chunkSize - Int(stream.avail_out)
                }
                if written > 0 {
                    output.append(buffer, count: written)
                }
            }
        }

        guard result == Z_STREAM_END else { return nil }
        return output
    }

    private static func compressIfPossible(_ data: Data) -> (Data, UInt8) {
        if let compressed = gzipCompress(data) {
            return (compressed, compressionGzip)
        }
        return (data, compressionNone)
    }

    private static func appendBigEndian(_ value: Int32, to data: inout Data) {
        var bigEndian = value.bigEndian
        withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
    }

    private static func appendBigEndian(_ value: UInt32, to data: inout Data) {
        var bigEndian = value.bigEndian
        withUnsafeBytes(of: &bigEndian) { data.append(contentsOf: $0) }
    }
}

// MARK: - Doubao Streaming Transcription Provider

/// Real-time streaming provider for ByteDance Doubao Seed ASR over Volcengine SAUC v3 WebSocket.
final class DoubaoStreamingProvider: StreamingTranscriptionProvider {
    private static let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "DoubaoStreamingProvider")
    static let streamingURL = URL(string: "wss://openspeech.bytedance.com/api/v3/sauc/bigmodel_async")!

    /// ~100 ms of 16 kHz 16-bit mono PCM (16,000 * 2 * 0.1 = 3,200 bytes).
    private static let targetChunkBytes = 3_200

    /// In-memory session cache of `(resourceID, apiKey)` pairs rejected with HTTP 401/403 or auth errors,
    /// avoiding repeated doomed WebSocket handshakes on every recording when file fallback is available.
    private static let authCacheLock = NSLock()
    private static var unauthorizedCredentialKeys: Set<String> = []

    private static func authCacheKey(apiKey: String, resourceID: String) -> String {
        "\(resourceID)\u{0}\(apiKey)"
    }

    static func isKnownUnauthorizedForCurrentConfig() -> Bool {
        guard let rawKey = DoubaoRecognitionRoute.streaming.apiKey() else { return false }
        let apiKey = DoubaoProvider.sanitizeAPIKey(rawKey)
        guard !apiKey.isEmpty else { return false }
        let cacheKey = authCacheKey(apiKey: apiKey, resourceID: DoubaoProvider.streamingResourceID)
        return authCacheLock.withLock { unauthorizedCredentialKeys.contains(cacheKey) }
    }

    private static func markAuthorized(apiKey: String, resourceID: String) {
        let cacheKey = authCacheKey(apiKey: apiKey, resourceID: resourceID)
        authCacheLock.withLock { _ = unauthorizedCredentialKeys.remove(cacheKey) }
    }

    private static func markUnauthorized(apiKey: String, resourceID: String) {
        let cacheKey = authCacheKey(apiKey: apiKey, resourceID: resourceID)
        authCacheLock.withLock { _ = unauthorizedCredentialKeys.insert(cacheKey) }
    }

    private static func isAuthenticationFailure(error: Error, task: URLSessionWebSocketTask) -> Bool {
        if let httpResponse = task.response as? HTTPURLResponse,
            httpResponse.statusCode == 401 || httpResponse.statusCode == 403
        {
            return true
        }
        let desc = error.localizedDescription.lowercased()
        return desc.contains("http 401")
            || desc.contains("http 403")
            || desc.contains("45000000")
            || desc.contains("45000010")
            || desc.contains("45000011")
            || desc.contains("45000030")
            || desc.contains("unauthorized")
            || desc.contains("not granted")
            || desc.contains("access denied")
    }

    private let customVocabulary: [String]
    private let stateLock = NSLock()

    private var webSocketTask: URLSessionWebSocketTask?
    private var receiveTask: Task<Void, Never>?
    private var nextSequence: Int32 = 2
    private var pcmBuffer = Data()
    private var latestTranscript = ""
    private var hasCommitted = false
    private var didFinishFinalization = false

    private var eventsContinuation: AsyncStream<StreamingTranscriptionEvent>.Continuation?
    private var finalizationContinuation: AsyncStream<String>.Continuation?

    private(set) var transcriptionEvents: AsyncStream<StreamingTranscriptionEvent>
    private(set) var finalizationEvents: AsyncStream<String>?

    init(customVocabulary: [String]) {
        self.customVocabulary = customVocabulary

        var eventsCont: AsyncStream<StreamingTranscriptionEvent>.Continuation!
        transcriptionEvents = AsyncStream { eventsCont = $0 }
        eventsContinuation = eventsCont

        var finalCont: AsyncStream<String>.Continuation!
        finalizationEvents = AsyncStream { finalCont = $0 }
        finalizationContinuation = finalCont
    }

    deinit {
        receiveTask?.cancel()
        webSocketTask?.cancel(with: .goingAway, reason: nil)
        eventsContinuation?.finish()
        finalizationContinuation?.finish()
    }

    func connect(model _: any TranscriptionModel, language _: String?) async throws {
        guard let rawKey = DoubaoRecognitionRoute.streaming.apiKey() else {
            throw StreamingTranscriptionError.missingAPIKey
        }
        let apiKey = DoubaoProvider.sanitizeAPIKey(rawKey)
        guard !apiKey.isEmpty else {
            throw StreamingTranscriptionError.missingAPIKey
        }
        guard DoubaoProvider.isValidHeaderValue(apiKey) else {
            throw StreamingTranscriptionError.connectionFailed("Invalid Doubao API key format")
        }

        let resourceID = DoubaoProvider.streamingResourceID
        let connectID = UUID().uuidString.lowercased()

        let task = Self.makeSocket(apiKey: apiKey, resourceID: resourceID, connectID: connectID, timeout: 15)
        stateLock.withLock {
            self.webSocketTask = task
            self.nextSequence = 2
            self.pcmBuffer.removeAll(keepingCapacity: true)
            self.latestTranscript = ""
            self.hasCommitted = false
            self.didFinishFinalization = false
        }

        task.resume()

        let initJSON = try buildFullClientRequestJSON()
        let initFrame = DoubaoSAUCProtocol.buildFullClientRequest(sequence: 1, jsonPayload: initJSON)

        do {
            try await task.send(.data(initFrame))
            // Wait for the server's initial acknowledgement frame so auth/resource-id errors fail fast
            // and trigger clean batch fallback instead of waiting until stop.
            let initialMessage = try await receiveWithTimeout(task: task, timeoutSeconds: 5)
            try handleServerMessage(initialMessage, isStartupHandshake: true)
            Self.markAuthorized(apiKey: apiKey, resourceID: resourceID)
        } catch {
            let detailedError = Self.enrichConnectionError(error, from: task)
            let isAuthFailure = Self.isAuthenticationFailure(error: detailedError, task: task)
            task.cancel(with: .goingAway, reason: nil)
            stateLock.withLock {
                if self.webSocketTask === task {
                    self.webSocketTask = nil
                }
            }
            if isAuthFailure {
                Self.markUnauthorized(apiKey: apiKey, resourceID: resourceID)
                Self.logger.warning(
                    "Doubao streaming unauthorized for resource=\(resourceID, privacy: .public); caching fallback to batch file mode until key or resource changes"
                )
            }
            Self.logger.error(
                "Doubao streaming connect failed resource=\(resourceID, privacy: .public) error=\(detailedError.localizedDescription, privacy: .public)"
            )
            throw detailedError
        }

        Self.logger.notice(
            "Doubao streaming connected resource=\(resourceID, privacy: .public) nonstream=\(DoubaoProvider.isNonstreamRescoringEnabled, privacy: .public) connectId=\(connectID, privacy: .public)"
        )

        eventsContinuation?.yield(.sessionStarted)
        startReceiveLoop(task: task)
    }

    func sendAudioChunk(_ data: Data) async throws {
        guard !data.isEmpty else { return }

        let chunksToSend: [(Int32, Data)] = try stateLock.withLock {
            guard self.webSocketTask != nil, !self.hasCommitted else {
                throw StreamingTranscriptionError.notConnected
            }
            self.pcmBuffer.append(data)

            var frames: [(Int32, Data)] = []
            while self.pcmBuffer.count >= Self.targetChunkBytes {
                let slice = Data(self.pcmBuffer.prefix(Self.targetChunkBytes))
                self.pcmBuffer.removeFirst(Self.targetChunkBytes)
                let seq = self.nextSequence
                self.nextSequence += 1
                frames.append((seq, slice))
            }
            return frames
        }

        guard let task = currentTask() else {
            throw StreamingTranscriptionError.notConnected
        }

        for (seq, pcm) in chunksToSend {
            let frame = DoubaoSAUCProtocol.buildAudioRequest(sequence: seq, audioData: pcm, isLast: false)
            do {
                try await task.send(.data(frame))
            } catch {
                throw StreamingTranscriptionError.connectionFailed(error.localizedDescription)
            }
        }
    }

    func commit() async throws {
        let (task, finalSequence, remainingPCM): (URLSessionWebSocketTask, Int32, Data) = try stateLock.withLock {
            guard let task = self.webSocketTask else {
                throw StreamingTranscriptionError.notConnected
            }
            guard !self.hasCommitted else {
                throw StreamingTranscriptionError.notConnected
            }
            self.hasCommitted = true
            let seq = self.nextSequence
            self.nextSequence += 1
            let remaining = self.pcmBuffer
            self.pcmBuffer.removeAll(keepingCapacity: false)
            return (task, seq, remaining)
        }

        let finalFrame = DoubaoSAUCProtocol.buildAudioRequest(
            sequence: finalSequence,
            audioData: remainingPCM,
            isLast: true
        )
        do {
            try await task.send(.data(finalFrame))
            Self.logger.notice(
                "Doubao streaming commit sent seq=-\(finalSequence, privacy: .public) tailBytes=\(remainingPCM.count, privacy: .public)"
            )
        } catch {
            finishFinalizationWithoutResult()
            throw StreamingTranscriptionError.connectionFailed(error.localizedDescription)
        }
    }

    func disconnect() async {
        let (task, loopTask): (URLSessionWebSocketTask?, Task<Void, Never>?) = stateLock.withLock {
            let currentWebSocket = self.webSocketTask
            let currentLoop = self.receiveTask
            self.webSocketTask = nil
            self.receiveTask = nil
            self.pcmBuffer.removeAll(keepingCapacity: false)
            return (currentWebSocket, currentLoop)
        }

        loopTask?.cancel()
        task?.cancel(with: .normalClosure, reason: nil)
        finishFinalizationWithoutResult()
        eventsContinuation?.finish()
    }

    private static func makeSocket(
        apiKey: String, resourceID: String, connectID: String, timeout: TimeInterval
    ) -> URLSessionWebSocketTask {
        var request = URLRequest(url: streamingURL)
        request.timeoutInterval = timeout
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(connectID, forHTTPHeaderField: "X-Api-Request-Id")
        request.setValue(connectID, forHTTPHeaderField: "X-Api-Connect-Id")
        return DoubaoProvider.sharedSession.webSocketTask(with: request)
    }

    // MARK: - API key verification

    /// Probes whether the given Doubao API key can establish a streaming session with `resourceID`.
    static func probeStreamingAuth(apiKey: String, resourceID: String) async -> (
        isValid: Bool, isNetworkError: Bool, errorMessage: String?
    ) {
        let task = makeSocket(
            apiKey: apiKey, resourceID: resourceID, connectID: UUID().uuidString.lowercased(), timeout: 10
        )
        task.resume()
        defer { task.cancel(with: .normalClosure, reason: nil) }

        do {
            let provider = DoubaoStreamingProvider(customVocabulary: [])
            let jsonData = try provider.buildFullClientRequestJSON()
            let frame = DoubaoSAUCProtocol.buildFullClientRequest(sequence: 1, jsonPayload: jsonData)
            try await task.send(.data(frame))

            let response = try await receiveStaticWithTimeout(task: task, timeoutSeconds: 8)
            guard case .data = response else {
                return (false, false, "Unexpected non-binary WebSocket response from Doubao")
            }

            try provider.handleServerMessage(response, isStartupHandshake: true)
            markAuthorized(apiKey: apiKey, resourceID: resourceID)
            return (true, false, nil)
        } catch {
            let enriched = enrichConnectionError(error, from: task)
            if isAuthenticationFailure(error: enriched, task: task) {
                markUnauthorized(apiKey: apiKey, resourceID: resourceID)
            } else {
                markAuthorized(apiKey: apiKey, resourceID: resourceID)
            }
            let hasHTTPResponse = (task.response as? HTTPURLResponse) != nil
            return (false, !hasHTTPResponse, enriched.localizedDescription)
        }
    }

    private static func enrichConnectionError(_ error: Error, from task: URLSessionWebSocketTask) -> Error {
        if let streamingError = error as? StreamingTranscriptionError {
            return streamingError
        }
        if let httpResponse = task.response as? HTTPURLResponse {
            let apiCode = httpResponse.value(forHTTPHeaderField: "X-Api-Status-Code")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let apiMessage = httpResponse.value(forHTTPHeaderField: "X-Api-Message")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            var parts = ["HTTP \(httpResponse.statusCode)"]
            if let apiCode, !apiCode.isEmpty {
                parts.append("code=\(apiCode)")
            }
            if let apiMessage, !apiMessage.isEmpty {
                parts.append(apiMessage)
            }
            return StreamingTranscriptionError.serverError(parts.joined(separator: " "))
        }
        return StreamingTranscriptionError.connectionFailed(error.localizedDescription)
    }

    // MARK: - Private

    private func currentTask() -> URLSessionWebSocketTask? {
        stateLock.withLock { webSocketTask }
    }

    private func buildFullClientRequestJSON() throws -> Data {
        var requestConfig: [String: Any] = [
            "model_name": "bigmodel",
            "enable_itn": DoubaoProvider.isITNEnabled,
            "enable_punc": DoubaoProvider.isPuncEnabled,
            "enable_ddc": DoubaoProvider.isDDCEnabled,
            "show_utterances": true,
            "result_type": "full",
        ]
        if DoubaoProvider.isNonstreamRescoringEnabled {
            requestConfig["enable_nonstream"] = true
        }

        let payload: [String: Any] = [
            "user": [
                "uid": "VoiceInk",
            ],
            "audio": [
                "format": "pcm",
                "codec": "raw",
                "rate": 16_000,
                "bits": 16,
                "channel": 1,
            ],
            "request": requestConfig,
        ]

        guard JSONSerialization.isValidJSONObject(payload),
            let data = try? JSONSerialization.data(withJSONObject: payload)
        else {
            throw StreamingTranscriptionError.connectionFailed("Failed to encode Doubao streaming config")
        }
        return data
    }

    private func startReceiveLoop(task: URLSessionWebSocketTask) {
        let loop = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                do {
                    let message = try await task.receive()
                    let shouldContinue = try self.handleServerMessage(message, isStartupHandshake: false)
                    if !shouldContinue {
                        break
                    }
                } catch is CancellationError {
                    break
                } catch {
                    if !Task.isCancelled {
                        Self.logger.error("Doubao streaming receive ended: \(error.localizedDescription, privacy: .public)")
                        self.eventsContinuation?.yield(.error(error))
                    }
                    break
                }
            }
            self.finishFinalizationWithoutResult()
            self.eventsContinuation?.finish()
        }

        stateLock.withLock {
            self.receiveTask = loop
        }
    }

    @discardableResult
    private func handleServerMessage(
        _ message: URLSessionWebSocketTask.Message,
        isStartupHandshake: Bool
    ) throws -> Bool {
        let frameData: Data
        switch message {
        case .data(let data):
            frameData = data
        case .string(let text):
            Self.logger.notice("Doubao streaming text frame ignored: \(text.prefix(120), privacy: .public)")
            return true
        @unknown default:
            return true
        }

        let parsed = try DoubaoSAUCProtocol.parseServerFrame(frameData)
        switch parsed {
        case .ack:
            return true

        case .error(let code, let errorMessage):
            let formatted = "code=\(code): \(errorMessage)"
            Self.logger.error("Doubao streaming server error \(formatted, privacy: .public)")
            throw StreamingTranscriptionError.serverError(formatted)

        case .response(_, let isLastPackage, let payload):
            var extractedText = ""
            if !payload.isEmpty,
                let decoded = try? JSONDecoder().decode(DoubaoStreamingResponse.self, from: payload)
            {
                if let code = decoded.code, code != 0, code != 20_000_000 {
                    let msg = decoded.message ?? "Doubao streaming error"
                    throw StreamingTranscriptionError.serverError("code=\(code): \(msg)")
                }
                extractedText = decoded.resolvedText
            }

            if isStartupHandshake {
                return true
            }

            let (changed, bestText): (Bool, String) = stateLock.withLock {
                if !extractedText.isEmpty {
                    let didChange = extractedText != self.latestTranscript
                    self.latestTranscript = extractedText
                    return (didChange, extractedText)
                }
                return (false, self.latestTranscript)
            }

            if isLastPackage {
                let finalText = extractedText.isEmpty ? bestText : extractedText
                Self.logger.notice(
                    "Doubao streaming finalized chars=\(finalText.count, privacy: .public)"
                )
                eventsContinuation?.yield(.committed(text: finalText))
                completeFinalization(with: finalText)
                return false
            }

            if changed {
                eventsContinuation?.yield(.partial(text: bestText))
            }
            return true
        }
    }

    private func completeFinalization(with text: String) {
        let shouldEmit: Bool = stateLock.withLock {
            guard !self.didFinishFinalization else { return false }
            self.didFinishFinalization = true
            return true
        }
        guard shouldEmit else { return }
        finalizationContinuation?.yield(text)
        finalizationContinuation?.finish()
    }

    private func finishFinalizationWithoutResult() {
        let shouldClose: Bool = stateLock.withLock {
            guard !self.didFinishFinalization else { return false }
            self.didFinishFinalization = true
            return true
        }
        guard shouldClose else { return }
        finalizationContinuation?.finish()
    }

    private func receiveWithTimeout(
        task: URLSessionWebSocketTask,
        timeoutSeconds: TimeInterval
    ) async throws -> URLSessionWebSocketTask.Message {
        try await Self.receiveStaticWithTimeout(task: task, timeoutSeconds: timeoutSeconds)
    }

    private static func receiveStaticWithTimeout(
        task: URLSessionWebSocketTask,
        timeoutSeconds: TimeInterval
    ) async throws -> URLSessionWebSocketTask.Message {
        try await withThrowingTaskGroup(of: URLSessionWebSocketTask.Message.self) { group in
            group.addTask {
                try await task.receive()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(timeoutSeconds * 1_000_000_000))
                // Abort the pending socket receive so the task group exits immediately on timeout.
                task.cancel(with: .goingAway, reason: nil)
                throw StreamingTranscriptionError.timeout
            }
            guard let first = try await group.next() else {
                throw StreamingTranscriptionError.timeout
            }
            group.cancelAll()
            return first
        }
    }

    private struct DoubaoStreamingResponse: Decodable {
        let code: Int?
        let message: String?
        let result: ResultPayload?

        var resolvedText: String {
            if let text = result?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                return text
            }
            if let utterances = result?.utterances {
                let joined = utterances
                    .compactMap { $0.text?.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .filter { !$0.isEmpty }
                    .joined()
                if !joined.isEmpty {
                    return joined
                }
            }
            return ""
        }

        struct ResultPayload: Decodable {
            let text: String?
            let utterances: [Utterance]?
        }

        struct Utterance: Decodable {
            let text: String?
            let definite: Bool?
        }
    }
}
