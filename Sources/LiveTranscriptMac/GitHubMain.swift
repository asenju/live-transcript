import Foundation
import TranscriptCore

/// An optional source, explicitly selected by repository name. Never run Git in
/// a user's working tree or use a command, URL or helper from its config.
struct GitHubMain: Sendable {
    typealias Run = @Sendable ([String], URL, TimeInterval) throws -> String
    var run: Run = { try git($0, at: $1, timeout: $2) }

    static func background<T: Sendable>(_ work: @escaping @Sendable () throws -> T) async throws -> T {
        let task = Task.detached(priority: .utility) { try work() }
        return try await withTaskCancellationHandler(operation: { try await task.value }, onCancel: { task.cancel() })
    }

    enum Failure: Error { case invalid, unavailable, changed }

    static func source(_ name: String) -> URL? {
        guard name.range(of: #"\A[A-Za-z0-9][A-Za-z0-9-]{0,38}/[A-Za-z0-9_][A-Za-z0-9._-]{0,99}\z"#,
                         options: .regularExpression) != nil, !name.contains(".."), !name.hasSuffix(".git") else { return nil }
        return URL(string: "https://github.com/" + name)
    }

    // Called only on the cancellable background source worker. No prompts,
    // submodules, credential helpers, user Git filters or local hook templates.
    private static func git(_ arguments: [String], at root: URL, timeout: TimeInterval) throws -> String {
        try Task.checkCancellation()
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.currentDirectoryURL = root
        process.environment = [
            "PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(),
            "SSH_AUTH_SOCK": ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] ?? "",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CEILING_DIRECTORIES": root.deletingLastPathComponent().path,
            "GIT_ALLOW_PROTOCOL": "ssh", "GIT_TERMINAL_PROMPT": "0",
            "GIT_SSH_COMMAND": "/usr/bin/ssh -F /dev/null -l git -o BatchMode=yes -o UpdateHostKeys=no -o StrictHostKeyChecking=yes -o ConnectTimeout=10 -o ClearAllForwardings=yes"
        ]
        process.arguments = ["-c","core.hooksPath=/dev/null","-c","submodule.recurse=false","-c","core.autocrlf=false"] + arguments
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.standardOutput = output
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        try process.run()
        while process.isRunning {
            if Task.isCancelled || ProcessInfo.processInfo.systemUptime > deadline {
                process.terminate()
                process.waitUntilExit()
                try Task.checkCancellation()
                throw Failure.unavailable
            }
            Thread.sleep(forTimeInterval: 0.05)
        }
        guard process.terminationStatus == 0 else { throw Failure.unavailable }
        return String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func checkout<T>(_ url: URL, _ body: (URL, String) throws -> T) throws -> T {
        let slug = String(url.path.dropFirst())
        guard Self.source(slug) == url else { throw Failure.invalid }
        let remote = "ssh://github.com/" + slug + ".git"
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory:true)
        try fm.createDirectory(at:tmp,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:tmp) }
        return try body(tmp, remote)
    }

    func revision(_ url: URL) throws -> String {
        let ref = try checkout(url) { tmp, remote in
            try run(["ls-remote","--exit-code",remote,"refs/heads/main"], tmp, 20)
        }
        let fields = ref.split(separator:"\t")
        guard fields.count == 2, fields[1] == "refs/heads/main",
              fields[0].range(of: #"^[0-9a-f]{40}$"#,options:.regularExpression) != nil else { throw Failure.invalid }
        return String(fields[0])
    }

    static func key(_ url: URL, _ sha: String) -> String {
        "github-main-v2/" + url.path.dropFirst() + "/" + sha
    }

    func snapshot(_ url: URL, sha: String, now: Date) throws -> ConnectedAnswers.Document {
        try checkout(url) { tmp, remote in
            let slug = String(url.path.dropFirst())
            let key = Self.key(url, sha)
            // Keep the existing bounded parser and path/symlink checks. A fresh
            // snapshot is discarded after extraction, including its object store.
            let name = url.lastPathComponent
            _ = try run(["clone","--quiet","--template=","--depth=1","--no-tags","--single-branch","--branch","main","--",remote,name], tmp, 150)
            let root = tmp.appendingPathComponent(name, isDirectory:true)
            let revision = try run(["log","-1","--format=%H %ct","refs/heads/main"], root, 10)
                .split(separator:" ")
            guard revision.count == 2, revision[0] == sha, let seconds = TimeInterval(revision[1]),
                  try run(["rev-parse","HEAD"], root, 10) == sha else { throw Failure.changed }
            let scan = try GitHubAnswerSource.readMain(root)
            var drafts = scan.drafts
            for i in drafts.indices {
                drafts[i].title = drafts[i].title.replacingOccurrences(of:" · working copy · HEAD ",with:" · GitHub main · ")
                drafts[i].answer = drafts[i].answer.replacingOccurrences(of: "The local code ", with: "GitHub main ")
                drafts[i].date = Date(timeIntervalSince1970:seconds)
            }
            return ConnectedAnswers.Document(identifier:key,updated:now,source:.github,
                         title:slug + " · main" + (scan.reachedLimit ? " · scan limit reached" : ""),drafts:drafts)
        }
    }

    static func status(_ doc: ConnectedAnswers.Document, _ sha: String) -> String {
        "\(doc.title) · \(sha.prefix(10)) · \(doc.drafts.count) answers"
    }
}
