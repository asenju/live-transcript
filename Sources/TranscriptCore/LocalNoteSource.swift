import Foundation

/// Kept outside the meeting record. Paths, local excerpts and links must never
/// become part of a meeting export, a tracker prompt or a general search index.
public struct LocalNoteLinks: Sendable {
    private let directory: URL
    public init(directory: URL) { self.directory = directory }

    private func pointer(_ id: UUID) -> URL {
        directory.appendingPathComponent(id.uuidString).appendingPathExtension("path")
    }

    public func contains(_ id: UUID) -> Bool {
        FileManager.default.fileExists(atPath: pointer(id).path)
    }

    public func save(_ url: URL, for id: UUID) throws {
        guard url.isFileURL else { throw PrepError.missingLocalNote }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Follow edits made by atomic replacement at the chosen location.
        // Don't follow a moved file into another folder or the Trash.
        try Data(url.path.utf8).write(to: pointer(id), options: .atomic)
    }

    public func read(for id: UUID) throws -> LocalNoteSource? {
        guard contains(id) else { return nil }
        let path = try String(contentsOf: pointer(id), encoding: .utf8)
        guard path.hasPrefix("/") else { throw PrepError.missingLocalNote }
        return try LocalNoteSource(reading: URL(fileURLWithPath: path))
    }

    public func remove(for id: UUID) throws {
        if contains(id) { try FileManager.default.removeItem(at: pointer(id)) }
    }
}

/// The picker grants access only to the selected file or the visible text files
/// immediately inside the selected folder. Never recursively index a workspace.
public struct LocalNoteSource: Sendable {
    public let url: URL
    public let files: Int
    public let answers: [LibraryAnswer]
    public let limited: Bool

    public init(reading url: URL) throws {
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey,
                                         .isHiddenKey, .isPackageKey, .fileSizeKey]
        guard url.isFileURL else { throw PrepError.missingLocalNote }
        let info = try url.resourceValues(forKeys: keys)
        guard info.isSymbolicLink != true, info.isPackage != true else { throw PrepError.missingLocalNote }
        let candidates: [URL]
        if info.isDirectory == true {
            candidates = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]).filter(Self.supports).sorted { $0.lastPathComponent < $1.lastPathComponent }
        } else {
            guard Self.supports(url) else { throw PrepError.unsupportedLink }
            candidates = [url]
        }

        var count = 0, characters = 0, clipped = candidates.count > 6
        var entries: [LibraryAnswer] = []
        for file in candidates.prefix(6) {
            guard let metadata = try? file.resourceValues(forKeys: keys),
                  metadata.isRegularFile == true, metadata.isHidden != true, metadata.isSymbolicLink != true,
                  (metadata.fileSize ?? Int.max) <= 200_000,
                  let text = try? String(contentsOf: file, encoding: .utf8), !text.utf8.contains(0),
                  let document = try? PrepParser.parse(text, source: file) else { clipped = true; continue }
            let before = entries.count
            if document.omitted > 0 { clipped = true }
            for item in document.items where item.kind != .question && !item.needsInput {
                let heading = item.heading.lowercased()
                if ["private", "sensitive", "internal only"].contains(where: heading.contains) { continue }
                guard entries.count < 48, characters + item.text.count <= 32_000 else { clipped = true; continue }
                let title = item.heading.components(separatedBy: " / ").last ?? ""
                let note = MeetingNoteSource(id: "library-local-\(item.id)", title: document.title,
                                             heading: item.heading, text: item.text, url: file, line: item.line)
                entries.append(LibraryAnswer(questions: title.hasSuffix("?") ? [title] : [], source: note))
                characters += item.text.count
            }
            if entries.count > before { count += 1 } else { clipped = true }
        }
        guard !entries.isEmpty else { throw PrepError.empty }
        self.url = url
        files = count
        answers = entries
        limited = clipped
    }

    private static func supports(_ url: URL) -> Bool {
        ["md", "markdown", "txt"].contains(url.pathExtension.lowercased())
    }
}
