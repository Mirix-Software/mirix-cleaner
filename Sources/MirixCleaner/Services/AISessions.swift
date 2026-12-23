import Foundation

/// Where an agent keeps its sessions. Every match is one session, it can be removed without the others.
struct AISessionStore: Sendable {
    let tool: String
    /// Stands before the title.
    let label: String
    /// Relative to home. A star is any name that is not hidden, a slash at the end means folders only.
    let patterns: [String]
    var smallest: Int64 = 10_000

    /// Extensions of VS Code work in all of its forks.
    private static let editors = "Library/Application Support/*/User/globalStorage"

    static let all: [AISessionStore] = [
        AISessionStore(tool: "Claude Code", label: "Claude", patterns: [".claude/projects/*/*.jsonl"]),
        AISessionStore(tool: "Codex", label: "Codex", patterns: [
            ".codex/sessions/*/*/*/*.jsonl", ".codex/sessions/*/*/*/rollout-*", ".codex/sessions/*.jsonl"
        ], smallest: 20_000),
        AISessionStore(tool: "Cursor", label: "Cursor", patterns: [".cursor/projects/*/agent-transcripts/*"]),
        AISessionStore(tool: "Gemini CLI", label: "Gemini", patterns: [".gemini/tmp/*/chats/session-*"]),
        AISessionStore(tool: "Qwen Code", label: "Qwen", patterns: [".qwen/projects/*/chats/*.jsonl", ".qwen/tmp/*/chats/session-*"]),
        AISessionStore(tool: "GitHub Copilot CLI", label: "Copilot", patterns: [".copilot/session-state/*/", ".copilot/session-state/*.jsonl"]),
        AISessionStore(tool: "Kimi Code", label: "Kimi", patterns: [".kimi/sessions/*/*/", ".kimi-code/sessions/*/*/"]),
        AISessionStore(tool: "Factory Droid", label: "Droid", patterns: [".factory/sessions/*.jsonl", ".factory/sessions/*/*.jsonl"]),
        AISessionStore(tool: "Pi", label: "Pi", patterns: [".pi/agent/sessions/*/*.jsonl"]),
        AISessionStore(tool: "Continue", label: "Continue", patterns: [".continue/sessions/*-*.json"]),
        AISessionStore(tool: "Cline", label: "Cline", patterns: ["\(editors)/saoudrizwan.claude-dev/tasks/*/", ".cline/data/tasks/*/"], smallest: 20_000),
        AISessionStore(tool: "Roo Code", label: "Roo Code", patterns: ["\(editors)/rooveterinaryinc.roo-cline/tasks/*/"], smallest: 20_000),
        AISessionStore(tool: "Kilo Code", label: "Kilo Code", patterns: ["\(editors)/kilocode.kilo-code/tasks/*/"], smallest: 20_000)
    ]

    func sessions(in home: String) -> [String] {
        Array(Set(patterns.flatMap { Self.matches($0, in: home) })).sorted()
    }

    /// Links are never followed.
    private static func matches(_ pattern: String, in home: String) -> [String] {
        let parts = pattern.split(separator: "/").map(String.init)
        var found = [home]
        for (index, part) in parts.enumerated() {
            let isFolder = index < parts.count - 1 || pattern.hasSuffix("/")
            found = found.flatMap { folder -> [String] in
                guard part.contains("*") else { return ["\(folder)/\(part)"] }
                let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
                return names.filter { !$0.hasPrefix(".") && fnmatch(part, $0, 0) == 0 }.map { "\(folder)/\($0)" }
            }.filter { path in
                var info = stat()
                guard lstat(path, &info) == 0 else { return false }
                let kind = info.st_mode & S_IFMT
                return kind == S_IFDIR || (!isFolder && kind == S_IFREG)
            }
        }
        return found
    }
}

/// Names of sessions. Agents show the name that they gave to a session or the first question in it, so this does the same.
struct AISessionTitles {
    /// Some agents keep the names of all sessions in one file. Every such file is read once.
    private var lists: [String: [String: String]] = [:]

    mutating func title(of session: String) -> String? {
        let name = (session as NSString).lastPathComponent
        let folder = (session as NSString).deletingLastPathComponent
        var info = stat()
        let isFolder = lstat(session, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR

        if let sessions = session.range(of: "/.codex/sessions/") {
            let list = titles(inList: "\(session[..<sessions.lowerBound])/.codex/session_index.jsonl", id: "id", title: "thread_name")
            // rollout-2026-12-01T10-20-30-<id>.jsonl
            let id = String((name as NSString).deletingPathExtension.suffix(36))
            if let title = list[id] { return title }
        } else if (folder as NSString).lastPathComponent == "tasks" {
            let list = titles(inList: "\((folder as NSString).deletingLastPathComponent)/state/taskHistory.json", id: "id", title: "task")
            if let title = list[name] { return title }
        }

        let files = isFolder ? Self.files(in: session, named: name) : [session]
        var question: String?, lastQuestion: String?, project: String?
        for file in files {
            var best: (rank: Int, text: String)?
            for record in Self.records(in: file) {
                // The last name is the current one.
                if let found = Self.title(in: record), found.rank >= best?.rank ?? 0 { best = found }
                question = question ?? Self.question(in: record)
                lastQuestion = Self.ownWords(record["lastPrompt"] as? String) ?? lastQuestion
                project = project ?? Self.project(in: record)
            }
            if let best { return best.text }
        }
        if (folder as NSString).lastPathComponent == "chats" {
            let root = try? String(contentsOfFile: "\((folder as NSString).deletingLastPathComponent)/.project_root", encoding: .utf8)
            project = project ?? root.flatMap(Self.folderName)
        }
        return question ?? lastQuestion ?? project.map { "untitled, \($0)" }
    }

    // MARK: - Files

    /// The ones with a name come first.
    private static func files(in session: String, named name: String) -> [String] {
        let known = ["history_item.json", "state.json", "workspace.yaml", "ui_messages.json", "events.jsonl", "wire.jsonl", "agents/main/wire.jsonl", "\(name).jsonl"]
        let others = ((try? FileManager.default.contentsOfDirectory(atPath: session)) ?? []).filter { $0.hasSuffix(".jsonl") && !known.contains($0) }.sorted()
        return (known + others).map { "\(session)/\($0)" }.filter { access($0, R_OK) == 0 }
    }

    /// Names are at the start or at the end of a session, so the middle of a large file is not read.
    private static func records(in path: String) -> [[String: Any]] {
        guard let file = FileHandle(forReadingAtPath: path) else { return [] }
        defer { try? file.close() }
        let size = (try? file.seekToEnd()) ?? 0
        func read(from offset: UInt64, _ count: Int) -> Data {
            guard (try? file.seek(toOffset: offset)) != nil else { return Data() }
            return (try? file.read(upToCount: count)) ?? Data()
        }
        if path.hasSuffix(".yaml") {
            return [["yaml": String(decoding: read(from: 0, 65_536), as: UTF8.self)]]
        }
        if path.hasSuffix(".json") {
            guard size <= 16_000_000, let value = try? JSONSerialization.jsonObject(with: read(from: 0, Int(size))) else { return [] }
            guard let document = value as? [String: Any] else { return value as? [[String: Any]] ?? [] }
            return [document] + messages(in: document)
        }
        let start = read(from: 0, 262_144)
        let end = size > 262_144 ? read(from: max(262_144, size > 65_536 ? size - 65_536 : 0), 65_536) : Data()
        // Lines that are cut by the edges are not JSON, so they fall out.
        return [start, end].flatMap { $0.split(separator: UInt8(ascii: "\n")) }.compactMap {
            (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any]
        }.flatMap { [$0] + messages(in: $0) }
    }

    /// Gemini CLI keeps a list of messages in one record.
    private static func messages(in record: [String: Any]) -> [[String: Any]] {
        (record["$set"] as? [String: Any] ?? record)["messages"] as? [[String: Any]] ?? []
    }

    private mutating func titles(inList path: String, id: String, title: String) -> [String: String] {
        if let list = lists[path] { return list }
        var list: [String: String] = [:]
        let data = (try? Data(contentsOf: URL(fileURLWithPath: path))) ?? Data()
        let records = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]]
            ?? data.split(separator: UInt8(ascii: "\n")).compactMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] }
        for record in records {
            if let key = record[id] as? String, let text = Self.clean(record[title] as? String) { list[key] = text }
        }
        lists[path] = list
        return list
    }

    // MARK: - Records

    private static func title(in record: [String: Any]) -> (rank: Int, text: String)? {
        var rank = 1, value: Any?
        switch record["type"] as? String {
        case "custom-title":
            (rank, value) = (2, record["customTitle"])
        case "ai-title":
            value = record["aiTitle"]
        case "system" where record["subtype"] as? String == "custom_title":
            value = (record["systemPayload"] as? [String: Any])?["customTitle"]
        case "session_info":
            value = record["name"]
        case "session_start":
            value = record["title"]
        case nil:
            if let yaml = record["yaml"] as? String {
                value = yamlName(yaml)
            } else {
                // The only document of a session, or a line with its details.
                let details = record["$set"] as? [String: Any] ?? record
                value = ["custom_title", "customTitle", "title", "summary", "task"].lazy.compactMap { details[$0] as? String }.first
            }
        default:
            return nil
        }
        guard let text = clean(value as? String), !["untitled", "new session", "new chat"].contains(text.lowercased()) else { return nil }
        return (rank, text)
    }

    /// `name: Fix the login`, or a block after `name: |-`.
    private static func yamlName(_ yaml: String) -> String? {
        let lines = yaml.components(separatedBy: .newlines)
        guard let index = lines.firstIndex(where: { $0.hasPrefix("name:") }) else { return nil }
        let value = lines[index].dropFirst("name:".count).trimmingCharacters(in: .whitespaces)
        if value.hasPrefix("|") || value.hasPrefix(">") {
            return lines.dropFirst(index + 1).first.flatMap { $0.hasPrefix(" ") ? $0 : nil }
        }
        return value.trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }

    private static func question(in record: [String: Any]) -> String? {
        let body = ["message", "payload", "data"].lazy.compactMap { record[$0] as? [String: Any] }.first
        let kinds = [record["type"], record["role"], record["say"], body?["type"], body?["role"]].compactMap { $0 as? String }
        guard record["isMeta"] as? Bool != true,
              kinds.contains(where: ["user", "user_message", "user.message", "TurnBegin"].contains)
                || ["text", "task"].contains(record["say"] as? String ?? "") else { return nil }
        var text = plainText(body ?? record)
        if let start = text.range(of: "<user_query>"), let end = text.range(of: "</user_query>", range: start.upperBound..<text.endIndex) {
            text = String(text[start.upperBound..<end.lowerBound])
        }
        return ownWords(text)
    }

    /// Agents add rules, commands and notes in the name of the person, those do not name a session.
    private static func ownWords(_ text: String?) -> String? {
        guard let line = clean(text), !["<", "/", "# AGENTS.md", "Caveat:", "[Request interrupted"].contains(where: line.hasPrefix) else { return nil }
        return line
    }

    private static func plainText(_ value: Any?) -> String {
        switch value {
        case let text as String:
            return text
        case let parts as [Any]:
            // Results of tools and pictures are parts of a message too.
            return parts.filter { part in
                guard let type = (part as? [String: Any])?["type"] as? String else { return true }
                return type == "text" || type == "input_text"
            }.map(plainText).filter { !$0.isEmpty }.joined(separator: " ")
        case let part as [String: Any]:
            return ["text", "content", "parts", "message", "user_input", "payload"].lazy.compactMap { part[$0] }.first.map(plainText) ?? ""
        default:
            return ""
        }
    }

    private static func project(in record: [String: Any]) -> String? {
        let body = ["payload", "data"].lazy.compactMap { record[$0] as? [String: Any] }.first
        let folder = record["cwd"] ?? body?["cwd"] ?? (body?["context"] as? [String: Any])?["cwd"]
        return (folder as? String).flatMap(folderName)
    }

    private static func folderName(_ path: String) -> String? {
        clean((path.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).lastPathComponent)
    }

    /// One line without control characters, long questions are cut.
    private static func clean(_ text: String?) -> String? {
        let words = (text ?? "").prefix(600).split { $0.isWhitespace || $0.unicodeScalars.allSatisfy(CharacterSet.controlCharacters.contains) }
        let line = words.joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return line.count > 120 ? "\(line.prefix(119))…" : line
    }
}
