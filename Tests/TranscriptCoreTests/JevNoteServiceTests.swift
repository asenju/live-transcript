import Foundation
import Security
import XCTest
@testable import TranscriptCore

// Intercept every request, including any unexpected host. Never use the
// network, a genuine API key, the current user's Keychain or a meeting file.
private final class TestNoteProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let authorized = request.url == JevRequest.endpoint &&
            request.httpMethod == "POST" &&
            request.value(forHTTPHeaderField: "Content-Type") == "application/json" &&
            request.value(forHTTPHeaderField: "Authorization") == "Bearer " + "fixture" &&
            request.value(forHTTPHeaderField: "Cookie") == nil
        let code = authorized ? 200 : 401
        let reply = HTTPURLResponse(url: request.url!, statusCode: code, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: reply, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("mock".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

final class JevNoteServiceTests: XCTestCase {
    func testConnectionIsRandomAndLocalToThisProfile() {
        let first = UUID(), second = UUID()
        let item = JevNoteService.query(first)
        XCTAssertEqual(item[kSecAttrAccount as String] as? String, first.uuidString)
        XCTAssertFalse(item[kSecAttrAccount as String] as? String == JevNoteService.query(second)[kSecAttrAccount as String] as? String)
        XCTAssertEqual(item[kSecAttrSynchronizable as String] as? Bool, false)
        XCTAssertNil(item[kSecValueData as String])
        XCTAssertTrue(JevNoteService.preference.hasPrefix(AppProfile.directoryName + "."))
        XCTAssertFalse(JevNoteService.valid(""))
        XCTAssertFalse(JevNoteService.valid("hello\r\nexample"))
    }

    func testTransportDisablesSharedStateAndRejectsBadCredentials() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TestNoteProtocol.self]
        let session = JevRequest.session(config)
        defer { session.invalidateAndCancel() }
        XCTAssertNil(session.configuration.urlCache)
        XCTAssertNil(session.configuration.httpCookieStorage)
        XCTAssertNil(session.configuration.urlCredentialStorage)
        let data = try await JevRequest.send(Data("{}".utf8), key: "fixture", session: session)
        XCTAssertEqual(data, Data("mock".utf8))
        do {
            _ = try await JevRequest.send(Data(), key: "denied", session: session)
            XCTAssertTrue(false)
        } catch JevCheckError.rejected {}
    }

    func testNoRedirectToAnotherOrigin() {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [TestNoteProtocol.self]
        let session = JevRequest.session(config)
        defer { session.invalidateAndCancel() }
        let task = session.dataTask(with: JevRequest.endpoint)
        let response = HTTPURLResponse(url: JevRequest.endpoint, statusCode: 307, httpVersion: nil, headerFields: nil)!
        let target = URLRequest(url: URL(string: "https://redirect.invalid/")!)
        var called = false
        JevRequest().urlSession(session, task: task, willPerformHTTPRedirection: response, newRequest: target) {
            called = true
            XCTAssertNil($0)
        }
        XCTAssertTrue(called)
        task.cancel()
    }
}
