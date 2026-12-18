import Darwin
import Foundation
import Security

/// Optional desktop integration. Use only the signed-in connector's read methods.
/// No turn/start, model invocation, credential export, or saved thread.
final class GranolaConnector {
    enum Read: String {
        case account = "granola.get_account_info"
        case list = "granola.search_meetings"
        case transcript = "granola.get_meeting_transcript"
    }
    enum Failure: Error { case notInstalled, unavailable, access, accountChanged, response, timeout }
    private let process = Process()
    private let output = Pipe()
    private let input = Pipe()
    private var buffer = Data()
    private var serial = 0
    private var thread = ""
    private var dir: URL?
    private var lastRead = Date.distantPast

    // Only run an OpenAI-signed desktop binary. Never take a runner from a
    // checkout, a selected notes folder, the shell PATH or a saved preference.
    private static func desktopCLI() throws -> URL {
        let fm = FileManager.default
        let roots = [URL(fileURLWithPath: "/Applications", isDirectory: true),
                     fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications", isDirectory: true)]
        let paths = ["ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex",
                     "Codex.app/Contents/Resources/codex"]
        var requirement: SecRequirement?
        let rule = #"anchor apple generic and certificate leaf[subject.OU] = "2DC432GLL2" and identifier "codex""#
        let flags = SecCSFlags(rawValue: 0)
        guard SecRequirementCreateWithString(rule as CFString, flags, &requirement) == errSecSuccess,
              let requirement else { throw Failure.unavailable }
        for root in roots {
            for suffix in paths {
                let url = root.appendingPathComponent(suffix).resolvingSymlinksInPath()
                guard fm.isExecutableFile(atPath: url.path) else { continue }
                var code: SecStaticCode?
                if SecStaticCodeCreateWithPath(url as CFURL, flags, &code) == errSecSuccess,
                   let code, SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess {
                    return url
                }
            }
        }
        throw Failure.notInstalled
    }

    // Used sequentially by the refresh worker, never the main actor or audio callbacks.
    func start() throws {
        try Task.checkCancellation()
        let fm = FileManager.default
        let executable = try Self.desktopCLI()
        let temp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        dir = temp
        process.executableURL = executable
        process.arguments = ["app-server","--listen","stdio://","-c","features.apps=true","-c","features.hooks=false",
                             "-c","history.persistence=\"none\"","-c","analytics.enabled=false","-c","feedback.enabled=false",
                             "-c","project_doc_max_bytes=0","-c","model_provider=\"openai\"","-c","forced_login_method=\"chatgpt\""]
        process.environment = ["HOME": fm.homeDirectoryForCurrentUser.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                               "TMPDIR": temp.path, "LANG": "en_US.UTF-8"]
        process.currentDirectoryURL = temp
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        _ = try rpc("initialize", ["clientInfo": ["name":"live_transcript","title":"Live Transcript","version":"1.0"],
                                   "capabilities": ["experimentalApi": true]])
        try write(["method":"initialized","params":[:]])
        let result = try rpc("thread/start", ["ephemeral":true,"cwd":temp.path,"sandbox":"read-only",
                                              "approvalPolicy":"never","modelProvider":"openai"])
        guard let info = result["thread"] as? [String:Any], let id = info["id"] as? String, !id.isEmpty else {
            throw Failure.unavailable
        }
        thread = id
    }

    func close() {
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        if let dir {
            let child = process
            DispatchQueue.global(qos:.utility).asyncAfter(deadline:.now() + 1) {
                if child.isRunning { child.terminate() }
                if !child.isRunning { try? FileManager.default.removeItem(at: dir) }
            }
        }
    }

    func read(_ method: Read, _ params: [String:Any]) async throws -> String {
        let wait = 0.32 - Date().timeIntervalSince(lastRead)
        if wait > 0 { try await Task.sleep(for: .milliseconds(min(320,Int(wait * 1000)))) }
        lastRead = Date()
        let row = try rpc("mcpServer/tool/call", ["threadId":thread, "server":"codex_apps",
                                                   "tool":method.rawValue, "arguments":params])
        guard row["isError"] as? Bool != true, let blocks = row["content"] as? [[String:Any]], blocks.count == 1,
              blocks[0]["type"] as? String == "text", let text = blocks[0]["text"] as? String
        else { throw Failure.access }
        return text
    }

    private func write(_ msg: [String:Any]) throws {
        try Task.checkCancellation()
        guard process.isRunning else { throw Failure.unavailable }
        var data = try JSONSerialization.data(withJSONObject: msg)
        guard data.count < 32_768 else { throw Failure.response }
        data.append(10)
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    private func rpc(_ name: String, _ params: [String:Any]) throws -> [String:Any] {
        serial += 1
        try write(["method":name,"id":serial,"params":params])
        let deadline = ProcessInfo.processInfo.systemUptime + 35
        var fd = pollfd(fd: output.fileHandleForReading.fileDescriptor, events: Int16(POLLIN), revents: 0)
        while ProcessInfo.processInfo.systemUptime < deadline {
            try Task.checkCancellation()
            if let end = buffer.firstIndex(of: 10) {
                let line = buffer[..<end]
                buffer.removeSubrange(...end)
                if line.isEmpty { continue }
                guard let reply = try JSONSerialization.jsonObject(with: line) as? [String:Any] else { throw Failure.response }
                if reply["method"] != nil {
                    guard reply["id"] == nil else { throw Failure.access } // Never approve an interactive request.
                    continue
                }
                guard reply["id"] as? Int == serial, let result = reply["result"] as? [String:Any] else { throw Failure.access }
                return result
            }
            let count = Darwin.poll(&fd, 1, 100)
            if count == 0 || (count < 0 && errno == EINTR) { continue }
            guard count > 0, fd.revents & Int16(POLLIN) != 0 else { throw Failure.unavailable }
            let chunk = output.fileHandleForReading.availableData
            guard !chunk.isEmpty, buffer.count + chunk.count <= 4_194_304 else { throw Failure.response }
            buffer.append(chunk)
        }
        throw Failure.timeout
    }
}
