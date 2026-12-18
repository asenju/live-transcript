import Foundation
import Darwin

/// Read local reference notes only. Never follow aliases, scripts or external links.
public enum KnowledgeFolder {
    public struct Report: Sendable {
        public var files = 0, skipped = 0
        public var limited = false
        public var drafts = [PersonalAnswerDraft]()
    }
    public static func read(_ root: URL) throws -> Report {
        let dir = open(root.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_DIRECTORY)
        guard dir >= 0 else { throw CocoaError(.fileReadNoPermission) }
        defer { close(dir) }
        var result = Report()
        let keys: Set<URLResourceKey> = [.isRegularFileKey,.isSymbolicLinkKey,.isDirectoryKey,.contentModificationDateKey]
        let skip = Set(["node_modules","build","dist","vendor","private","secrets","credentials","trash","archive","assets"])
        var unreadable = 0
        guard let walk = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles,.skipsPackageDescendants], errorHandler: { _,_ in unreadable += 1; return true }) else {
            throw CocoaError(.fileReadNoPermission)
        }
        var bytes = 0, visited = 0
        for case let file as URL in walk {
            try Task.checkCancellation()
            visited += 1
            guard result.files < 2000, visited <= 6000, bytes < 16_000_000, result.drafts.count < 1000 else {
                result.limited = true; break
            }
            guard let attributes = try? file.resourceValues(forKeys: keys) else { result.skipped += 1; continue }
            let name = file.deletingPathExtension().lastPathComponent.lowercased()
            if attributes.isSymbolicLink != false || walk.level > 10 || skip.contains(name) {
                if attributes.isDirectory == true { walk.skipDescendants() }
                result.skipped += 1; continue
            }
            guard attributes.isRegularFile == true, ["md","markdown","txt"].contains(file.pathExtension.lowercased()) else { continue }
            let path = file.pathComponents.suffix(walk.level).joined(separator: "/")
            guard !path.split(separator: "/").contains(".."),
                  let text = contents(dir, path) else { result.skipped += 1; continue }
            result.files += 1
            bytes += text.utf8.count
            let drafts = extract(text, url: file, title: path, date: attributes.contentModificationDate)
            if result.drafts.count + drafts.count > 1000 { result.limited = true }
            result.drafts += drafts.prefix(1000 - result.drafts.count)
        }
        result.skipped += unreadable
        return result
    }

    static func contents(_ dir: Int32, _ path: String) -> String? {
        let fd = openat(dir, path, O_RDONLY | O_NOFOLLOW_ANY | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_size <= 200_000 else { return nil }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: false)
        guard let data = try? handle.read(upToCount: 200_001), data.count == st.st_size else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func extract(_ text: String, url: URL, title: String, date: Date?) -> [PersonalAnswerDraft] {
        var found = [PersonalAnswerDraft]()
        let lines = PersonalAnswerLibrary.sourceLines(text)
        if text.range(of: #"(?im)^\s*(?:Q|Question):\s"#, options: .regularExpression) != nil {
            found = PersonalAnswerLibrary.extract(text, title: title, source: .knowledge, date: date)
                .filter { !$0.isOpen && $0.excerpt.range(of: #"(?im)^\s*(?:A|Answer):\s"#, options: .regularExpression) != nil }
        }
        guard let document = try? PrepParser.parse(text, source: url) else { return found }
        var headings = Set<String>()
        for item in document.items where item.kind != .question && !item.needsInput {
            let path = item.heading.components(separatedBy: " / ")
            let heading = path.last ?? ""
            guard !heading.isEmpty, item.text.count <= 1200, !item.text.contains("://"),
                  !item.text.hasSuffix("?"), !item.text.contains("[["), !item.text.hasPrefix("Q:"),
                  !item.text.hasPrefix("A:"), !item.text.hasPrefix("#"), !item.text.hasPrefix("**") else { continue }
            let question: String
            if heading.hasSuffix("?") { question = heading }
            else {
                // A shared section label is never the subject of a definition.
                let label = heading.lowercased()
                let definition = ["definition", "description", "overview", "what it is"].contains(label)
                let topic = definition ? (path.dropLast().last ?? document.title) : heading
                let key = QuestionSpans.normalized(topic)
                let paragraph = QuestionSpans.normalized(String(item.text.prefix(160)))
                guard key.count >= 4, key.count < 100, !topic.contains("?"),
                      !["notes","summary","definition","contents","overview","sources","metadata","introduction",
                        "key points","my notes","examples","retrieval cues","quotes","section notes"].contains(key),
                      definition || paragraph.hasPrefix(key + " "),
                      item.text.count >= 30, item.text.hasSuffix("."),
                      item.text.range(of: #"(?i)\b(is|are|means|refers to|describes|allows)\b"#, options: .regularExpression) != nil
                else { continue }
                question = "What is \(topic)?"
            }
            guard headings.insert(question).inserted, item.line > 0, item.line <= lines.count else { continue }
            let range = item.line...min(lines.count, item.line + item.text.components(separatedBy: "\n").count - 1)
            let excerpt = range.map { lines[$0 - 1] }.joined(separator: "\n")
            found.append(PersonalAnswerDraft(question: question, answer: item.text, excerpt: excerpt,
                title: title, source: .knowledge, lines: Array(range), date: date))
        }
        return found
    }
}
