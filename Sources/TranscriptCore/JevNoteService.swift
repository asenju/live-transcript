import Foundation
import Security

public enum JevCheckError: Error {
    case key, rejected, unavailable
}

/// The public app stores only a random connection ID in preferences. Never
/// consult environment variables, other apps' logins or a shared key.
public actor JevNoteService {
    public static let shared = JevNoteService()
    public static let preference = PreferenceKey.sourceKey("jev.connection")
    private var revoked: Set<UUID> = []

    static func query(_ id: UUID) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "org.livetranscript.mac.jev",
         kSecAttrAccount as String: id.uuidString,
         kSecAttrSynchronizable as String: false]
    }

    static func valid(_ key: String) -> Bool {
        !key.isEmpty && key.utf8.count <= 2048 && key.utf8.allSatisfy { (33...126).contains($0) }
    }

    public func save(_ input: String) throws -> UUID {
        let key = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.valid(key) else { throw JevCheckError.key }
        let id = UUID()
        var item = Self.query(id)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        item[kSecAttrLabel as String] = "Live Transcript · Jev"
        item[kSecValueData as String] = Data(key.utf8)
        guard SecItemAdd(item as CFDictionary, nil) == errSecSuccess else { throw JevCheckError.key }
        return id
    }

    public func remove(_ id: UUID) throws {
        let status = SecItemDelete(Self.query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw JevCheckError.key }
        revoked.insert(id)
    }

    private func key(_ id: UUID) throws -> String {
        guard !revoked.contains(id) else { throw JevCheckError.key }
        var query = Self.query(id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let bytes = item as? Data, let key = String(data: bytes, encoding: .utf8),
              Self.valid(key) else { throw JevCheckError.key }
        return key
    }

    public func check(_ preview: JevNoteCheck, connection: UUID) async throws -> Int? {
        try Task.checkCancellation()
        let token = try key(connection)
        let session = JevRequest.session()
        defer { session.invalidateAndCancel() }
        return try await preview.answer { body in
            try Task.checkCancellation()
            guard !self.revoked.contains(connection) else { throw JevCheckError.key }
            return try await JevRequest.send(body, key: token, session: session)
        }
    }
}

/// Neither a redirect nor a service error can choose another destination.
final class JevRequest: NSObject, URLSessionTaskDelegate {
    static let endpoint = URL(string: "https://api.typesafe.ai/v1/systemone")!

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func session(_ config: URLSessionConfiguration = .ephemeral) -> URLSession {
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 6
        config.timeoutIntervalForResource = 9
        return URLSession(configuration: config, delegate: JevRequest(), delegateQueue: nil)
    }

    static func send(_ body: Data, key: String, session: URLSession) async throws -> Data {
        try Task.checkCancellation()
        guard JevNoteService.valid(key) else { throw JevCheckError.key }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.url == endpoint else { throw JevCheckError.unavailable }
        if [401, 403].contains(http.statusCode) { throw JevCheckError.rejected }
        guard http.statusCode == 200, data.count <= 65536 else { throw JevCheckError.unavailable }
        return data
    }
}
