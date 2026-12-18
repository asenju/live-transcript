import Foundation
import Security
import SwiftUI
import TranscriptCore

/// This key belongs only to the optional import action. It never reads a helper's
/// credentials, another app's login or an environment variable.
private enum AstraKey {
    private static let service = (Bundle.main.bundleIdentifier ?? "LiveTranscriptMac") + ".astra-import"

    private static func query(_ id: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
         kSecAttrAccount as String: id, kSecAttrSynchronizable as String: false]
    }

    static func add(_ text: String) throws -> String {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, value.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw AstraServiceError.key
        }
        let id = UUID().uuidString
        var values = query(id)
        values[kSecValueData as String] = Data(value.utf8)
        values[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        values[kSecAttrLabel as String] = "Astra meeting import"
        guard SecItemAdd(values as CFDictionary, nil) == errSecSuccess else { throw AstraServiceError.key }
        return id
    }

    static func remove(_ id: String) throws {
        let status = SecItemDelete(query(id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AstraServiceError.key }
    }

    static func read(_ id: String) throws -> String {
        guard UUID(uuidString: id) != nil else { throw AstraServiceError.key }
        var values = query(id)
        values[kSecReturnData as String] = true
        values[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(values as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let value = String(data: data, encoding: .utf8), !value.isEmpty,
              value.utf8.allSatisfy({ (33...126).contains($0) }) else { throw AstraServiceError.key }
        return value
    }
}

private enum AstraServiceError: LocalizedError {
    case key, rejected(Int), transport

    var errorDescription: String? {
        switch self {
        case .key: return "Could not access your Astra key in Keychain. Check its permissions or save a new key."
        case .rejected(401), .rejected(403): return "OpenAI rejected the key or model access. Check your API project."
        case .rejected(let status): return "OpenAI declined the request (HTTP \(status)). No other model was used."
        case .transport: return "Could not confirm an OpenAI response. This request may have been billed."
        }
    }
}

private final class AstraTransport: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }

    static func send(_ preview: AstraImport, directory: URL, keyID: String) async throws -> [AstraSuggestion] {
        var request = URLRequest(url: AstraImport.destination)
        request.httpMethod = "POST"
        request.httpBody = preview.body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(try AstraKey.read(keyID))", forHTTPHeaderField: "Authorization")
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForResource = 90
        let session = URLSession(configuration: configuration, delegate: AstraTransport(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        try Task.checkCancellation()
        try preview.reserve(in: directory)
        await MainActor.run {
            let key = "privateAnswers.astraAttempts"
            let defaults = UserDefaults.standard
            defaults.set(defaults.integer(forKey: key) + 1, forKey: key)
        }
        let result: (Data, URLResponse)
        do {
            result = try await session.data(for: request)
        } catch {
            throw AstraServiceError.transport
        }
        guard let response = result.1 as? HTTPURLResponse else { throw AstraServiceError.transport }
        guard response.statusCode == 200 else { throw AstraServiceError.rejected(response.statusCode) }
        return try preview.suggestions(from: result.0)
    }
}

struct AstraReviewView: View {
    let text: String
    let directory: URL
    let onReview: ([AstraSuggestion]) -> Void

    @Environment(\.dismiss) private var dismiss
    @AppStorage("astra.import.keyID") private var keyID = ""
    @State private var key = ""
    @State private var first = 1
    @State private var last = 1
    @State private var preview: AstraImport?
    @State private var sending = false
    @State private var attempted = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Check replies with Astra").font(.title2.bold())
            Text("Your OpenAI API project pays for one request. Only the selected lines and instructions below leave this Mac. Your saved answers and audio stay here.")
            Text(AstraImport.destination.absoluteString).font(.system(.caption, design: .monospaced))
            HStack {
                Text("Lines")
                TextField("First", value: $first, format: .number.grouping(.never)).frame(width: 64)
                Text("through")
                TextField("Last", value: $last, format: .number.grouping(.never)).frame(width: 64)
                Text("of \(AstraImport.lines(text).count)").foregroundStyle(.secondary)
                Spacer()
                Text(AstraImport.model).font(.callout.weight(.medium))
            }
            .disabled(sending || attempted)
            ScrollView {
                Text(verbatim: preview?.preview ?? "Choose a shorter passage to preview the exact request.")
                    .font(.system(.caption, design: .monospaced)).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12)
            }
            .background(.quaternary, in: RoundedRectangle(cornerRadius: 8))
            if keyID.isEmpty {
                HStack {
                    SecureField("Your OpenAI API key", text: $key)
                    Button("Save in Keychain") {
                        defer { key = "" }
                        do {
                            keyID = try AstraKey.add(key)
                            refresh()
                        } catch { message = error.localizedDescription }
                    }.disabled(key.isEmpty)
                }
            } else {
                HStack {
                    Label("Your Astra key in Keychain", systemImage: "key")
                    Spacer()
                    Button("Remove key") {
                        do {
                            try AstraKey.remove(keyID)
                            keyID = ""
                            refresh()
                        } catch { message = error.localizedDescription }
                    }.disabled(sending)
                }
            }
            Text("Review the result before saving. A local fingerprint prevents a second request for the same import, even after a connection error.")
                .font(.caption).foregroundStyle(.secondary)
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            HStack {
                Button(attempted ? "Close" : "Cancel") { dismiss() }
                    .keyboardShortcut(.cancelAction).disabled(sending)
                Spacer()
                if sending { ProgressView().controlSize(.small) }
                Button("Send selected lines to OpenAI") {
                    guard !sending, !attempted, !keyID.isEmpty, let preview else { return }
                    sending = true
                    message = ""
                    Task {
                        defer { sending = false }
                        do {
                            let suggestions = try await AstraTransport.send(preview, directory: directory, keyID: keyID)
                            attempted = true
                            if suggestions.isEmpty {
                                message = "Astra found no matching replies. You can still select lines locally."
                            } else {
                                onReview(suggestions)
                                dismiss()
                            }
                        } catch {
                            attempted = preview.hasAttempt(in: directory)
                            message = error.localizedDescription
                        }
                    }
                }.buttonStyle(.borderedProminent)
                    .disabled(sending || attempted || keyID.isEmpty || preview == nil)
            }
        }
        .padding(24).frame(width: 610, height: 610)
        .interactiveDismissDisabled(sending)
        .onAppear {
            last = min(120, AstraImport.lines(text).count)
            refresh()
        }
        .onChange(of: first) { _, _ in refresh() }
        .onChange(of: last) { _, _ in refresh() }
        .onChange(of: text) { _, _ in refresh() }
        .onDisappear { key = "" }
    }

    private func refresh() {
        guard !sending else { return }
        do {
            let candidate = try AstraImport(text: text, firstLine: first, lastLine: last)
            preview = candidate
            attempted = candidate.hasAttempt(in: directory)
            message = attempted ? AstraError.alreadyAttempted.localizedDescription : ""
        } catch {
            preview = nil
            message = error.localizedDescription
        }
    }
}
