import Foundation
import XCTest
@testable import TranscriptCore

final class SourceReconciliationTests: XCTestCase {
    private let title = "Archive engineering sync"
    private let question = "How long do we keep audit logs?"
    private let old = "We keep audit logs for 30 days."

    private func meeting(_ question: String, _ answer: String, age: TimeInterval = 604800) -> ConnectedAnswers.Document {
        .transcript(id: UUID().uuidString, updated: Date(), date: Date().addingTimeInterval(-age),
                    source: .granolaConnected, title: title, domains: [], eventID: nil,
                    text: "System audio: \(question)\nMicrophone: \(answer)")
    }

    private func checkout(_ body: String) throws -> ConnectedAnswers.Document {
        let files = FileManager.default
        let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try files.createDirectory(at: root.appendingPathComponent(".git"), withIntermediateDirectories: true)
        defer { try? files.removeItem(at: root) }
        try String(repeating: "a", count: 40).write(to: root.appendingPathComponent(".git/HEAD"), atomically: true, encoding: .utf8)
        try body.write(to: root.appendingPathComponent("limits.ts"), atomically: true, encoding: .utf8)
        let scan = try GitHubAnswerSource.read(root)
        return .init(identifier: "code", updated: Date(), source: .github, title: "Archive", drafts: scan.drafts)
    }

    private func index(_ docs: [ConnectedAnswers.Document], current: String? = nil,
                       monitoring: Bool = false) -> PersonalAnswerIndex {
        var store = ConnectedAnswers()
        store.documents = docs
        return PersonalAnswerIndex(store.rows(for: UUID(), title: current ?? title, event: nil, project: nil),
                                   monitoringCode: monitoring)
    }

    func testFreshCodeWinsEvenWhenPastQuestionMatchesExactly() throws {
        let history = meeting(question, old)
        XCTAssertEqual(history.drafts.first?.answer, old)
        let code = try checkout("export const auditLogRetentionDays = 365;")
        let index = index([history, code])
        for ask in [question, "What is the audit log retention?", "How many days do you retain audit logs?",
                    "What’s the current audit log retention period?", "Do we still keep audit logs for 30 days?"] {
            let reply = try XCTUnwrap(index.reply(ask))
            XCTAssertEqual(reply.text, code.drafts.first?.answer)
            XCTAssertEqual(reply.saved.map { $0.draft.source }, [.github, .granolaConnected])
            XCTAssertTrue(reply.caveat?.contains(old) == true)
            XCTAssertTrue(reply.gaps.isEmpty)
        }
    }

    func testSpokenDurationsKeepTheSubjectAndScope() throws {
        let code = try checkout("const auditLogRetentionDays = 365;")
        let library = index([meeting(question, old), code], monitoring: true)
        for prompt in ["Are we still retaining audit logs for thirty days?",
                       "How long until audit logs expire?", "What’s the new retention period for audit logs?",
                       "Do you keep audit logs for ninety five days?", "How many weeks are audit logs kept?"] {
            let reply = try XCTUnwrap(library.reply(prompt))
            XCTAssertEqual(reply.text, code.drafts.first?.answer)
            XCTAssertTrue(reply.caveat?.contains(old) == true)
        }
        for prompt in ["Does Pro retain audit logs for ninety days?", "Do we still store API logs for thirty days?",
                       "Do we keep audit logs for thirty days after cancellation?", "When did audit logs expire?",
                       "How long before a session expires?", "Should we keep audit logs for sixty days?",
                       "Does our contract require us to retain audit logs for thirty days?"] {
            XCTAssertNil(library.reply(prompt)?.text)
        }
    }

    func testRemoteSettingsKeepUnitsAndLatestTranscriptRegardlessOfOrder() throws {
        let ask = "What is the request timeout?"
        var code = try checkout("const requestTimeoutSeconds = 45;")
        code.drafts[0].answer = "GitHub main sets the request timeout to 45 seconds. Verify the deployed value."
        let earlier = meeting(ask, "We tried 1200 milliseconds.", age: 36000)
        let latest = meeting("How long before a request times out?", "We allow 30 seconds.", age: 3600)
        let index = index([latest, earlier, code])
        let reply = try XCTUnwrap(index.reply("What’s the current request timeout?"))
        XCTAssertEqual(reply.text, code.drafts.first?.answer)
        XCTAssertTrue(reply.caveat?.contains("We allow 30 seconds.") == true)
        XCTAssertEqual(reply.saved.count, 3)
        XCTAssertTrue(reply.saved.contains { $0.draft.answer.contains("1200 milliseconds") })
        XCTAssertNil(index.reply("What is the production request timeout?")?.text)
    }

    func testMissingCodeDoesNotReviveAnOldClaimWhenMonitoring() throws {
        let prior = meeting(question, old)
        let unrelated = meeting("Who approves the permit?", "The clerk approves it.")
        let store = index([prior, unrelated], monitoring: true)
        let held = try XCTUnwrap(store.reply(question))
        XCTAssertNil(held.text)
        XCTAssertEqual(held.gaps, [question])
        XCTAssertTrue(held.saved.first?.draft.answer == old)
        XCTAssertEqual(store.reply("Who approves the permit?")?.text, "The clerk approves it.")
        XCTAssertEqual(index([prior]).reply(question)?.text, old)
    }

    func testOneSettingCannotAnswerPlanOrEnvironmentQuestions() throws {
        let history = meeting(question, old)
        let code = try checkout("const auditLogRetentionDays = 365;")
        let store = index([history, code], monitoring: true)
        for ask in ["How long does Pro keep audit logs?", "How long do we keep audit logs in production?",
                    "What is the audit log retention on Starter?", "Do we retain security logs for 30 days?",
                    "When did we change the audit log retention?", "Who changed the audit log retention?"] {
            XCTAssertNil(store.reply(ask)?.text)
        }
        let elsewhere = index([history, code], current: "Other project")
        let result = try XCTUnwrap(elsewhere.reply(question))
        XCTAssertEqual(result.saved.count, 1)
        XCTAssertEqual(result.text, code.drafts.first?.answer)
        XCTAssertNil(result.caveat)
    }

    func testConflictingCodeAndIncompleteHistoryRequireConfirmation() throws {
        let first = try checkout("const auditLogRetentionDays = 60;")
        let second = try checkout("const auditLogRetentionDays = 90;")
        var conversation = meeting(question, old)
        let ambiguous = try XCTUnwrap(index([first, second, conversation]).reply(question))
        XCTAssertNil(ambiguous.text)
        XCTAssertEqual(ambiguous.saved.count, 3)
        XCTAssertEqual(ambiguous.gaps, [question])
        conversation.drafts[0].partial = true
        XCTAssertNil(index([first, conversation]).reply(question)?.text)
    }

    func testMultiPartKeepsCodeButDeclinesToAssertDeployment() throws {
        let history = meeting(question, old)
        let code = try checkout("const auditLogRetentionDays = 180;")
        let store = index([history, code])
        let unknown = "Is that running in production?"
        let reply = try XCTUnwrap(store.reply(question + " " + unknown))
        XCTAssertEqual(reply.text, code.drafts.first?.answer)
        XCTAssertEqual(reply.gaps, [unknown])
        XCTAssertTrue(reply.caveat?.contains("deployed") == true)
        XCTAssertTrue(reply.caveat?.contains(old) == true)
    }

    func testNaturalCapacityQuestionCannotHideSetting() throws {
        let ask = "How large can an image be in megabytes?"
        let history = meeting(ask, "We allow 20 MB per image.")
        let code = try checkout("const maxImageSizeMB = 80;")
        let reply = try XCTUnwrap(index([history,code]).reply(ask))
        XCTAssertEqual(reply.text, code.drafts.first?.answer)
        XCTAssertEqual(reply.saved.count, 2)
        XCTAssertTrue(reply.caveat?.contains("20 MB") == true)
    }

    func testRouteChangeRetainsPreviousReplyAndDisabledMonitorCannotInventASetting() throws {
        let code = try checkout("app.post(\"/tickets\", createTicket);")
        let route = try XCTUnwrap(code.drafts.first)
        let history = meeting(route.question, "We use PUT for that route.")
        let reply = try XCTUnwrap(index([history, code], monitoring: true).reply(route.question))
        XCTAssertEqual(reply.text, route.answer)
        XCTAssertEqual(reply.saved.count, 2)
        XCTAssertTrue(reply.caveat?.contains("PUT") == true)
        XCTAssertNil(index([history], monitoring: true).reply(route.question)?.text)
    }

    func testNamedSettingBeatsAGenericPathMatch() throws {
        let specific = try checkout("const maxProjectNameSize = 32;")
        var general = try checkout("const maxNameSize = 90;")
        general.drafts[0].title = "project/limits.ts#L1"
        let matched = index([specific, general]).reply("What is the max project name size?")
        XCTAssertEqual(matched?.text, specific.drafts.first?.answer)
    }
}
