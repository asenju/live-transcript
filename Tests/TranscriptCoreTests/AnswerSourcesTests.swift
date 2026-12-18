import XCTest
@testable import TranscriptCore

final class AnswerSourcesTests: XCTestCase {
    private static let meeting = #"{"notes":[{"id":"not_1234567890abcd","title":"Pilot","created_at":"2026-10-22T00:00:00Z"}],"hasMore":false,"cursor":null}"#

    private func selected() throws -> GranolaImport.Note {
        var picker = GranolaImport.Picker()
        try picker.append(Data(Self.meeting.utf8))
        return try XCTUnwrap(picker.notes.first)
    }

    func testOnlySelectedGranolaTranscriptFetchedAcrossAllPages() throws {
        var picker = GranolaImport.Picker()
        XCTAssertEqual(try picker.nextURL().absoluteString, "https://public-api.granola.ai/v1/notes?page_size=30")
        try picker.append(Data(#"{"notes":[],"hasMore":true,"cursor":"opaque+/="}"#.utf8))
        XCTAssertTrue(picker.hasMore)
        let listURL = try picker.nextURL()
        XCTAssertTrue(listURL.absoluteString.contains("%2B"))
        try picker.append(Data(Self.meeting.utf8))
        XCTAssertFalse(picker.hasMore)
        let note = try XCTUnwrap(picker.notes.first)
        var pages = GranolaImport.Transcript(note: note)
        XCTAssertEqual(try pages.nextURL().path, "/v1/notes/not_1234567890abcd/transcript")
        try pages.append(Data(#"{"transcript":[{"speaker":{"source":"speaker"},"text":"How long does the pilot take?","start_time":"2026-10-22T15:32:01.125Z"},{"speaker":{"source":"microphone"},"text":"Three weeks."}],"hasMore":true,"cursor":"https://redirect.invalid/&other=1"}"#.utf8))
        let url = try pages.nextURL()
        XCTAssertEqual(url.host, "public-api.granola.ai")
        XCTAssertEqual(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.count, 2)
        XCTAssertThrowsError(try pages.suggestions())
        try pages.append(Data(#"{"transcript":[],"hasMore":true,"cursor":"another"}"#.utf8))
        try pages.append(Data(#"{"transcript":[{"speaker":{"source":"speaker"},"text":"Wait."},{"speaker":{"source":"microphone"},"text":"Correction, six weeks after approval."}],"hasMore":false,"cursor":null}"#.utf8))
        XCTAssertFalse(pages.hasMore)
        XCTAssertEqual(pages.pageNumber, 3)
        let draft = try XCTUnwrap(pages.suggestions().first)
        XCTAssertEqual(draft.source, .granolaConnected)
        XCTAssertEqual(draft.answer, "six weeks after approval.")
        XCTAssertTrue(draft.connected)
        XCTAssertFalse(draft.partial)
        XCTAssertNil(draft.speaker)
        XCTAssertNotNil(draft.date)
        XCTAssertEqual(draft.lines, [1, 2, 4])
        XCTAssertTrue(draft.excerpt.contains("Three weeks."))
    }

    func testGranolaRejectsIncompletePagesMalformedMetadataAndDeniedAccess() throws {
        var picker = GranolaImport.Picker()
        XCTAssertThrowsError(try picker.append(Data(#"{"notes":[{"id":"../private"}],"hasMore":false}"#.utf8)))
        var pages = GranolaImport.Transcript(note: try selected())
        XCTAssertThrowsError(try pages.append(Data(#"{"transcript":null,"hasMore":false}"#.utf8)))
        XCTAssertThrowsError(try pages.append(Data(#"{"summary":"summary only","hasMore":false}"#.utf8)))
        XCTAssertThrowsError(try pages.append(Data(#"{"transcript":[],"hasMore":true}"#.utf8)))
        let repeated = Data(#"{"transcript":[],"hasMore":true,"cursor":"same"}"#.utf8)
        try pages.append(repeated)
        XCTAssertThrowsError(try pages.append(repeated))
        XCTAssertThrowsError(try pages.suggestions())
        for status in [301, 401, 403, 404, 413, 429, 500] {
            XCTAssertThrowsError(try GranolaImport.Failure.check(status: status))
        }
    }

    func testGitHubLimitsScopeAndKeepsLineEvidenceAndRevision() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        XCTAssertThrowsError(try GitHubAnswerSource.read(root))
        func write(_ file: String, _ text: String) throws {
            let path = root.appendingPathComponent(file)
            try files.createDirectory(at: path.deletingLastPathComponent(), withIntermediateDirectories: true)
            try text.write(to: path, atomically: true, encoding: .utf8)
        }
        let revision = String(repeating: "a", count: 40)
        try write(".git/HEAD", "ref: refs/heads/main\n")
        try write(".git/refs/heads/main", revision + "\n")
        let code = """
        // Do not trust examples
        export const DEFAULT_PAGE_SIZE = 50;
        const API_KEY_LIMIT = 24;
        const MAX_ROWS = compute();
        const MAX_COUNT = 123; // arbitrary text
        router.get("/projects", listProjects);
        app.get("/settings")
        /*
        const MAX_FILES = 500;
        */
        export const requestTimeoutMs = 750;
        """
        try write("src/routes.ts", code)
        try write("tools/bench.ts", code)
        try write("scripts/run.ts", code)
        try write("docs/settings.ts", code)
        try write("src/mocks/endpoint.ts", code)
        try write("tests/fake.ts", code)
        try write("node_modules/example.js", code)
        try write("src/credentials.ts", code)
        try write(".hidden.ts", code)
        try files.createSymbolicLink(at: root.appendingPathComponent("link.ts"),
                                     withDestinationURL: root.appendingPathComponent("src/routes.ts"))
        let first = try GitHubAnswerSource.read(root)
        XCTAssertEqual(first.drafts.count, 3)
        XCTAssertEqual(first.scanned, 1)
        let limit = try XCTUnwrap(first.drafts.first)
        XCTAssertEqual(limit.excerpt, "export const DEFAULT_PAGE_SIZE = 50;")
        XCTAssertEqual(limit.lines, [2])
        XCTAssertEqual(limit.source, .github)
        XCTAssertTrue(limit.title.contains("src/routes.ts#L2"))
        XCTAssertTrue(limit.title.contains(revision))
        XCTAssertNotNil(limit.date)
        XCTAssertTrue(first.drafts.contains { $0.answer.contains("GET /projects") })
        XCTAssertEqual(first.drafts.last?.question, "What is the request timeout?")
        XCTAssertTrue(first.drafts.last?.answer.contains("750 ms") == true)
        try write("src/routes.ts", code.replacingOccurrences(of: "50", with: "75"))
        let next = try XCTUnwrap(GitHubAnswerSource.read(root).drafts.first)
        XCTAssertFalse(next.title == limit.title)
        XCTAssertTrue(next.answer.contains("75"))
        try write(".git/HEAD", "ref: refs/heads/../../outside\n")
        XCTAssertThrowsError(try GitHubAnswerSource.read(root))
    }
}
