// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-11-28.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import Foundation
import os

enum DoubaoRecognitionRoute {
    case file, streaming

    var credentialProvider: String {
        switch self {
        case .file: return "Doubao" // Keep existing installations' shared key.
        case .streaming: return "DoubaoStreaming"
        }
    }

    var hasSavedKey: Bool {
        APIKeyManager.shared.hasAPIKey(forProvider: credentialProvider)
    }

    func apiKey(using read: (String) -> String? = APIKeyManager.shared.getAPIKey(forProvider:)) -> String? {
        read(credentialProvider)
    }
}

struct DoubaoProvider: CloudProvider {
    private static let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "DoubaoProvider")
    static let seedASRResourceID = "volc.seedasr.auc"
    static let seedASRStreamingModelName = "volc.seedasr.sauc"
    static let flashASRResourceID = "volc.bigasr.auc_turbo"
    static let seedASRStreamingDurationResourceID = "volc.seedasr.sauc.duration"
    static let seedASRStreamingConcurrentResourceID = "volc.seedasr.sauc.concurrent"
    static let bigASRStreamingDurationResourceID = "volc.bigasr.sauc.duration"

    static let enableITNKey = "DoubaoEnableITN"
    static let enablePuncKey = "DoubaoEnablePunc"
    static let enableDDCKey = "DoubaoEnableDDC"
    static let enableNonstreamKey = "DoubaoEnableNonstream"
    static let streamingResourceIDKey = "DoubaoStreamingResourceID"

    static var isITNEnabled: Bool {
        UserDefaults.standard.object(forKey: enableITNKey) as? Bool ?? true
    }

    static var isPuncEnabled: Bool {
        UserDefaults.standard.object(forKey: enablePuncKey) as? Bool ?? true
    }

    static var isDDCEnabled: Bool {
        UserDefaults.standard.object(forKey: enableDDCKey) as? Bool ?? true
    }

    static var isNonstreamRescoringEnabled: Bool {
        UserDefaults.standard.object(forKey: enableNonstreamKey) as? Bool ?? true
    }

    static var streamingResourceID: String {
        let stored = UserDefaults.standard.string(forKey: streamingResourceIDKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stored, !stored.isEmpty else {
            return seedASRStreamingDurationResourceID
        }
        return stored
    }

    private static let submitURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/submit")!
    private static let queryURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/query")!
    private static let flashURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash")!

    // Dedicated long-lived ephemeral session so consecutive Doubao requests reuse HTTP/2 connections
    // and TLS 1.3 session tickets without persisting cookies or response caches to disk.
    static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    private static let supportedLanguageCodes = [
        "zh", "en", "ja", "ko", "yue", "fr", "de", "es", "ru", "pt", "it", "vi", "th", "id", "ar",
    ]

    private static let languageCodeMap: [String: String] = [
        "zh": "zh-CN",
        "en": "en-US",
        "ja": "ja-JP",
        "ko": "ko-KR",
        "yue": "zh-HK",
        "fr": "fr-FR",
        "de": "de-DE",
        "es": "es-MX",
        "ru": "ru-RU",
        "pt": "pt-BR",
        "it": "it-IT",
        "vi": "vi-VN",
        "th": "th-TH",
        "id": "id-ID",
        "ar": "ar-SA",
    ]

    let modelProvider: ModelProvider = .doubao
    let providerKey = DoubaoRecognitionRoute.file.credentialProvider
    let languageCodes: [String]? = DoubaoProvider.supportedLanguageCodes
    let includesAutoDetect: Bool = true

    func hasConfiguredKey(for modelName: String?) -> Bool {
        switch modelName {
        case nil:
            return DoubaoRecognitionRoute.file.hasSavedKey || DoubaoRecognitionRoute.streaming.hasSavedKey
        case Self.seedASRStreamingModelName:
            return DoubaoRecognitionRoute.streaming.hasSavedKey
        default:
            return DoubaoRecognitionRoute.file.hasSavedKey
        }
    }

    var models: [CloudModel] {
        [
            CloudModel(
                name: Self.seedASRResourceID,
                displayName: "Doubao Seed ASR 2.0（文件）",
                description: "字节豆包 Seed ASR 2.0 录音文件异步识别（仅使用文件识别密钥）。",
                provider: .doubao,
                isMultilingual: true,
                supportsStreaming: false,
                supportedLanguages: LanguageDictionary.forCodes(Self.supportedLanguageCodes, includesAutoDetect: true)
            ),
            CloudModel(
                name: Self.seedASRStreamingModelName,
                displayName: "Doubao Seed ASR 2.0（实时流式）",
                description: "字节豆包 SAUC v3 WebSocket 实时流式语音识别（仅使用流式识别密钥）。",
                provider: .doubao,
                isMultilingual: true,
                supportsStreaming: true,
                supportedLanguages: LanguageDictionary.forCodes(Self.supportedLanguageCodes, includesAutoDetect: true)
            ),
            CloudModel(
                name: Self.flashASRResourceID,
                displayName: "Doubao BigASR Flash（文件）",
                description: "字节豆包 Flash 极速单次文件识别（仅使用文件识别密钥）。",
                provider: .doubao,
                isMultilingual: true,
                supportsStreaming: false,
                supportedLanguages: LanguageDictionary.forCodes(Self.supportedLanguageCodes, includesAutoDetect: true)
            ),
        ]
    }

    func transcribe(
        audioData: Data, fileName: String, apiKey: String, model: String, language: String?,
        customVocabulary: [String], timeout: TimeInterval
    ) async throws -> String {
        if model == Self.seedASRStreamingModelName {
            throw CloudTranscriptionError.apiRequestFailed(
                statusCode: 400,
                message: "「Doubao Seed ASR 2.0（实时流式）」仅用于实时录音流式识别；离线文件请选用「Doubao Seed ASR 2.0（文件）」或「Doubao BigASR Flash（文件）」。"
            )
        }
        let sanitizedKey = Self.sanitizeAPIKey(apiKey)
        guard !sanitizedKey.isEmpty else {
            throw CloudTranscriptionError.missingAPIKey
        }
        guard Self.isValidHeaderValue(sanitizedKey) else {
            throw CloudTranscriptionError.invalidAPIKey
        }
        guard !audioData.isEmpty else {
            throw CloudTranscriptionError.audioFileNotFound
        }

        let resourceID = resolvedResourceID(for: model)
        let requestID = UUID().uuidString.lowercased()
        let audioFormat = resolvedAudioFormat(from: fileName)
        let audioDurationSeconds = Self.estimateAudioDurationSeconds(audioData: audioData, format: audioFormat)
        let payloadData = try buildAudioPayload(audioData: audioData, audioFormat: audioFormat, language: language)
        let session = Self.sharedSession

        if resourceID == Self.flashASRResourceID {
            return try await transcribeFlash(
                session: session,
                payloadData: payloadData,
                apiKey: sanitizedKey,
                resourceID: resourceID,
                requestID: requestID,
                timeout: max(timeout, 30)
            )
        } else {
            return try await transcribeAsyncSubmitAndQuery(
                session: session,
                payloadData: payloadData,
                audioDurationSeconds: audioDurationSeconds,
                apiKey: sanitizedKey,
                resourceID: resourceID,
                requestID: requestID,
                timeout: max(timeout, 60)
            )
        }
    }

    @MainActor
    func makeStreamingProvider(vocabulary: RecordingVocabulary) -> (any StreamingTranscriptionProvider)? {
        DoubaoStreamingProvider(customVocabulary: vocabulary.terms)
    }

    func verifyAPIKey(_ key: String) async -> (isValid: Bool, errorMessage: String?) {
        let result = await checkAPIKey(key)
        return (result.route != nil, result.errorMessage)
    }

    /// With no route selected (onboarding), save the key in the slot whose endpoint accepted it.
    func checkAPIKey(_ key: String, for route: DoubaoRecognitionRoute? = nil) async -> (
        route: DoubaoRecognitionRoute?, errorMessage: String?
    ) {
        let sanitizedKey = Self.sanitizeAPIKey(key)
        guard !sanitizedKey.isEmpty else {
            return (nil, String(localized: "API key cannot be empty."))
        }
        guard Self.isValidHeaderValue(sanitizedKey) else {
            return (
                nil,
                "API Key 格式无效（包含空格、换行或非 ASCII 字符），请只粘贴纯 x-api-key 字符串。"
            )
        }

        if route != .streaming {
            let file = await checkFileAPIKey(sanitizedKey)
            if file.isValid { return (.file, nil) }
            if route == .file { return (nil, file.errorMessage) }
        }

        let stream = await DoubaoStreamingProvider.probeStreamingAuth(
            apiKey: sanitizedKey, resourceID: Self.streamingResourceID
        )
        return (stream.isValid ? .streaming : nil, stream.errorMessage)
    }

    private func checkFileAPIKey(_ sanitizedKey: String) async -> (isValid: Bool, errorMessage: String?) {
        let session = Self.sharedSession
        let seedProbe = await probeEndpoint(
            session: session,
            url: Self.queryURL,
            apiKey: sanitizedKey,
            resourceID: Self.seedASRResourceID,
            body: Data("{}".utf8)
        )
        if seedProbe.isValid {
            return (true, nil)
        }

        // If the account only enabled Flash (volc.bigasr.auc_turbo), verify against the flash endpoint too.
        if !seedProbe.isNetworkError {
            let flashProbeBody = Data(#"{"user":{"uid":"VoiceInk"},"audio":{},"request":{"model_name":"bigmodel"}}"#.utf8)
            let flashProbe = await probeEndpoint(
                session: session,
                url: Self.flashURL,
                apiKey: sanitizedKey,
                resourceID: Self.flashASRResourceID,
                body: flashProbeBody
            )
            if flashProbe.isValid {
                return (true, nil)
            }
        }

        return (false, seedProbe.errorMessage)
    }

    // MARK: - Flash Synchronous Transcription

    private func transcribeFlash(
        session: URLSession,
        payloadData: Data,
        apiKey: String,
        resourceID: String,
        requestID: String,
        timeout: TimeInterval
    ) async throws -> String {
        let request = makeRequest(
            url: Self.flashURL,
            apiKey: apiKey,
            resourceID: resourceID,
            requestID: requestID,
            sequence: "-1",
            logID: nil,
            body: payloadData,
            timeout: timeout
        )

        let (data, httpResponse) = try await performRequest(session: session, request: request)
        let apiCode = headerValue("X-Api-Status-Code", from: httpResponse)
        let apiMessage = headerValue("X-Api-Message", from: httpResponse)
        let logID = headerValue("X-Tt-Logid", from: httpResponse)
        Self.logger.notice(
            "Doubao flash resource=\(resourceID, privacy: .public) http=\(httpResponse.statusCode, privacy: .public) code=\(apiCode ?? "none", privacy: .public) msg=\(apiMessage ?? "none", privacy: .private) logid=\(logID ?? "none", privacy: .private)"
        )

        if let authError = authErrorIfPresent(
            httpStatus: httpResponse.statusCode, apiCode: apiCode, apiMessage: apiMessage, body: data
        ) {
            throw authError
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            throw CloudTranscriptionError.apiRequestFailed(
                statusCode: httpResponse.statusCode,
                message: formattedErrorMessage(apiCode: apiCode, apiMessage: apiMessage, body: data)
            )
        }

        if apiCode == "20000003" {
            return ""
        }

        if let apiCode, !apiCode.isEmpty, apiCode != "20000000" {
            throw CloudTranscriptionError.apiRequestFailed(
                statusCode: Int(apiCode) ?? httpResponse.statusCode,
                message: formattedErrorMessage(apiCode: apiCode, apiMessage: apiMessage, body: data)
            )
        }

        return try parseTranscript(from: data)
    }

    // MARK: - Async Submit + Query Transcription

    private func transcribeAsyncSubmitAndQuery(
        session: URLSession,
        payloadData: Data,
        audioDurationSeconds: Double,
        apiKey: String,
        resourceID: String,
        requestID: String,
        timeout: TimeInterval
    ) async throws -> String {
        let deadline = Date().addingTimeInterval(timeout)

        let submitRequest = makeRequest(
            url: Self.submitURL,
            apiKey: apiKey,
            resourceID: resourceID,
            requestID: requestID,
            sequence: "-1",
            logID: nil,
            body: payloadData,
            timeout: min(timeout, 60)
        )

        let (submitData, submitResponse) = try await performRequest(session: session, request: submitRequest)
        let submitCode = headerValue("X-Api-Status-Code", from: submitResponse)
        let submitMessage = headerValue("X-Api-Message", from: submitResponse)
        let submitLogID = headerValue("X-Tt-Logid", from: submitResponse)
        Self.logger.notice(
            "Doubao submit resource=\(resourceID, privacy: .public) http=\(submitResponse.statusCode, privacy: .public) code=\(submitCode ?? "none", privacy: .public) msg=\(submitMessage ?? "none", privacy: .private) logid=\(submitLogID ?? "none", privacy: .private)"
        )

        if let authError = authErrorIfPresent(
            httpStatus: submitResponse.statusCode, apiCode: submitCode, apiMessage: submitMessage, body: submitData
        ) {
            throw authError
        }

        guard (200...299).contains(submitResponse.statusCode) else {
            throw CloudTranscriptionError.apiRequestFailed(
                statusCode: submitResponse.statusCode,
                message: formattedErrorMessage(apiCode: submitCode, apiMessage: submitMessage, body: submitData)
            )
        }

        if let submitCode, !submitCode.isEmpty, submitCode != "20000000" {
            throw CloudTranscriptionError.apiRequestFailed(
                statusCode: Int(submitCode) ?? submitResponse.statusCode,
                message: formattedErrorMessage(apiCode: submitCode, apiMessage: submitMessage, body: submitData)
            )
        }

        let queryBody = Data("{}".utf8)
        let pollStart = Date()
        var pollAttempt = 0
        var busyRetries = 0
        var skipNextPollSleep = false

        while true {
            try Task.checkCancellation()

            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw CloudTranscriptionError.networkError(URLError(.timedOut))
            }

            if skipNextPollSleep {
                skipNextPollSleep = false
            } else {
                let elapsed = Date().timeIntervalSince(pollStart)
                let pollInterval = Self.pollIntervalNanoseconds(
                    forAttempt: pollAttempt,
                    elapsed: elapsed,
                    audioDurationSeconds: audioDurationSeconds
                )
                let maxSleepNs = UInt64(min(remaining, 2.0) * 1_000_000_000)
                try await Task.sleep(nanoseconds: min(pollInterval, maxSleepNs))
                try Task.checkCancellation()
            }

            pollAttempt += 1

            let queryRequest = makeRequest(
                url: Self.queryURL,
                apiKey: apiKey,
                resourceID: resourceID,
                requestID: requestID,
                sequence: nil,
                logID: submitLogID,
                body: queryBody,
                timeout: min(max(deadline.timeIntervalSinceNow, 5), 30)
            )

            let (queryData, queryResponse) = try await performRequest(session: session, request: queryRequest)
            let queryCode = headerValue("X-Api-Status-Code", from: queryResponse)
            let queryMessage = headerValue("X-Api-Message", from: queryResponse)
            if queryCode != "20000001" && queryCode != "20000002" {
                let queryLogID = headerValue("X-Tt-Logid", from: queryResponse)
                let durationLabel = String(format: "%.1f", audioDurationSeconds)
                Self.logger.notice(
                    "Doubao query resource=\(resourceID, privacy: .public) http=\(queryResponse.statusCode, privacy: .public) code=\(queryCode ?? "none", privacy: .public) msg=\(queryMessage ?? "none", privacy: .private) audioSec=\(durationLabel, privacy: .public) polls=\(pollAttempt, privacy: .public) logid=\(queryLogID ?? "none", privacy: .private)"
                )
            }

            if let authError = authErrorIfPresent(
                httpStatus: queryResponse.statusCode, apiCode: queryCode, apiMessage: queryMessage, body: queryData
            ) {
                throw authError
            }

            guard (200...299).contains(queryResponse.statusCode) else {
                throw CloudTranscriptionError.apiRequestFailed(
                    statusCode: queryResponse.statusCode,
                    message: formattedErrorMessage(apiCode: queryCode, apiMessage: queryMessage, body: queryData)
                )
            }

            switch queryCode {
            case "20000000":
                return try parseTranscript(from: queryData)
            case "20000001", "20000002":
                continue
            case "20000003":
                return ""
            case "55000031":
                busyRetries += 1
                if busyRetries <= 3 {
                    try await Task.sleep(nanoseconds: 400_000_000)
                    skipNextPollSleep = true
                    continue
                }
                throw CloudTranscriptionError.apiRequestFailed(
                    statusCode: 55000031,
                    message: formattedErrorMessage(apiCode: queryCode, apiMessage: queryMessage, body: queryData)
                )
            default:
                throw CloudTranscriptionError.apiRequestFailed(
                    statusCode: queryCode.flatMap(Int.init) ?? queryResponse.statusCode,
                    message: formattedErrorMessage(apiCode: queryCode, apiMessage: queryMessage, body: queryData)
                )
            }
        }
    }

    // MARK: - Helpers

    private func resolvedResourceID(for model: String) -> String {
        if model == Self.flashASRResourceID {
            return Self.flashASRResourceID
        }
        return Self.seedASRResourceID
    }

    private func buildAudioPayload(audioData: Data, audioFormat: String, language: String?) throws -> Data {
        var audioObject: [String: Any] = [
            "data": audioData.base64EncodedString(),
            "format": audioFormat,
        ]

        if let mappedLanguage = mappedLanguageCode(from: language) {
            audioObject["language"] = mappedLanguage
        }

        let payload: [String: Any] = [
            "user": [
                "uid": "VoiceInk",
            ],
            "audio": audioObject,
            "request": [
                "model_name": "bigmodel",
                "enable_itn": Self.isITNEnabled,
                "enable_punc": Self.isPuncEnabled,
                "enable_ddc": Self.isDDCEnabled,
                "show_utterances": false,
            ],
        ]

        guard JSONSerialization.isValidJSONObject(payload),
            let data = try? JSONSerialization.data(withJSONObject: payload)
        else {
            throw CloudTranscriptionError.dataEncodingError
        }
        return data
    }

    private func resolvedAudioFormat(from fileName: String) -> String {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        switch ext {
        case "wav", "mp3", "ogg", "m4a", "flac", "aac", "mp4", "opus", "raw":
            return ext
        default:
            return "wav"
        }
    }

    private func mappedLanguageCode(from language: String?) -> String? {
        guard let language else { return nil }
        let normalized = language.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, normalized.lowercased() != "auto" else { return nil }
        if let mapped = Self.languageCodeMap[normalized.lowercased()] {
            return mapped
        }
        return normalized
    }

    private func makeRequest(
        url: URL,
        apiKey: String,
        resourceID: String,
        requestID: String,
        sequence: String?,
        logID: String?,
        body: Data,
        timeout: TimeInterval
    ) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "X-Api-Key")
        request.setValue(resourceID, forHTTPHeaderField: "X-Api-Resource-Id")
        request.setValue(requestID, forHTTPHeaderField: "X-Api-Request-Id")
        if let sequence {
            request.setValue(sequence, forHTTPHeaderField: "X-Api-Sequence")
        }
        if let logID, !logID.isEmpty {
            request.setValue(logID, forHTTPHeaderField: "X-Tt-Logid")
        }
        return request
    }

    /// Estimates audio duration in seconds from RIFF/WAVE headers, falling back to byte-rate heuristics.
    static func estimateAudioDurationSeconds(audioData: Data, format: String) -> Double {
        if format == "wav", let wavDuration = parseWAVDurationSeconds(from: audioData) {
            return wavDuration
        }
        let estimatedBytesPerSecond: Double = (format == "wav" || format == "raw") ? 32_000.0 : 16_000.0
        return Double(audioData.count) / estimatedBytesPerSecond
    }

    private static func parseWAVDurationSeconds(from data: Data) -> Double? {
        data.withUnsafeBytes { rawBuffer in
            let count = rawBuffer.count
            guard count >= 44 else { return nil }
            guard rawBuffer[0] == 0x52, rawBuffer[1] == 0x49, rawBuffer[2] == 0x46, rawBuffer[3] == 0x46, // "RIFF"
                  rawBuffer[8] == 0x57, rawBuffer[9] == 0x41, rawBuffer[10] == 0x56, rawBuffer[11] == 0x45 // "WAVE"
            else {
                return nil
            }

            func readUInt32LE(at offset: Int) -> UInt32 {
                UInt32(rawBuffer[offset])
                    | (UInt32(rawBuffer[offset + 1]) << 8)
                    | (UInt32(rawBuffer[offset + 2]) << 16)
                    | (UInt32(rawBuffer[offset + 3]) << 24)
            }

            var offset = 12
            var byteRate: UInt32 = 0
            var dataSize = 0
            var foundDataChunk = false

            while offset + 8 <= count {
                let id0 = rawBuffer[offset]
                let id1 = rawBuffer[offset + 1]
                let id2 = rawBuffer[offset + 2]
                let id3 = rawBuffer[offset + 3]
                let chunkSize = Int(readUInt32LE(at: offset + 4))
                let payloadStart = offset + 8

                guard chunkSize >= 0 else { break }

                // "fmt " chunk: byteRate lives at offset +8..+11
                if id0 == 0x66, id1 == 0x6D, id2 == 0x74, id3 == 0x20,
                   chunkSize >= 16, payloadStart + 12 <= count
                {
                    byteRate = readUInt32LE(at: payloadStart + 8)
                }
                // "data" chunk
                else if id0 == 0x64, id1 == 0x61, id2 == 0x74, id3 == 0x61 {
                    let available = max(0, count - payloadStart)
                    dataSize = (chunkSize > 0 && chunkSize <= available) ? chunkSize : available
                    foundDataChunk = true
                }

                if byteRate > 0 && foundDataChunk {
                    return Double(dataSize) / Double(byteRate)
                }

                let paddedSize = chunkSize + (chunkSize & 1)
                let nextOffset = payloadStart + paddedSize
                guard nextOffset > offset, nextOffset <= count else { break }
                offset = nextOffset
            }

            return nil
        }
    }

    /// Computes the next Seed ASR 2.0 poll sleep duration (in nanoseconds) based on audio duration and attempt count.
    /// Grounded in measured Doubao Seed ASR 2.0 completion times:
    /// - 3-8s audio typically finishes in ~300-600ms (with a minority finishing at ~600-900ms)
    /// - 9-16s audio consistently finishes in ~600-1100ms
    /// - 18s+ audio finishes in ~1.2s+
    static func pollIntervalNanoseconds(
        forAttempt attempt: Int,
        elapsed: TimeInterval,
        audioDurationSeconds: Double
    ) -> UInt64 {
        if attempt == 0 {
            let clampedDuration = max(0, audioDurationSeconds)
            let initialSeconds = min(max(0.15 + 0.025 * clampedDuration, 0.15), 0.85)
            return UInt64(initialSeconds * 1_000_000_000)
        }

        if audioDurationSeconds <= 15 {
            switch attempt {
            case 1: return 80_000_000
            case 2: return 150_000_000
            case 3: return 250_000_000
            case 4: return 400_000_000
            default: return elapsed < 5 ? 500_000_000 : 1_000_000_000
            }
        } else if audioDurationSeconds <= 60 {
            switch attempt {
            case 1: return 200_000_000
            case 2: return 300_000_000
            default: return elapsed < 5 ? 500_000_000 : 1_000_000_000
            }
        } else {
            if attempt == 1 {
                return 500_000_000
            }
            return elapsed < 15 ? 1_000_000_000 : 1_500_000_000
        }
    }

    private func performRequest(session: URLSession, request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        for attempt in 0..<2 {
            do {
                let (data, response) = try await session.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw CloudTranscriptionError.networkError(URLError(.badServerResponse))
                }
                return (data, httpResponse)
            } catch let error as URLError where attempt == 0 && error.code == .networkConnectionLost {
                try Task.checkCancellation()
                Self.logger.notice("Doubao connection lost on pooled socket; retrying on fresh connection")
                continue
            }
        }
        throw CloudTranscriptionError.networkError(URLError(.networkConnectionLost))
    }

    private func parseTranscript(from data: Data) throws -> String {
        let decoded: DoubaoAPIResponse
        do {
            decoded = try JSONDecoder().decode(DoubaoAPIResponse.self, from: data)
        } catch {
            throw CloudTranscriptionError.noTranscriptionReturned
        }

        if let text = decoded.result?.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
            return text
        }

        if let utterances = decoded.result?.utterances {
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

    private func probeEndpoint(
        session: URLSession,
        url: URL,
        apiKey: String,
        resourceID: String,
        body: Data
    ) async -> (isValid: Bool, isNetworkError: Bool, errorMessage: String?) {
        let request = makeRequest(
            url: url,
            apiKey: apiKey,
            resourceID: resourceID,
            requestID: UUID().uuidString.lowercased(),
            sequence: url == Self.flashURL ? "-1" : nil,
            logID: nil,
            body: body,
            timeout: 15
        )

        do {
            let (data, httpResponse) = try await performRequest(session: session, request: request)
            let apiCode = headerValue("X-Api-Status-Code", from: httpResponse)
            let apiMessage = headerValue("X-Api-Message", from: httpResponse)
            let logID = headerValue("X-Tt-Logid", from: httpResponse)
            Self.logger.notice(
                "Doubao probe resource=\(resourceID, privacy: .public) http=\(httpResponse.statusCode, privacy: .public) code=\(apiCode ?? "none", privacy: .public) msg=\(apiMessage ?? "none", privacy: .private) logid=\(logID ?? "none", privacy: .private)"
            )

            if authErrorIfPresent(
                httpStatus: httpResponse.statusCode, apiCode: apiCode, apiMessage: apiMessage, body: data
            ) != nil {
                return (
                    false,
                    false,
                    formattedErrorMessage(apiCode: apiCode, apiMessage: apiMessage, body: data)
                )
            }

            // Only treat known post-auth status codes or non-auth 2xx responses as verified
            // (never accept 45000000/45000010/45000030 or arbitrary 400).
            // Note: `/query` returns HTTP 200 with code=45000092 ("The task was not found for this application")
            // for a random probe UUID once X-Api-Key and X-Api-Resource-Id have been authenticated and authorized.
            let postAuthCodes: Set<String> = [
                "20000000", "20000001", "20000002", "20000003",
                "45000001", "45000002", "45000092", "55000001", "55000031",
            ]
            if let apiCode, postAuthCodes.contains(apiCode) {
                return (true, false, nil)
            }

            if (200...299).contains(httpResponse.statusCode) {
                return (true, false, nil)
            }

            return (
                false,
                false,
                formattedErrorMessage(apiCode: apiCode, apiMessage: apiMessage, body: data)
            )
        } catch {
            return (false, true, error.localizedDescription)
        }
    }

    static func sanitizeAPIKey(_ rawKey: String) -> String {
        let invisibleChars = CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{FEFF}\u{00A0}")
        let trimSet = CharacterSet.whitespacesAndNewlines.union(invisibleChars)
        func stripWrappingQuotes(_ value: String) -> String {
            var current = value.trimmingCharacters(in: trimSet)
            if current.count >= 2,
                (current.hasPrefix("\"") && current.hasSuffix("\""))
                    || (current.hasPrefix("'") && current.hasSuffix("'"))
            {
                current = String(current.dropFirst().dropLast()).trimmingCharacters(in: trimSet)
            }
            return current
        }
        var cleaned = stripWrappingQuotes(rawKey)
        if cleaned.lowercased().hasPrefix("x-api-key:") {
            cleaned = stripWrappingQuotes(String(cleaned.dropFirst("x-api-key:".count)))
        }
        return cleaned
    }

    static func isValidHeaderValue(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x21 && scalar.value <= 0x7E
        }
    }

    private func authErrorIfPresent(
        httpStatus: Int, apiCode: String?, apiMessage: String?, body: Data
    ) -> CloudTranscriptionError? {
        if httpStatus == 401 || httpStatus == 403 {
            return .invalidAPIKey
        }
        if let apiCode, ["45000000", "45000010", "45000011", "45000030"].contains(apiCode) {
            return .invalidAPIKey
        }
        let bodyText = String(data: body, encoding: .utf8)
        let combined = [apiMessage, bodyText].compactMap { $0 }.joined(separator: " ").lowercased()
        if combined.contains("unauthorized") || combined.contains("auth") || combined.contains("not granted")
            || combined.contains("permission") || combined.contains("invalid api key")
            || combined.contains("invalid key") || combined.contains("access denied")
            || combined.contains("app key not found") || combined.contains("resource not")
            || combined.contains("not activated")
        {
            return .invalidAPIKey
        }
        return nil
    }

    private func headerValue(_ name: String, from response: HTTPURLResponse) -> String? {
        response.value(forHTTPHeaderField: name)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func formattedErrorMessage(apiCode: String?, apiMessage: String?, body: Data) -> String {
        var parts: [String] = []
        if let apiCode, !apiCode.isEmpty {
            parts.append("code=\(apiCode)")
        }
        if let apiMessage, !apiMessage.isEmpty {
            parts.append(apiMessage)
        }
        if parts.isEmpty, let text = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !text.isEmpty
        {
            parts.append(String(text.prefix(200)))
        }
        return parts.isEmpty ? "Unknown Doubao API error" : parts.joined(separator: ": ")
    }

    private struct DoubaoAPIResponse: Decodable {
        let result: ResultPayload?

        struct ResultPayload: Decodable {
            let text: String?
            let utterances: [Utterance]?
        }

        struct Utterance: Decodable {
            let text: String?
        }
    }
}
