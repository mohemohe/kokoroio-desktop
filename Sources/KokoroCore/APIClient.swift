import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum APIError: Error, LocalizedError, Equatable {
    case invalidServerURL
    case invalidIdentifier
    case invalidResponse
    case unauthorized
    case server(status: Int, message: String)
    case unsafeRedirect
    case invalidMessage

    public var errorDescription: String? {
        switch self {
        case .invalidServerURL: return "有効な HTTPS サーバー URL を入力してください。ローカルサーバーは HTTP も利用できます。"
        case .invalidIdentifier: return "チャンネルまたはメンバーシップの ID が無効です。"
        case .invalidResponse: return "サーバーからの応答を読み取れませんでした。"
        case .unauthorized: return "アクセストークンが無効です。設定から接続し直してください。"
        case let .server(status, message): return "\(message) (HTTP \(status))"
        case .unsafeRedirect: return "認証情報を保護するため、別の接続先へのリダイレクトを停止しました。"
        case .invalidMessage: return "メッセージには本文または画像が必要です。本文は 4,000 文字以内で入力してください。"
        }
    }
}

/// REST API authentication uses a header only. Redirects are constrained to the original origin.
public final class APIClient: @unchecked Sendable {
    public let baseURL: URL
    private let token: String
    private let session: URLSession

    public init(baseURL: URL, token: String, session: URLSession = .shared) {
        self.baseURL = baseURL
        self.token = token
        self.session = session
    }

    public static func validatedServerURL(_ value: String) throws -> URL {
        guard let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil,
              components.query == nil, components.fragment == nil,
              components.scheme == "https" || (components.scheme == "http" && ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)) else {
            throw APIError.invalidServerURL
        }
        return url
    }

    public func fetchProfile() async throws -> Profile {
        try await request(path: ["profiles", "me"])
    }

    public func fetchMemberships() async throws -> [Membership] {
        try await request(path: ["memberships"], query: [URLQueryItem(name: "archived", value: "false")])
    }

    public func fetchChannels() async throws -> [Channel] {
        try await fetchMemberships().map(\.populatedChannel)
    }

    /// The server returns newest first. `before` is an exclusive integer message ID.
    public func fetchMessages(channelID: String, before: Int? = nil, after: Int? = nil, limit: Int = 50) async throws -> [Message] {
        try validateID(channelID)
        var query = [URLQueryItem(name: "limit", value: String(min(max(limit, 1), 1000)))]
        if let before { query.append(URLQueryItem(name: "before_id", value: String(before))) }
        if let after { query.append(URLQueryItem(name: "after_id", value: String(after))) }
        return try await request(path: ["channels", channelID, "messages"], query: query)
    }

    /// Search messages within one channel. The search route uses the same message
    /// representation as the timeline endpoint.
    public func searchMessages(channelID: String, query: String) async throws -> [Message] {
        try validateID(channelID)
        return try await request(
            path: ["channels", channelID, "messages", "search"],
            query: [URLQueryItem(name: "query", value: query)]
        )
    }

    /// REST membership unread_count is not reset when its read cursor is updated.
    /// Count the actual messages beyond that cursor, paging backwards because the API
    /// returns IDs in descending order even when using an `after_id` lower bound.
    public func fetchUnreadCount(channelID: String, after messageID: Int, excludingProfileID: String) async throws -> Int {
        var before: Int?
        var count = 0
        while true {
            try Task.checkCancellation()
            let page = try await fetchMessages(channelID: channelID, before: before, after: messageID, limit: 1000)
            count += page.filter { $0.id > messageID && $0.profile.id != excludingProfileID }.count
            guard page.count == 1000, let minimum = page.map(\.id).min(), minimum > messageID,
                  before == nil || minimum < before! else { return count }
            before = minimum
        }
    }

    public func sendMessage(channelID: String, text: String, imageSignedIDs: [String] = [], idempotentKey: String = UUID().uuidString.lowercased()) async throws -> Message {
        try validateID(channelID)
        guard text.unicodeScalars.count <= 4000,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !imageSignedIDs.isEmpty else { throw APIError.invalidMessage }
        return try await request(path: ["channels", channelID, "messages"], method: "POST", body: [
            "message": text, "image_signed_ids": imageSignedIDs,
            "idempotent_key": idempotentKey.lowercased(), "expand_embed_contents": true
        ])
    }

    public func addReaction(messageID: Int, emoji: String) async throws -> Message {
        try await updateReaction(messageID: messageID, emoji: emoji, method: "PUT")
    }

    public func removeReaction(messageID: Int, emoji: String) async throws -> Message {
        try await updateReaction(messageID: messageID, emoji: emoji, method: "DELETE")
    }

    public func reactions(messageID: Int) async throws -> [MessageReaction] {
        guard messageID > 0 else { throw APIError.invalidIdentifier }
        return try await request(path: ["messages", String(messageID), "reactions"])
    }

    /// Uploads an image to the connected server. The signed ID is submitted separately from message text.
    public func uploadImage(data: Data, fileName: String, mimeType: String) async throws -> ImageUpload {
        // The server detects the image format from bytes, including generic binary uploads.
        let mimeParts = mimeType.split(separator: "/", omittingEmptySubsequences: false)
        let mimeTokenPunctuation = Set("!#$%&'*+-.^_`|~".utf8)
        guard !data.isEmpty, mimeParts.count == 2, mimeParts.allSatisfy({ part in
            !part.isEmpty && part.utf8.allSatisfy { byte in
                (0x30...0x39).contains(byte) || (0x41...0x5A).contains(byte) || (0x61...0x7A).contains(byte)
                    || mimeTokenPunctuation.contains(byte)
            }
        }) else { throw ImageUploadError.invalidImage }
        let boundary = "KokoroImage-\(UUID().uuidString)"
        let safeFileName = fileName.unicodeScalars.map { scalar in
            scalar.value < 0x20 || scalar.value == 0x7F || scalar == "\"" || scalar == "\\" ? "_" : String(scalar)
        }.joined()
        var body = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"\(safeFileName.isEmpty ? "image" : safeFileName)\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8)
        body.append(data)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        let upload: ImageUpload = try await request(path: ["image_uploads"], method: "POST", rawBody: body,
                                                   contentType: "multipart/form-data; boundary=\(boundary)", timeoutInterval: 120)
        guard !upload.signedID.isEmpty else { throw APIError.invalidResponse }
        return upload
    }

    /// The API updates the cursor but currently leaves unread_count unchanged; callers should
    /// maintain the acknowledged cursor when presenting badges from subsequent refreshes.
    @discardableResult
    public func markRead(membershipID: String, messageID: Int) async throws -> Membership {
        try validateID(membershipID)
        return try await request(path: ["memberships", membershipID], method: "PUT", body: ["latest_read_message_id": messageID])
    }

    private func validateID(_ id: String) throws {
        guard !id.isEmpty, id.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) }) else { throw APIError.invalidIdentifier }
    }

    private func updateReaction(messageID: Int, emoji: String, method: String) async throws -> Message {
        guard messageID > 0, !emoji.isEmpty,
              emoji.utf8.allSatisfy({ $0 != 0x2F && $0 > 0x20 && $0 != 0x7F }) else { throw APIError.invalidIdentifier }
        return try await request(path: ["messages", String(messageID), "reactions"], method: method,
                                 encodedPath: [Self.percentEncodedPathComponent(emoji)])
    }

    private static func percentEncodedPathComponent(_ value: String) -> String {
        let unreserved = Set("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~".utf8)
        let hexDigits: [Character] = Array("0123456789ABCDEF")
        var result = ""
        result.reserveCapacity(value.utf8.count)
        for byte in value.utf8 {
            if unreserved.contains(byte), let scalar = UnicodeScalar(UInt32(byte)) {
                result += String(scalar)
            } else {
                result.append("%")
                result.append(hexDigits[Int(byte >> 4)])
                result.append(hexDigits[Int(byte & 0x0F)])
            }
        }
        return result
    }

    private func request<T: Decodable>(path: [String], method: String = "GET", query: [URLQueryItem] = [], body: [String: Any]? = nil,
                                       rawBody: Data? = nil, contentType: String? = nil, timeoutInterval: TimeInterval = 30,
                                       encodedPath: [String] = []) async throws -> T {
        let validated = try Self.validatedServerURL(baseURL.absoluteString)
        var url = validated.appendingPathComponent("api").appendingPathComponent("v1")
        for component in path { url.appendPathComponent(component) }
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw APIError.invalidServerURL }
        if !encodedPath.isEmpty {
            components.percentEncodedPath = components.percentEncodedPath + "/" + encodedPath.joined(separator: "/")
        }
        components.queryItems = query.isEmpty ? nil : query
        guard let endpoint = components.url else { throw APIError.invalidServerURL }
        var request = URLRequest(url: endpoint)
        request.httpMethod = method
        request.timeoutInterval = timeoutInterval
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: "X-Access-Token")
        if let rawBody {
            request.setValue(contentType, forHTTPHeaderField: "Content-Type")
            request.httpBody = rawBody
        } else if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let redirectGuard = SameOriginRedirectGuard(origin: endpoint)
        let (data, response) = try await session.data(for: request, delegate: redirectGuard)
        guard let response = response as? HTTPURLResponse else { throw APIError.invalidResponse }
        if (300...399).contains(response.statusCode) { throw APIError.unsafeRedirect }
        if response.statusCode == 401 { throw APIError.unauthorized }
        guard (200...299).contains(response.statusCode) else {
            let envelope = try? JSONDecoder().decode(ErrorEnvelope.self, from: data)
            // Only the documented message is shown, never raw response bodies, URLs, or headers.
            let message = (envelope?.message ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode))
                .replacingOccurrences(of: token.isEmpty ? "\u{0}" : token, with: "[redacted]")
            throw APIError.server(status: response.statusCode, message: String(message.prefix(400)))
        }
        do { return try APIJSON.decoder().decode(T.self, from: data) }
        catch { throw APIError.invalidResponse }
    }

    private struct ErrorEnvelope: Decodable { let message: String }
}

final class SameOriginRedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let origin: URL
    init(origin: URL) { self.origin = origin }

    static func isSameOrigin(_ candidate: URL, as origin: URL) -> Bool {
        func effectivePort(_ url: URL) -> Int { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : 80) }
        return candidate.scheme?.lowercased() == origin.scheme?.lowercased()
            && candidate.host?.lowercased() == origin.host?.lowercased()
            && effectivePort(candidate) == effectivePort(origin)
            && candidate.user == nil && candidate.password == nil
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, Self.isSameOrigin(url, as: origin) else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}
