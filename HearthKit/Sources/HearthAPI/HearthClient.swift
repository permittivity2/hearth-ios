import Foundation

/// Hands the client its bearer token and refreshes it after a 401 (single flight lives in the provider).
public protocol AccessTokenProvider: Sendable {
    func accessToken() async throws -> String?
    /// A new token after `failed` was refused; nil when the app is signed out.
    func refreshAfter401(failed: String?) async -> String?
}

/// A fixed token, for tests and previews.
public struct StaticToken: AccessTokenProvider {
    public let token: String?
    public init(_ token: String?) { self.token = token }
    public func accessToken() async throws -> String? { token }
    public func refreshAfter401(failed: String?) async -> String? { nil }
}

public enum JSONCoding {
    public static var decoder: JSONDecoder {
        let d = JSONDecoder()
        d.keyDecodingStrategy = .convertFromSnakeCase
        return d
    }
    public static var encoder: JSONEncoder {
        let e = JSONEncoder()
        e.keyEncodingStrategy = .convertToSnakeCase
        e.outputFormatting = [.sortedKeys]
        return e
    }
}

/// What a download answered besides its bytes.
public struct DownloadInfo: Sendable, Hashable {
    public var fileName: String?
    public var contentType: String?
    public var length: Int64
    /// The bytes' SHA-256 as the suite counted them (`X-Hearth-Sha256`, mail-raw since hearthd 0.126.0), lower case.
    public var sha256: String? = nil
}

/// The HTTP half of the API: `Authorization: Bearer`, one retry after a refresh on 401, every refusal turned into
/// the API's sentence (`APIError`), a dropped connection into `APIError(status: 0)`.
public final class HearthClient: Sendable {
    public let suite: Suite
    let session: URLSession
    let tokens: AccessTokenProvider
    let userAgent: String

    public init(suite: Suite, tokens: AccessTokenProvider, session: URLSession = .shared, userAgent: String = "Hearth-iOS") {
        self.suite = suite
        self.tokens = tokens
        self.session = session
        self.userAgent = userAgent
    }

    // MARK: the core

    /// The current bearer token (a connection the client does not make itself: chat's WebSocket).
    public func bearerToken() async throws -> String? { try await tokens.accessToken() }

    /// A new bearer token after `failed` was refused (nil: signed out).
    public func refreshedToken(after failed: String?) async -> String? { await tokens.refreshAfter401(failed: failed) }

    /// Sends `request` with the bearer token; on 401 asks the provider for a new token once and sends it again.
    public func perform(_ request: URLRequest, bodyFile: URL? = nil) async throws -> (Data, HTTPURLResponse) {
        var req = request
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        if req.value(forHTTPHeaderField: "Accept") == nil { req.setValue("application/json", forHTTPHeaderField: "Accept") }
        let token = try await tokens.accessToken()
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        var (data, response) = try await transport(req, bodyFile: bodyFile)
        if response.statusCode == 401, let fresh = await tokens.refreshAfter401(failed: token) {
            req.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
            (data, response) = try await transport(req, bodyFile: bodyFile)
        }
        guard (200..<300).contains(response.statusCode) else {
            throw APIError.from(status: response.statusCode, body: data)
        }
        return (data, response)
    }

    private func transport(_ req: URLRequest, bodyFile: URL?) async throws -> (Data, HTTPURLResponse) {
        do {
            let (data, response): (Data, URLResponse)
            if let bodyFile {
                (data, response) = try await session.upload(for: req, fromFile: bodyFile)
            } else {
                (data, response) = try await session.data(for: req)
            }
            guard let http = response as? HTTPURLResponse else { throw APIError(status: 0, message: String(localized: "not an HTTP answer")) }
            return (data, http)
        } catch let e as APIError {
            throw e
        } catch is CancellationError {
            throw CancellationError()
        } catch let e as URLError where e.code == .cancelled {
            throw CancellationError()
        } catch {
            throw APIError.offline(error)
        }
    }

    public func request(_ method: String, _ path: String, query: [URLQueryItem] = []) -> URLRequest {
        var r = URLRequest(url: suite.api(path, query: query))
        r.httpMethod = method
        r.timeoutInterval = 60
        return r
    }

    // MARK: JSON

    public func get<T: Decodable>(_ path: String, query: [URLQueryItem] = [], as: T.Type = T.self) async throws -> T {
        let (data, _) = try await perform(request("GET", path, query: query))
        return try decode(T.self, data)
    }

    public func send<T: Decodable, B: Encodable>(_ method: String, _ path: String, query: [URLQueryItem] = [], body: B?, as: T.Type = T.self) async throws -> T {
        var r = request(method, path, query: query)
        if let body {
            r.httpBody = try JSONCoding.encoder.encode(body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, _) = try await perform(r)
        return try decode(T.self, data)
    }

    public func send<T: Decodable>(_ method: String, _ path: String, query: [URLQueryItem] = [], as: T.Type = T.self) async throws -> T {
        try await send(method, path, query: query, body: Optional<JSONValue>.none, as: T.self)
    }

    public func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        do {
            return try JSONCoding.decoder.decode(T.self, from: data.isEmpty ? Data("{}".utf8) : data)
        } catch {
            throw APIError(status: 200, message: String(localized: "the suite answered something the app does not understand (\(String(describing: T.self)))"))
        }
    }

    // MARK: bytes

    /// Downloads `path` into `destination` (replaced), naming what came back.
    public func download(_ path: String, query: [URLQueryItem], to destination: URL) async throws -> DownloadInfo {
        var req = request("GET", path, query: query)
        req.setValue("*/*", forHTTPHeaderField: "Accept")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let token = try await tokens.accessToken()
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        var (file, response) = try await downloadOnce(req)
        if response.statusCode == 401, let fresh = await tokens.refreshAfter401(failed: token) {
            req.setValue("Bearer \(fresh)", forHTTPHeaderField: "Authorization")
            (file, response) = try await downloadOnce(req)
        }
        guard (200..<300).contains(response.statusCode) else {
            let body = try? Data(contentsOf: file)
            throw APIError.from(status: response.statusCode, body: body)
        }
        let fm = FileManager.default
        try? fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? fm.removeItem(at: destination)
        try fm.moveItem(at: file, to: destination)
        let size = (try? fm.attributesOfItem(atPath: destination.path)[.size] as? Int64) ?? -1
        return DownloadInfo(
            fileName: Self.fileName(ofDisposition: response.value(forHTTPHeaderField: "Content-Disposition")),
            contentType: response.value(forHTTPHeaderField: "Content-Type"),
            length: size ?? -1,
            sha256: response.value(forHTTPHeaderField: "X-Hearth-Sha256")?.trimmingCharacters(in: .whitespaces).lowercased()
        )
    }

    private func downloadOnce(_ req: URLRequest) async throws -> (URL, HTTPURLResponse) {
        do {
            let (url, response) = try await session.download(for: req)
            guard let http = response as? HTTPURLResponse else { throw APIError(status: 0, message: String(localized: "not an HTTP answer")) }
            // the temporary file goes when this returns: keep it under a name of ours
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: kept)
            return (kept, http)
        } catch let e as APIError {
            throw e
        } catch {
            throw APIError.offline(error)
        }
    }

    /// Sends a multipart body built on disk (so a big file is never read into memory whole).
    public func sendMultipart<T: Decodable>(_ path: String, form: MultipartForm, as: T.Type = T.self) async throws -> T {
        let file = try form.writeToTemporaryFile()
        defer { try? FileManager.default.removeItem(at: file) }
        var r = request("POST", path)
        r.setValue("multipart/form-data; boundary=\(form.boundary)", forHTTPHeaderField: "Content-Type")
        r.timeoutInterval = 600
        let (data, _) = try await perform(r, bodyFile: file)
        return try decode(T.self, data)
    }

    /// The filename of a Content-Disposition header: `filename*=UTF-8''...` first, then `filename=`.
    public static func fileName(ofDisposition header: String?) -> String? {
        guard let header else { return nil }
        if let r = header.range(of: #"filename\*\s*=\s*(?:UTF-8|utf-8)''([^;]+)"#, options: .regularExpression) {
            let raw = header[r].split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false).last.map(String.init) ?? ""
            if let decoded = raw.trimmingCharacters(in: .whitespaces).removingPercentEncoding, !decoded.isEmpty { return decoded }
        }
        if let r = header.range(of: #"filename\s*=\s*"[^"]*""#, options: .regularExpression) {
            let part = header[r]
            if let q1 = part.firstIndex(of: "\"") {
                let s = part[part.index(after: q1)...].dropLast()
                if !s.isEmpty { return String(s) }
            }
        }
        if let r = header.range(of: #"filename\s*=\s*[^;]+"#, options: .regularExpression) {
            let s = header[r].split(separator: "=", maxSplits: 1).last.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            if !s.isEmpty { return s }
        }
        return nil
    }
}

/// A `multipart/form-data` body: text fields and file parts, written out to a file.
public struct MultipartForm: Sendable {
    public enum Part: Sendable {
        case field(name: String, value: String)
        case file(name: String, fileName: String, mimeType: String, url: URL)
        case data(name: String, fileName: String, mimeType: String, data: Data)
    }
    public let boundary: String
    public private(set) var parts: [Part] = []

    public init(boundary: String = "hearth-\(UUID().uuidString)") { self.boundary = boundary }

    public mutating func add(_ name: String, _ value: String) { parts.append(.field(name: name, value: value)) }
    public mutating func addFile(_ name: String, fileName: String, mimeType: String, url: URL) { parts.append(.file(name: name, fileName: fileName, mimeType: mimeType, url: url)) }
    public mutating func addData(_ name: String, fileName: String, mimeType: String, data: Data) { parts.append(.data(name: name, fileName: fileName, mimeType: mimeType, data: data)) }

    static func quote(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "\r", with: "").replacingOccurrences(of: "\n", with: "")
    }

    public func writeToTemporaryFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("multipart-\(UUID().uuidString)")
        FileManager.default.createFile(atPath: url.path, contents: nil)
        let out = try FileHandle(forWritingTo: url)
        defer { try? out.close() }
        func w(_ s: String) throws { try out.write(contentsOf: Data(s.utf8)) }
        for part in parts {
            try w("--\(boundary)\r\n")
            switch part {
            case .field(let name, let value):
                try w("Content-Disposition: form-data; name=\"\(Self.quote(name))\"\r\n\r\n\(value)\r\n")
            case .data(let name, let fileName, let mime, let data):
                try w("Content-Disposition: form-data; name=\"\(Self.quote(name))\"; filename=\"\(Self.quote(fileName))\"\r\nContent-Type: \(mime)\r\n\r\n")
                try out.write(contentsOf: data)
                try w("\r\n")
            case .file(let name, let fileName, let mime, let src):
                try w("Content-Disposition: form-data; name=\"\(Self.quote(name))\"; filename=\"\(Self.quote(fileName))\"\r\nContent-Type: \(mime)\r\n\r\n")
                let input = try FileHandle(forReadingFrom: src)
                defer { try? input.close() }
                while let chunk = try input.read(upToCount: 1 << 20), !chunk.isEmpty { try out.write(contentsOf: chunk) }
                try w("\r\n")
            }
        }
        try w("--\(boundary)--\r\n")
        return url
    }
}
