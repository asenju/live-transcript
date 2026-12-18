import CryptoKit
import Darwin
import Foundation

/// Reads only a selected local checkout. Never run Git, repository helpers,
/// filters or application code. HEAD identifies the base, not the working copy.
public enum GitHubAnswerSource {
    public enum Failure: Error, LocalizedError {
        case checkout, changed
        public var errorDescription: String? {
            switch self {
            case .checkout: return "Choose the root of a local Git checkout with a .git directory and a commit."
            case .changed: return "The checkout changed during the scan. Try again."
            }
        }
    }

    public struct Review: Sendable {
        public fileprivate(set) var drafts: [PersonalAnswerDraft] = []
        public fileprivate(set) var scanned = 0
        public fileprivate(set) var skipped = 0
        public fileprivate(set) var reachedLimit = false
    }

    private static let sourceExtensions: Set<String> = [
        "ts", "tsx", "js", "jsx", "mjs", "cjs", "swift", "py", "go", "java", "kt", "rs", "cs"
    ]
    private static let excluded: Set<String> = [
        "node_modules", "vendor", "test", "tests", "__tests__", "spec", "fixtures", "build",
        "tools", "scripts", "docs", "samples", "benchmarks", "mocks", "__mocks__", "testdata",
        "generated", "dist", "target", "examples", "demo", "coverage", "pods", "deriveddata", "venv"
    ]
    private static let sensitive = [
        "secret", "accesskey", "apikey", "authkey", "token", "password", "passwd", "privatekey",
        "credential", "bearer", "sessionid", "signingkey", "clientid", "accountid", "userid",
        "passcode", "recoverycode", "securitycode", "accesscode", "passphrase", "keymaterial"
    ]

    private static func safeName(_ name: String) -> Bool {
        let compact = name.lowercased().filter(\.isLetter)
        return !sensitive.contains(where: { compact.contains($0) })
    }

    @TaskLocal private static var mainSnapshot = false
    public static func readMain(_ directory: URL) throws -> Review {
        try $mainSnapshot.withValue(true) { try read(directory) }
    }
    public static func read(_ directory: URL) throws -> Review {
        // A clean snapshot can contain more tracked files than a development
        // checkout. Keep the existing working-copy limits unchanged.
        let fileLimit = mainSnapshot ? 1536 : 512
        let byteLimit = mainSnapshot ? 24 : 10
        let draftLimit = mainSnapshot ? 128 : 48
        let visitLimit = mainSnapshot ? 15000 : 5000
        guard directory.isFileURL else { throw Failure.checkout }
        let root = directory.standardizedFileURL
        // macOS aliases /var and /tmp. Allow aliases above the selected root
        // while refusing symlinks at the root and anywhere inside it.
        let folder = open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard folder >= 0 else { throw Failure.checkout }
        defer { close(folder) }
        guard let head = revision(in: folder), safeName(root.lastPathComponent),
              root.lastPathComponent.rangeOfCharacter(from: .controlCharacters) == nil else { throw Failure.checkout }

        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        var review = Review()
        let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                 options: [.skipsHiddenFiles, .skipsPackageDescendants]) { _, _ in
            review.skipped += 1
            return true
        }
        guard let walk else { throw Failure.checkout }
        var visited = 0, bytes = 0
        for case let file as URL in walk {
            try Task.checkCancellation()
            visited += 1
            guard visited <= visitLimit, review.scanned < fileLimit, bytes < byteLimit * 1024 * 1024, review.drafts.count < draftLimit else {
                review.reachedLimit = true
                break
            }
            let name = file.lastPathComponent.lowercased()
            guard let info = try? file.resourceValues(forKeys: keys) else {
                review.skipped += 1
                continue
            }
            guard info.isSymbolicLink == false, walk.level <= 12, !excluded.contains(name), safeName(name),
                  name.rangeOfCharacter(from: .controlCharacters) == nil else {
                if info.isDirectory == true && info.isSymbolicLink == false { walk.skipDescendants() }
                review.skipped += 1
                continue
            }
            guard info.isRegularFile == true, sourceExtensions.contains(file.pathExtension.lowercased()),
                  !name.contains(".min."), !name.contains(".test."), !name.contains(".spec."),
                  !name.hasSuffix("test.swift"), !name.hasSuffix("tests.swift"), !name.hasSuffix("_test.go"),
                  !name.hasPrefix("test_"), !name.contains("generated") else { continue }
            let path = file.pathComponents.suffix(walk.level).joined(separator: "/")
            guard path.utf8.count <= 1024,
                  let source = readFile(path, in: folder, limit: 256 * 1024) else {
                review.skipped += 1
                continue
            }
            review.scanned += 1
            bytes += source.text.utf8.count
            let facts = extract(source.text)
            if facts.isEmpty { continue }
            let digest = SHA256.hash(data: Data(source.text.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
            for fact in facts {
                if review.drafts.count == draftLimit { review.reachedLimit = true; break }
                let title = "\(root.lastPathComponent)/\(path)#L\(fact.line) · working copy · HEAD \(head) · file \(digest)"
                review.drafts.append(PersonalAnswerDraft(question: fact.question, answer: fact.answer,
                                                         excerpt: fact.excerpt, title: title, source: .github,
                                                         lines: [fact.line], date: source.modified, partial: true))
            }
        }
        guard head == revision(in: folder) else { throw Failure.changed }
        return review
    }

    private static func readFile(_ path: String, in root: Int32, limit: Int) -> (text: String, modified: Date)? {
        guard !path.hasPrefix("/"), !path.split(separator: "/").contains(".."), !path.utf8.contains(0) else { return nil }
        let fd = openat(root, path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1,
              info.st_size > 0, info.st_size <= limit else { return nil }
        var bytes = [UInt8](repeating: 0, count: Int(info.st_size) + 1)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress, $0.count) }
        guard count == info.st_size else { return nil }
        bytes.removeLast()
        guard !bytes.contains(0), let text = String(bytes: bytes, encoding: .utf8) else { return nil }
        return (text, Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec)))
    }

    private static func revision(in root: Int32) -> String? {
        guard let head = readFile(".git/HEAD", in: root, limit: 512)?.text.trimmingCharacters(in: .whitespacesAndNewlines)
        else { return nil }
        var revision = head
        if head.hasPrefix("ref: refs/heads/") {
            let ref = String(head.dropFirst(5))
            guard ref.range(of: #"^refs/heads/[A-Za-z0-9_./-]+$"#, options: .regularExpression) != nil,
                  !ref.contains("..") else { return nil }
            if let reference = readFile(".git/" + ref, in: root, limit: 128) {
                revision = reference.text.trimmingCharacters(in: .whitespacesAndNewlines)
            } else if let packed = readFile(".git/packed-refs", in: root, limit: 1024 * 1024) {
                revision = packed.text.split(separator: "\n").first(where: { $0.hasSuffix(" " + ref) })
                    .flatMap { $0.split(separator: " ").first }.map(String.init) ?? ""
            }
        }
        return revision.range(of: #"^(?:[0-9a-f]{40}|[0-9a-f]{64})$"#, options: .regularExpression) == nil ? nil : revision
    }

    private struct Fact {
        let question: String, answer: String, excerpt: String, line: Int
    }

    // Whole-line allowlist only. Exclude comments, URLs and arbitrary string
    // literals so free-form source text never doubles as a factual answer.
    private static let literal = try! NSRegularExpression(pattern:
        #"^\s*(?:(?:export|public|private|internal|static|final|const|let|readonly|int|bool|double)\s+)*([A-Za-z][A-Za-z0-9_]{2,72})\s*(?::\s*[A-Za-z0-9_]+\s*)?=\s*([0-9]{1,8}(?:\.[0-9]{1,5})?|true|false|True|False)\s*;?\s*$"#)
    private static let route = try! NSRegularExpression(pattern:
        #"^\s*(?:app|api|router|server)\.(get|post|put|delete|patch)\(\s*["'](/[A-Za-z0-9_/:{}.-]{1,100})["']\s*,\s*[a-zA-Z_][a-zA-Z0-9_.]*\s*\)\s*;?\s*$"#)

    private static let units: Set<String> = [
        "ms", "milliseconds", "seconds", "minutes", "hours", "days", "bytes", "kb", "mb", "gb"
    ]
    private static let topics: Set<String> = [
        "limit", "size", "timeout", "max", "maximum", "min", "minimum", "default", "interval", "delay",
        "retries", "attempts", "retry", "duration", "ttl", "retention", "enabled", "threshold"
    ]

    private static func extract(_ text: String) -> [Fact] {
        var results: [Fact] = []
        var blockEnd: String?
        for (index, line) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            // Avoid lifting examples from multiline comments, docstrings or templates.
            if let marker = blockEnd {
                if line.contains(marker) { blockEnd = nil }
                continue
            }
            if let start = ["/*", "\"\"\"", "'''", "`"].first(where: { line.contains($0) }),
               let range = line.range(of: start) {
                let end = start == "/*" ? "*/" : start
                if !line[range.upperBound...].contains(end) { blockEnd = end }
                continue
            }
            guard line.utf8.count <= 240, line.contains("=") || line.contains("/") else { continue }
            let raw = String(line)
            guard safeName(raw), !AnswerEvidence.unsafe(raw) else { continue }
            let value = raw as NSString
            func pair(_ pattern: NSRegularExpression) -> (String, String)? {
                guard let hit = pattern.firstMatch(in: raw, range: NSRange(location: 0, length: value.length)) else { return nil }
                return (value.substring(with: hit.range(at: 1)), value.substring(with: hit.range(at: 2)))
            }
            if let (name, number) = pair(literal) {
                var words = name.replacingOccurrences(of: "_", with: " ")
                    .replacingOccurrences(of: #"([a-z0-9])([A-Z])"#, with: "$1 $2", options: .regularExpression)
                    .lowercased().split(separator: " ").map(String.init)
                guard words.count >= 2, !topics.isDisjoint(with: words) else { continue }
                let unit = words.last.map { units.contains($0) } == true ? " " + words.removeLast() : ""
                guard !words.isEmpty else { continue }
                let subject = words.joined(separator: " ")
                results.append(Fact(question: "What is the \(subject)?",
                                    answer: "The local code sets the \(subject) to \(number)\(unit). Verify the deployed value.",
                                    excerpt: raw, line: index + 1))
            } else if let (method, path) = pair(route) {
                guard !path.contains(".."), !path.contains("//"), !path.contains("@"),
                      path.range(of: #"[A-Za-z0-9]{24,}|[0-9]{5,}"#, options: .regularExpression) == nil else { continue }
                results.append(Fact(question: "Which HTTP method does the \(path) endpoint use?",
                                    answer: "The local code declares \(method.uppercased()) \(path). Verify the deployed route.",
                                    excerpt: raw, line: index + 1))
            }
        }
        return results
    }
}
