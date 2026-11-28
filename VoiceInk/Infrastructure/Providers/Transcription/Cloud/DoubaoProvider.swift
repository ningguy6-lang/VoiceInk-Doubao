// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-11-28.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import Foundation
import os

struct DoubaoProvider: CloudProvider {
    private static let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "DoubaoProvider")
    static let seedASRResourceID = "volc.seedasr.auc"
    static let flashASRResourceID = "volc.bigasr.auc_turbo"

    static let enableITNKey = "DoubaoEnableITN"
    static let enablePuncKey = "DoubaoEnablePunc"
    static let enableDDCKey = "DoubaoEnableDDC"

    static var isITNEnabled: Bool {
        UserDefaults.standard.object(forKey: enableITNKey) as? Bool ?? true
    }

    static var isPuncEnabled: Bool {
        UserDefaults.standard.object(forKey: enablePuncKey) as? Bool ?? true
    }

    static var isDDCEnabled: Bool {
        UserDefaults.standard.object(forKey: enableDDCKey) as? Bool ?? true
    }

    private static let submitURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/submit")!
    private static let queryURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/query")!
    private static let flashURL = URL(string: "https://openspeech.bytedance.com/api/v3/auc/bigmodel/recognize/flash")!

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
    let providerKey: String = "Doubao"
    let languageCodes: [String]? = DoubaoProvider.supportedLanguageCodes
    let includesAutoDetect: Bool = true

    var models: [CloudModel] {
        [
            CloudModel(
                name: Self.seedASRResourceID,
                displayName: "Doubao Seed ASR 2.0",
                description: "ByteDance Doubao Seed ASR 2.0 file transcription (Base64 submit + query).",
                provider: .doubao,
                isMultilingual: true,
                supportsStreaming: false,
                supportedLanguages: LanguageDictionary.forCodes(Self.supportedLanguageCodes, includesAutoDetect: true)
            ),
            CloudModel(
                name: Self.flashASRResourceID,
                displayName: "Doubao BigASR Flash",
                description: "ByteDance Doubao Flash file transcription (single synchronous Base64 request).",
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
        let payloadData = try buildAudioPayload(audioData: audioData, fileName: fileName, language: language)

        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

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
                apiKey: sanitizedKey,
                resourceID: resourceID,
                requestID: requestID,
                timeout: max(timeout, 60)
            )
        }
    }

    @MainActor
    func makeStreamingProvider(vocabulary: RecordingVocabulary) -> (any StreamingTranscriptionProvider)? {
        nil
    }

    func verifyAPIKey(_ key: String) async -> (isValid: Bool, errorMessage: String?) {
        let sanitizedKey = Self.sanitizeAPIKey(key)
        guard !sanitizedKey.isEmpty else {
            return (false, String(localized: "API key cannot be empty."))
        }
        guard Self.isValidHeaderValue(sanitizedKey) else {
            return (
                false,
                "API Key 格式无效（包含空格、换行或非 ASCII 字符），请只粘贴纯 x-api-key 字符串。"
            )
        }

        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }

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
            "Doubao flash resource=\(resourceID, privacy: .public) http=\(httpResponse.statusCode, privacy: .public) code=\(apiCode ?? "none", privacy: .public) msg=\(apiMessage ?? "none", privacy: .public) logid=\(logID ?? "none", privacy: .public)"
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
            "Doubao submit resource=\(resourceID, privacy: .public) http=\(submitResponse.statusCode, privacy: .public) code=\(submitCode ?? "none", privacy: .public) msg=\(submitMessage ?? "none", privacy: .public) logid=\(submitLogID ?? "none", privacy: .public)"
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
        var busyRetries = 0

        while true {
            try Task.checkCancellation()

            let remaining = deadline.timeIntervalSinceNow
            if remaining <= 0 {
                throw CloudTranscriptionError.networkError(URLError(.timedOut))
            }

            let elapsed = Date().timeIntervalSince(pollStart)
            let pollInterval: UInt64 = elapsed < 5 ? 500_000_000 : 1_000_000_000
            try await Task.sleep(nanoseconds: pollInterval)
            try Task.checkCancellation()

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
                Self.logger.notice(
                    "Doubao query resource=\(resourceID, privacy: .public) http=\(queryResponse.statusCode, privacy: .public) code=\(queryCode ?? "none", privacy: .public) msg=\(queryMessage ?? "none", privacy: .public) logid=\(queryLogID ?? "none", privacy: .public)"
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
                    try await Task.sleep(nanoseconds: 1_000_000_000)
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

    private func buildAudioPayload(audioData: Data, fileName: String, language: String?) throws -> Data {
        var audioObject: [String: Any] = [
            "data": audioData.base64EncodedString(),
            "format": resolvedAudioFormat(from: fileName),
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

    private func performRequest(session: URLSession, request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await session.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw CloudTranscriptionError.networkError(URLError(.badServerResponse))
        }
        return (data, httpResponse)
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
                "Doubao probe resource=\(resourceID, privacy: .public) http=\(httpResponse.statusCode, privacy: .public) code=\(apiCode ?? "none", privacy: .public) msg=\(apiMessage ?? "none", privacy: .public) logid=\(logID ?? "none", privacy: .public)"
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

    private static func isValidHeaderValue(_ value: String) -> Bool {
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
