// SPDX-License-Identifier: GPL-3.0-or-later
// Added for this modified fork of Beingpax/VoiceInk on 2026-11-30.
// Licensed under the GNU General Public License v3.0 (see LICENSE).

import Foundation
import os

struct DeepSeekProvider: CloudProvider {
    private static let logger = Logger(subsystem: "com.prakashjoshipax.voiceink", category: "DeepSeekProvider")

    static let asrModelID = "deepseek-asr"
    static let maxAudioBytes = 8 * 1024 * 1024 // 8 MiB per DeepSeek ASR docs

    private static let asrURL = URL(string: "https://api.deepseek.com/v1/tools/asr")!
    private static let modelsURL = URL(string: "https://api.deepseek.com/models")!

    // Dedicated long-lived ephemeral session so consecutive DeepSeek ASR calls reuse HTTP/2 connections
    // and TLS session tickets without persisting caches or cookies to disk.
    private static let sharedSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 2
        return URLSession(configuration: config)
    }()

    let modelProvider: ModelProvider = .deepSeek
    let providerKey: String = "DeepSeek"
    let languageCodes: [String]? = nil
    let includesAutoDetect: Bool = true

    var models: [CloudModel] {
        [
            CloudModel(
                name: Self.asrModelID,
                displayName: "DeepSeek ASR",
                description: "DeepSeek speech-to-text API (16-bit PCM WAV / Ogg Opus, auto language detection, up to 120s / 8 MiB).",
                provider: .deepSeek,
                isMultilingual: true,
                supportsStreaming: false,
                supportedLanguages: LanguageDictionary.forCodes([], includesAutoDetect: true)
            )
        ]
    }

    func transcribe(
        audioData: Data, fileName: String, apiKey: String, model _: String, language _: String?,
        customVocabulary _: [String], timeout: TimeInterval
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
        guard audioData.count <= Self.maxAudioBytes else {
            throw CloudTranscriptionError.apiRequestFailed(
                statusCode: 413,
                message: "DeepSeek ASR 限制音频文件不超过 8 MiB（且时长不超过 120 秒）。"
            )
        }

        let boundary = "VoiceInk-DeepSeek-\(UUID().uuidString)"
        let (safeName, mimeType) = Self.resolvedUploadDescriptor(for: fileName)
        let body = Self.buildMultipartBody(
            audioData: audioData,
            fileName: safeName,
            mimeType: mimeType,
            boundary: boundary
        )

        var request = URLRequest(url: Self.asrURL)
        request.httpMethod = "POST"
        request.timeoutInterval = max(timeout, 60)
        request.httpBody = body
        request.setValue("Bearer \(sanitizedKey)", forHTTPHeaderField: "Authorization")
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")

        let (data, httpResponse) = try await performRequest(request: request)
        if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
            throw CloudTranscriptionError.invalidAPIKey
        }

        guard (200...299).contains(httpResponse.statusCode) else {
            let detail = Self.extractErrorMessage(from: data, statusCode: httpResponse.statusCode)
            Self.logger.error(
                "DeepSeek ASR failed http=\(httpResponse.statusCode, privacy: .public) detail=\(detail, privacy: .private)"
            )
            throw CloudTranscriptionError.apiRequestFailed(statusCode: httpResponse.statusCode, message: detail)
        }

        let decoded: DeepSeekASRResponse
        do {
            decoded = try JSONDecoder().decode(DeepSeekASRResponse.self, from: data)
        } catch {
            throw CloudTranscriptionError.noTranscriptionReturned
        }

        let transcript = decoded.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        Self.logger.notice(
            "DeepSeek ASR success http=\(httpResponse.statusCode, privacy: .public) durationMs=\(decoded.durationMS ?? -1, privacy: .public) chars=\(transcript.count, privacy: .public) requestId=\(decoded.requestID ?? "none", privacy: .private)"
        )
        return transcript
    }

    @MainActor
    func makeStreamingProvider(vocabulary _: RecordingVocabulary) -> (any StreamingTranscriptionProvider)? {
        nil
    }

    func verifyAPIKey(_ key: String) async -> (isValid: Bool, errorMessage: String?) {
        let sanitizedKey = Self.sanitizeAPIKey(key)
        guard !sanitizedKey.isEmpty else {
            return (false, String(localized: "API key cannot be empty."))
        }
        guard Self.isValidHeaderValue(sanitizedKey) else {
            return (false, "API Key 格式无效（包含空格、换行或非 ASCII 字符）。")
        }

        var request = URLRequest(url: Self.modelsURL)
        request.httpMethod = "GET"
        request.timeoutInterval = 15
        request.setValue("Bearer \(sanitizedKey)", forHTTPHeaderField: "Authorization")

        do {
            let (data, httpResponse) = try await performRequest(request: request)
            if (200...299).contains(httpResponse.statusCode) {
                return (true, nil)
            }
            if httpResponse.statusCode == 401 || httpResponse.statusCode == 403 {
                return (false, "API Key 无效或无权限（HTTP \(httpResponse.statusCode)）。")
            }
            return (false, Self.extractErrorMessage(from: data, statusCode: httpResponse.statusCode))
        } catch {
            return (false, error.localizedDescription)
        }
    }

    // MARK: - Helpers

    private func performRequest(request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        for attempt in 0..<2 {
            do {
                let (data, response) = try await Self.sharedSession.data(for: request)
                guard let httpResponse = response as? HTTPURLResponse else {
                    throw CloudTranscriptionError.networkError(URLError(.badServerResponse))
                }
                return (data, httpResponse)
            } catch let error as URLError where attempt == 0 && error.code == .networkConnectionLost {
                try Task.checkCancellation()
                Self.logger.notice("DeepSeek connection lost on pooled socket; retrying on fresh connection")
                continue
            }
        }
        throw CloudTranscriptionError.networkError(URLError(.networkConnectionLost))
    }

    static func buildMultipartBody(
        audioData: Data,
        fileName: String,
        mimeType: String,
        boundary: String
    ) -> Data {
        var body = Data(capacity: audioData.count + 256)
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"file\"; filename=\"\(fileName)\"\r\n".utf8))
        body.append(Data("Content-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(audioData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    static func resolvedUploadDescriptor(for fileName: String) -> (fileName: String, mimeType: String) {
        let ext = URL(fileURLWithPath: fileName).pathExtension.lowercased()
        let baseName = URL(fileURLWithPath: fileName)
            .deletingPathExtension()
            .lastPathComponent
            .replacingOccurrences(of: "\"", with: "")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
        let stem = baseName.isEmpty ? "speech" : baseName

        switch ext {
        case "ogg", "opus":
            return ("\(stem).\(ext)", "audio/ogg")
        default:
            return ("\(stem).wav", "audio/wav")
        }
    }

    static func sanitizeAPIKey(_ rawKey: String) -> String {
        let invisibleChars = CharacterSet(charactersIn: "\u{200B}\u{200C}\u{200D}\u{FEFF}\u{00A0}")
        let trimSet = CharacterSet.whitespacesAndNewlines.union(invisibleChars)
        var cleaned = rawKey.trimmingCharacters(in: trimSet)
        if cleaned.count >= 2,
            (cleaned.hasPrefix("\"") && cleaned.hasSuffix("\""))
                || (cleaned.hasPrefix("'") && cleaned.hasSuffix("'"))
        {
            cleaned = String(cleaned.dropFirst().dropLast()).trimmingCharacters(in: trimSet)
        }
        if cleaned.lowercased().hasPrefix("bearer ") {
            cleaned = String(cleaned.dropFirst("bearer ".count)).trimmingCharacters(in: trimSet)
        }
        return cleaned
    }

    private static func isValidHeaderValue(_ value: String) -> Bool {
        !value.isEmpty && value.unicodeScalars.allSatisfy { scalar in
            scalar.value >= 0x21 && scalar.value <= 0x7E
        }
    }

    static func extractErrorMessage(from data: Data, statusCode: Int) -> String {
        if let decoded = try? JSONDecoder().decode(DeepSeekErrorResponse.self, from: data) {
            if let message = decoded.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
                return message
            }
            if let message = decoded.message?.trimmingCharacters(in: .whitespacesAndNewlines), !message.isEmpty {
                return message
            }
            if let detail = decoded.detail?.trimmingCharacters(in: .whitespacesAndNewlines), !detail.isEmpty {
                return detail
            }
        }
        if let raw = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            return String(raw.prefix(200))
        }
        switch statusCode {
        case 400:
            return "音频格式不支持或请求无效（仅支持 16-bit PCM WAV 或 Ogg Opus）。"
        case 408:
            return "音频上传超时（HTTP 408）。"
        case 413:
            return "音频超过 DeepSeek ASR 限制（最大 8 MiB / 120 秒）。"
        default:
            return "DeepSeek API 请求失败（HTTP \(statusCode)）。"
        }
    }

    private struct DeepSeekASRResponse: Decodable {
        let requestID: String?
        let text: String?
        let durationMS: Int?

        private enum CodingKeys: String, CodingKey {
            case requestID = "request_id"
            case text
            case durationMS = "duration_ms"
        }
    }

    private struct DeepSeekErrorResponse: Decodable {
        let error: ErrorPayload?
        let message: String?
        let detail: String?

        struct ErrorPayload: Decodable {
            let message: String?
        }
    }
}
