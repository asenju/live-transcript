import Foundation
import XCTest
@testable import TranscriptCore

final class LocalNoteSourceTests: XCTestCase {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testLinkedFileAnswersLocallyAndReloadsWithoutCopyingIntoPrep() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appendingPathComponent("Venue.md")
        let first = "## Prepared answers\n### When can vendors move in?\nFriday after inspection."
        try first.write(to: url, atomically: true, encoding: .utf8)
        let prep = MeetingPrep(sessionID: UUID())
        let store = LocalNoteLinks(directory: root.appendingPathComponent("links"))
        let source = try LocalNoteSource(reading: url)
        try store.save(url, for: prep.sessionID)
        let unrelated = try store.read(for: UUID())
        XCTAssertNil(unrelated)
        let index = LiveAnswerIndex(prep: prep, notes: "", library: source.answers)
        let match = try XCTUnwrap(index.match("When can vendors move in?"))
        XCTAssertTrue(match.isLibrary)
        XCTAssertEqual(match.source.text, "Friday after inspection.")
        XCTAssertEqual(match.source.line, 3)
        XCTAssertTrue(prep.documents.isEmpty)
        let encoded = try JSONEncoder().encode(prep)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains("Friday"))
        try first.replacingOccurrences(of: "Friday", with: "Monday").write(to: url, atomically: true, encoding: .utf8)
        let loaded = try XCTUnwrap(store.read(for: prep.sessionID))
        XCTAssertEqual(loaded.answers.first?.source.text, "Monday after inspection.")
        try store.remove(for: prep.sessionID)
        let detached = try store.read(for: prep.sessionID)
        XCTAssertNil(detached)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
    }

    func testFolderSkipsHiddenNestedLinkedAndOversizeFiles() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let directory = root.appendingPathComponent("notes")
        let nested = directory.appendingPathComponent("other")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        for name in ["usable.txt", ".secret.md", "other/hidden.md", "ignore.json"] {
            try "Doors open Friday.".write(to: directory.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let link = directory.appendingPathComponent("outside.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: nested.appendingPathComponent("hidden.md"))
        try String(repeating: "a", count: 200_001).write(to: directory.appendingPathComponent("big.md"), atomically: true, encoding: .utf8)
        let result = try LocalNoteSource(reading: directory)
        XCTAssertEqual(result.answers.map { $0.source.url.lastPathComponent }, ["usable.txt"])
        XCTAssertEqual(result.files, 1)
        XCTAssertTrue(result.limited)
        XCTAssertThrowsError(try LocalNoteSource(reading: link))
        XCTAssertThrowsError(try LocalNoteSource(reading: directory.appendingPathComponent("ignore.json")))
    }

    func testUnlinkedOrMissingSourceNeverFallsBackToAnotherMeeting() throws {
        let root = try folder()
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LocalNoteLinks(directory: root.appendingPathComponent("links"))
        let id = UUID()
        let file = root.appendingPathComponent("isolated.md")
        try "Access requires a pass.".write(to: file, atomically: true, encoding: .utf8)
        try store.save(file, for: id)
        try FileManager.default.removeItem(at: file)
        XCTAssertThrowsError(try store.read(for: id))
        try store.remove(for: id)
        let removed = try store.read(for: id)
        XCTAssertNil(removed)
    }
}
