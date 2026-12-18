import AppKit
import SwiftUI
import TranscriptCore
import UniformTypeIdentifiers

/// Shown inside the personal library. Only review candidates leave this view.
struct AnswerSourcesView: View {
    @ObservedObject var model: TranscriptModel
    @State private var showSync = false
    let onImport: ([PersonalAnswerDraft]) -> Void
    let onDisconnect: () throws -> Void

    @State private var showGranola = false
    @State private var showCheckout = false
    @State private var confirmDisconnect = false
    @State private var scan: Task<Void, Never>?
    @State private var status = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Menu("Granola") {
                    Button("Manage sync…") { showSync = true }
                    Button("Import one meeting with a key…") { showGranola = true }
                }.fixedSize().disabled(scan != nil)
                Button("GitHub checkout…") { showCheckout = true }.disabled(scan != nil)
                if let scan {
                    ProgressView().controlSize(.small)
                    Button("Cancel") { scan.cancel() }
                } else {
                    Button("Disconnect Granola", role: .destructive) { confirmDisconnect = true }
                        .buttonStyle(.link)
                }
            }
            .controlSize(.small)
            .sheet(isPresented: $showSync) { ConnectedSourcesView(model: model) }
            .sheet(isPresented: $showGranola) {
                GranolaPicker { drafts, receipt in
                    status = receipt
                    if !drafts.isEmpty { onImport(drafts) }
                }.privateSheet()
            }
            .confirmationDialog("Stop Granola sync and remove imported answers?", isPresented: $confirmDisconnect) {
                Button("Disconnect and remove", role: .destructive) {
                    do {
                        try onDisconnect()
                        status = "Direct imports removed. You can delete pasted copies separately."
                    } catch {
                        status = "Couldn’t remove the connected answers. Please retry."
                    }
                }
            } message: {
                Text("This removes synced answers, direct imports and any saved sync key on this Mac. Pasted copies, the originals in Granola and your external connections stay intact.")
            }
            .fileImporter(isPresented: $showCheckout, allowedContentTypes: [.folder]) { result in
                if case let .success(directory) = result { reviewCheckout(directory) }
            }
            Text("GitHub reads local source files in one checkout. Verify the revision and deployed values before saving.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !status.isEmpty {
                Text(verbatim: status).font(.caption).fixedSize(horizontal: false, vertical: true)
            }
        }
        .onDisappear { scan?.cancel() }
    }

    private func reviewCheckout(_ directory: URL) {
        guard scan == nil else { return }
        status = "Reading local limits, defaults and HTTP routes…"
        scan = Task { @MainActor in
            defer { scan = nil }
            let worker = Task.detached(priority: .utility) {
                let scoped = directory.startAccessingSecurityScopedResource()
                defer { if scoped { directory.stopAccessingSecurityScopedResource() } }
                return try GitHubAnswerSource.read(directory)
            }
            do {
                let result = try await withTaskCancellationHandler {
                    try await worker.value
                } onCancel: { worker.cancel() }
                try Task.checkCancellation()
                status = "\(result.drafts.count) suggestions from \(result.scanned) source files. \(result.skipped) paths skipped."
                if result.reachedLimit { status += " Scan limit reached. Results are partial." }
                if !result.drafts.isEmpty { onImport(result.drafts) }
            } catch is CancellationError { status = "Scan canceled." }
            catch { status = error.localizedDescription }
        }
    }
}

private struct GranolaPicker: View {
    let review: ([PersonalAnswerDraft], String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var key = ""
    @State private var picker = GranolaImport.Picker()
    @State private var selection = ""
    @State private var listed = false
    @State private var status = ""
    @State private var request: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Choose a Granola meeting").font(.title2.bold())
            if listed {
                Picker("Meeting", selection: $selection) {
                    Text("Choose a meeting").tag("")
                    ForEach(picker.notes) { note in
                        Text(verbatim: note.label).tag(note.id)
                    }
                }
                .disabled(request != nil)
                if picker.hasMore {
                    Button("Load more meetings") { load(.list) }.disabled(request != nil)
                }
                Text("Review reads every available transcript page for this meeting only. The recording may still have gaps.")
            } else {
                Text("Use a dedicated personal API key from Granola’s Connect settings. Business or Enterprise and workspace transcript access are required.")
                SecureField("Personal API key for this import", text: $key)
                    .textFieldStyle(.roundedBorder)
                    .disabled(request != nil)
                Text("List meetings sends the key to public-api.granola.ai and reads meeting metadata. The key stays in memory only until this window closes. You can also paste an exchange without a key.")
            }
            if !status.isEmpty { Text(verbatim: status).foregroundStyle(.secondary) }
            HStack {
                if request != nil { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel") { close() }.keyboardShortcut(.cancelAction)
                if listed {
                    Button("Review answers") {
                        if let note = picker.notes.first(where: { $0.id == selection }) {
                            load(.transcript(note))
                        }
                    }
                    .disabled(selection.isEmpty || request != nil)
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button("List meetings") { load(.list) }
                        .disabled(key.isEmpty || request != nil)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .font(.callout)
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 490)
        .onDisappear { request?.cancel(); key = "" }
    }

    private func close() {
        request?.cancel()
        key = ""
        dismiss()
    }

    private enum Operation {
        case list
        case transcript(GranolaImport.Note)
    }

    private func load(_ operation: Operation) {
        guard request == nil else { return }
        status = ""
        request = Task { @MainActor in
            defer { request = nil }
            do {
                let session = try GranolaSession(key: key)
                defer { session.finish() }
                switch operation {
                case .list:
                    let data = try await session.read(picker.nextURL())
                    try Task.checkCancellation()
                    try picker.append(data)
                    listed = true
                    if picker.notes.isEmpty { status = "No meetings available on this page. Check the key’s note access." }
                case .transcript(let note):
                    var pages = GranolaImport.Transcript(note: note)
                    while pages.hasMore {
                        status = "Reading transcript page \(pages.pageNumber)…"
                        let data = try await session.read(pages.nextURL())
                        try Task.checkCancellation()
                        try pages.append(data)
                        if pages.hasMore { try await Task.sleep(for: .milliseconds(210)) }
                    }
                    let completed = pages
                    let drafts = try await Task.detached(priority: .utility) { try completed.suggestions() }.value
                    try Task.checkCancellation()
                    let receipt = "Read \(pages.pageNumber) Granola transcript pages. " +
                        (drafts.isEmpty ? "No pairs found. Paste a selected exchange." : "\(drafts.count) suggestions to review.")
                    key = ""
                    dismiss()
                    review(drafts, receipt)
                }
            } catch let failure as GranolaImport.Failure {
                status = failure.localizedDescription
            } catch {
                status = GranolaImport.Failure.transport.localizedDescription
            }
        }
    }
}

final class GranolaSession: NSObject, URLSessionTaskDelegate {
    private let key: String
    private let session: URLSession

    static func validated(_ key: String) throws -> String {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("grn_"), (5...1024).contains(trimmed.utf8.count),
              trimmed.utf8.allSatisfy({ (33...126).contains($0) }) else { throw GranolaImport.Failure.unauthorized }
        return trimmed
    }

    init(key: String) throws {
        self.key = try Self.validated(key)
        let config = URLSessionConfiguration.ephemeral
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.timeoutIntervalForRequest = 15
        config.timeoutIntervalForResource = 30
        self.session = URLSession(configuration: config)
    }

    func finish() { session.invalidateAndCancel() }

    func read(_ url: URL) async throws -> Data {
        guard url.scheme == "https", url.host == "public-api.granola.ai", url.port == nil,
              url.user == nil, url.password == nil else { throw GranolaImport.Failure.transport }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (bytes, response) = try await session.bytes(for: request, delegate: self)
        guard let http = response as? HTTPURLResponse else { throw GranolaImport.Failure.transport }
        try GranolaImport.Failure.check(status: http.statusCode)
        var data = Data()
        for try await byte in bytes {
            guard data.count < 2 * 1024 * 1024 else { throw GranolaImport.Failure.tooLarge }
            data.append(byte)
        }
        return data
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}
