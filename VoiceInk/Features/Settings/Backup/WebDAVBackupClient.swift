import Foundation
import os

struct RemoteBackup: Identifiable {
    let name: String
    let date: Date?
    let size: Int64?
    var id: String { name }
    var encrypted: Bool { name.hasSuffix(".vibak") }

    var label: String {
        guard let date else { return name }
        return [date.formatted(date: .abbreviated, time: .standard), backupText(encrypted ? "Encrypted backup" : "Plain ZIP"),
                size.map(BackupFiles.format)].compactMap { $0 }.joined(separator: " · ")
    }
}

struct WebDAVBackupClient {
    let directory: URL
    let username: String
    private let authorization: String?
    private let credential: URLCredential?
    private let session: URLSession
    private let progress: Progress?

    init(address: String, username: String, password: String, progress: Progress? = nil,
         configuration: URLSessionConfiguration = .ephemeral) throws {
        guard let url = Self.directoryURL(address), !username.contains(":") else { throw FullBackupError.invalidServer }
        directory = url
        self.username = username
        self.progress = progress
        authorization = username.isEmpty && password.isEmpty ? nil : "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        credential = authorization == nil ? nil : URLCredential(user: username, password: password, persistence: .none)
        let delegate = WebDAVSessionDelegate(directory: url, credential: credential)
        session = URLSession(configuration: configuration, delegate: delegate, delegateQueue: nil)
    }

    static func directoryURL(_ address: String) -> URL? {
        guard var parts = URLComponents(string: address.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(parts.scheme?.lowercased()), let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              !parts.path.contains("\\"), !parts.path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." })
        else { return nil }
        if !parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath += "/" }
        return parts.url
    }

    func close() { session.finishTasksAndInvalidate() }

    private func transferDelegate() -> WebDAVSessionDelegate? {
        progress.map { WebDAVSessionDelegate(directory: directory, credential: credential, progress: $0) }
    }

    private func request(_ method: String, file: String? = nil) throws -> URLRequest {
        var url = directory
        if let file {
            guard Self.isBackupName(file) else { throw FullBackupError.invalidResponse }
            url.appendPathComponent(file)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(authorization, forHTTPHeaderField: "Authorization")
        return request
    }

    static func name(encrypted: Bool, now: Date = Date()) -> String {
        let stamp = ISO8601DateFormatter().string(from: now).replacingOccurrences(of: ":", with: "-")
        return "VoiceInk-\(stamp)-\(UUID().uuidString.lowercased()).\(encrypted ? "vibak" : "zip")"
    }

    static func isBackupName(_ name: String) -> Bool {
        name.hasPrefix("VoiceInk-") && (name.hasSuffix(".zip") || name.hasSuffix(".vibak"))
            && name.utf8.count < 240 && name.utf8.allSatisfy {
                (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45, 46, 95].contains($0)
            }
    }

    func upload(_ file: URL, name: String) async throws {
        let size = try BackupFiles.size(file)
        progress?.totalUnitCount = size
        progress?.completedUnitCount = 0
        var put = try request("PUT", file: name)
        put.setValue("*", forHTTPHeaderField: "If-None-Match")
        put.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        let delegate = transferDelegate()
        defer { delegate?.stopObserving() }
        let (_, response) = try await session.upload(for: put, fromFile: file, delegate: delegate)
        try check(response, statuses: [200, 201, 204])
        progress?.completedUnitCount = size
    }

    func download(_ name: String, to file: URL) async throws {
        progress?.totalUnitCount = -1
        progress?.completedUnitCount = 0
        let delegate = transferDelegate()
        defer { delegate?.stopObserving() }
        let (temp, response) = try await session.download(for: request("GET", file: name), delegate: delegate)
        defer { try? FileManager.default.removeItem(at: temp) }
        try check(response, statuses: [200])
        let size = try BackupFiles.size(temp)
        progress?.totalUnitCount = size
        progress?.completedUnitCount = size
        try FileManager.default.moveItem(at: temp, to: file)
    }

    func testConnection() async throws {
        let resources = try await properties(depth: 0)
        guard resources.contains(where: { $0.collection && localURL(for: $0.href)?.path == directory.path }) else {
            throw FullBackupError.invalidResponse
        }
    }

    func list() async throws -> [RemoteBackup] {
        let resources = try await properties(depth: 1)
        let date = DateFormatter()
        date.locale = Locale(identifier: "en_US_POSIX")
        date.timeZone = TimeZone(secondsFromGMT: 0)
        date.dateFormat = "yyyy-MM-dd'T'HH-mm-ss'Z'"
        let modified = DateFormatter()
        modified.locale = date.locale
        modified.timeZone = date.timeZone
        modified.dateFormat = "EEE',' dd MMM yyyy HH':'mm':'ss zzz"
        var entries: [String: RemoteBackup] = [:]
        for resource in resources where !resource.collection {
            guard let url = localURL(for: resource.href) else { continue }
            let name = url.lastPathComponent
            guard Self.isBackupName(name), url.path == directory.appendingPathComponent(name).path else { continue }
            let stamp = String(name.dropFirst("VoiceInk-".count).prefix(20))
            let created = date.date(from: stamp) ?? resource.modified.flatMap(modified.date(from:))
            entries[name] = RemoteBackup(name: name, date: created, size: resource.size)
        }
        return entries.values.sorted { ($0.date ?? .distantPast, $0.name) > ($1.date ?? .distantPast, $1.name) }
    }

    private func localURL(for href: String) -> URL? {
        guard let url = URL(string: href, relativeTo: directory)?.absoluteURL,
              url.scheme?.lowercased() == directory.scheme?.lowercased(), url.host?.lowercased() == directory.host?.lowercased(),
              (url.port ?? defaultPort) == (directory.port ?? defaultPort),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil
        else { return nil }
        return url
    }

    private var defaultPort: Int { directory.scheme?.lowercased() == "https" ? 443 : 80 }

    private func properties(depth: Int) async throws -> [WebDAVListing.Resource] {
        var find = try request("PROPFIND")
        find.setValue(String(depth), forHTTPHeaderField: "Depth")
        find.setValue("application/xml; charset=utf-8", forHTTPHeaderField: "Content-Type")
        find.httpBody = Data(#"<?xml version="1.0"?><d:propfind xmlns:d="DAV:"><d:prop><d:resourcetype/><d:getcontentlength/><d:getlastmodified/></d:prop></d:propfind>"#.utf8)
        let (file, response) = try await session.download(for: find)
        defer { try? FileManager.default.removeItem(at: file) }
        try check(response, statuses: [207])
        guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= 8 << 20 else {
            throw FullBackupError.invalidResponse
        }
        return try WebDAVListing.resources(in: Data(contentsOf: file))
    }

    private func check(_ response: URLResponse, statuses: Set<Int>) throws {
        guard let http = response as? HTTPURLResponse else { throw FullBackupError.invalidResponse }
        guard statuses.contains(http.statusCode) else { throw FullBackupError.http(http.statusCode) }
    }
}

private final class WebDAVSessionDelegate: NSObject, URLSessionTaskDelegate {
    let directory: URL
    let credential: URLCredential?
    let progress: Progress?
    private let observation = OSAllocatedUnfairLock<NSKeyValueObservation?>(initialState: nil)

    init(directory: URL, credential: URLCredential?, progress: Progress? = nil) {
        self.directory = directory
        self.credential = credential
        self.progress = progress
    }

    // Async download(for:) supplies its own download completion handler. The
    // task's byte counters still change throughout uploads and downloads.
    func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) {
        guard let progress else { return }
        let uploading = task.originalRequest?.httpMethod == "PUT"
        let counter: KeyPath<URLSessionTask, Int64> = uploading ? \.countOfBytesSent : \.countOfBytesReceived
        let token = task.observe(counter, options: [.new]) { task, change in
            let total = uploading ? task.countOfBytesExpectedToSend : task.countOfBytesExpectedToReceive
            if total > 0, total != progress.totalUnitCount { progress.totalUnitCount = total }
            if let bytes = change.newValue { progress.completedUnitCount = bytes }
        }
        observation.withLock { $0 = token }
    }

    func stopObserving() {
        let token = observation.withLock { stored in
            let current = stored
            stored = nil
            return current
        }
        token?.invalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        let scheme = directory.scheme?.lowercased()
        if let credential, challenge.previousFailureCount == 0, !space.isProxy(),
           [NSURLAuthenticationMethodHTTPBasic, NSURLAuthenticationMethodHTTPDigest].contains(space.authenticationMethod),
           space.host.lowercased() == directory.host?.lowercased(), space.protocol?.lowercased() == scheme,
           space.port == (directory.port ?? (scheme == "https" ? 443 : 80)) {
            completionHandler(.useCredential, credential)
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        // A redirect must never forward a backup or its credentials to another destination.
        completionHandler(nil)
    }
}

private final class WebDAVListing: NSObject, XMLParserDelegate {
    struct Resource {
        var href = ""
        var collection = false
        var size: Int64?
        var modified: String?
    }

    private var path: [String] = []
    private var text = ""
    private var current = Resource()
    private var properties = Resource()
    private var propertyOK = false
    private var hasProperties = false
    private var responseOK: Bool?
    private var isMultistatus = false
    private var result: [Resource] = []

    static func resources(in data: Data) throws -> [Resource] {
        let delegate = WebDAVListing()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.shouldResolveExternalEntities = false
        parser.delegate = delegate
        guard parser.parse(), delegate.isMultistatus else { throw FullBackupError.invalidResponse }
        return delegate.result
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let element = namespaceURI == "DAV:" ? elementName : ""
        path.append(element)
        text = ""
        if path == ["multistatus"] { isMultistatus = true }
        if path == ["multistatus", "response"] { current = Resource(); hasProperties = false; responseOK = nil }
        if path == ["multistatus", "response", "propstat"] { properties = Resource(); propertyOK = false }
        if path.suffix(3).elementsEqual(["prop", "resourcetype", "collection"]) { properties.collection = true }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch path {
        case ["multistatus", "response", "href"]: current.href = value
        case ["multistatus", "response", "status"]: responseOK = Self.ok(value)
        case ["multistatus", "response", "propstat", "status"]: propertyOK = Self.ok(value)
        case ["multistatus", "response", "propstat", "prop", "getcontentlength"]:
            if let size = Int64(value), size >= 0 { properties.size = size }
        case ["multistatus", "response", "propstat", "prop", "getlastmodified"]: properties.modified = value
        case ["multistatus", "response", "propstat"] where propertyOK:
            hasProperties = true
            current.collection = current.collection || properties.collection
            current.size = properties.size ?? current.size
            current.modified = properties.modified ?? current.modified
        case ["multistatus", "response"]:
            if (responseOK ?? hasProperties) && !current.href.isEmpty { result.append(current) }
        default: break
        }
        _ = path.popLast()
        text = ""
    }

    private static func ok(_ status: String) -> Bool {
        guard let code = status.split(separator: " ").dropFirst().first.flatMap({ Int($0) }) else { return false }
        return (200..<300).contains(code)
    }
}
