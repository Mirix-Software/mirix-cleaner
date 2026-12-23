import Foundation

/// Names of old agent sessions, every agent writes them in its own way.
enum SessionChecks {
    static func run() {
        let mac = FixtureMac()
        let id = "0199aaaa-bbbb-7ccc-8ddd-eeeeeeeeeeee", other = "0199aaaa-bbbb-7ccc-8ddd-ffffffffffff"
        func lines(_ path: String, _ lines: String...) { mac.file(path, text: lines.joined(separator: "\n")) }

        // The person's own name wins over a newer one from the model.
        lines("~/.claude/projects/-shop/\(id).jsonl", #"{"type":"ai-title","aiTitle":"Cart bug"}"#, #"{"type":"custom-title","customTitle":"Cart"}"#, #"{"type":"ai-title","aiTitle":"Cart bug again"}"#)
        lines("~/.claude/projects/-shop/\(other).jsonl",
              #"{"type":"user","isMeta":true,"message":{"role":"user","content":"Be brief"}}"#,
              #"{"type":"user","message":{"role":"user","content":"<command-name>/init</command-name>"}}"#,
              #"{"type":"user","message":{"role":"user","content":[{"type":"tool_result","content":"ok"}]}}"#,
              #"{"type":"user","message":{"role":"user","content":[{"type":"image"},{"type":"text","text":"Fix the\n  price"}]}}"#,
              #"{"type":"user","message":{"role":"user","content":"And the tax"}}"#)
        lines("~/.claude/projects/-empty/\(id).jsonl", #"{"type":"user","cwd":"/Users/anna/garden","message":{"role":"user","content":"/clear"}}"#)
        lines("~/.claude/projects/-long/\(id).jsonl", #"{"type":"user","message":{"role":"user","content":"First question"}}"#,
              String(repeating: #"{"type":"assistant","text":"a"}"# + "\n", count: 40_000), #"{"type":"custom-title","customTitle":"A long talk"}"#)
        lines("~/elsewhere/\(id).jsonl", #"{"type":"custom-title","customTitle":"Behind a link"}"#)
        mac.link("~/.claude/projects/-link", to: "~/elsewhere")

        lines("~/.codex/sessions/2026/01/02/rollout-2026-01-02T03-04-05-\(id).jsonl", #"{"type":"event_msg","payload":{"type":"user_message","message":"Deploy it"}}"#)
        lines("~/.codex/session_index.jsonl", #"{"id":"\#(id)","thread_name":"Old name"}"#, #"{"id":"\#(id)","thread_name":"Deploy script"}"#)
        lines("~/.codex/sessions/2026/01/02/rollout-2026-01-02T03-04-05-\(other).jsonl", #"{"type":"session_meta","payload":{"cwd":"/Users/anna/shop"}}"#,
              ##"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"# AGENTS.md instructions for /shop"}]}}"##,
              #"{"type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"<environment_context>zsh</environment_context>"}]}}"#,
              #"{"type":"event_msg","payload":{"type":"user_message","message":"Add tests"}}"#)

        lines("~/.cursor/projects/shop/agent-transcripts/\(id)/\(id).jsonl",
              #"{"role":"user","message":{"content":[{"type":"text","text":"<timestamp>today</timestamp> <user_query>\nMake it blue\n</user_query>"}]}}"#)

        lines("~/.gemini/tmp/shop/chats/session-2026-01-02T03-04-0199aaaa.jsonl", #"{"sessionId":"a","projectHash":"b","kind":"main"}"#,
              #"{"id":"1","type":"user","content":[{"text":"Explain the code"}]}"#, #"{"$set":{"summary":"Code tour"}}"#)
        lines("~/.gemini/tmp/shop/chats/session-2025-01-02T03-04-0199bbbb.json", #"{"sessionId":"a","messages":[{"type":"info","content":"hi"},{"type":"user","content":"Old question"}]}"#)
        mac.file("~/.gemini/tmp/shop/memory/notes.md")
        lines("~/.gemini/tmp/shop/chats/session-2026-01-02T03-05-0199cccc.jsonl", #"{"sessionId":"a","projectHash":"b"}"#, #"{"$set":{"messages":[{"type":"user","content":"Inside a list"}]}}"#)
        lines("~/.gemini/tmp/garden/chats/session-2026-01-02T03-06-0199dddd.jsonl", #"{"sessionId":"a","projectHash":"b"}"#)
        lines("~/.gemini/tmp/garden/.project_root", "/Users/anna/Rose garden")
        lines("~/.claude/projects/-queue/\(id).jsonl", #"{"type":"user","message":{"role":"user","content":"<scheduled-task>a</scheduled-task>"}}"#,
              #"{"type":"last-prompt","lastPrompt":"Check the weather"}"#)

        lines("~/.qwen/projects/-shop/chats/\(id).jsonl", #"{"type":"user","message":{"role":"user","parts":[{"text":"Hello"}]}}"#,
              #"{"type":"system","subtype":"custom_title","systemPayload":{"customTitle":"Login page"}}"#)
        lines("~/.copilot/session-state/\(id)/workspace.yaml", "id: \(id)", "name: |-", "  Release notes", "cwd: /shop")
        lines("~/.copilot/session-state/\(other)/workspace.yaml", "id: \(other)")
        lines("~/.copilot/session-state/\(other)/events.jsonl", #"{"type":"user.message","data":{"content":"Write a poem"}}"#)
        lines("~/.kimi/sessions/0a1b/\(id)/state.json", #"{"custom_title":null}"#)
        lines("~/.kimi/sessions/0a1b/\(id)/wire.jsonl", #"{"timestamp":1,"message":{"type":"TurnBegin","payload":{"user_input":[{"type":"text","text":"Sort photos"}]}}}"#)
        lines("~/.kimi-code/sessions/shop_1/\(id)/state.json", #"{"title":"Trip plan"}"#)
        lines("~/.factory/sessions/-shop/\(id).jsonl", #"{"type":"session_start","title":"Invoice export"}"#)
        lines("~/.pi/agent/sessions/--shop--/2026_\(id).jsonl", #"{"type":"message","message":{"role":"user","content":[{"type":"text","text":"Rename"}]}}"#, #"{"type":"session_info","name":"Renaming"}"#)
        lines("~/.continue/sessions/\(id).json", #"{"title":"Regex help","history":[]}"#)
        lines("~/.continue/sessions/sessions.json", #"[{"title":"All of them"}]"#)

        let editors = "~/Library/Application Support"
        lines("\(editors)/Code/User/globalStorage/saoudrizwan.claude-dev/tasks/1700000000000/ui_messages.json", #"[{"type":"say","say":"task","text":"Form"}]"#)
        lines("\(editors)/Code/User/globalStorage/saoudrizwan.claude-dev/state/taskHistory.json", #"[{"id":"1700000000000","task":"Build a form"}]"#)
        lines("\(editors)/Cursor/User/globalStorage/rooveterinaryinc.roo-cline/tasks/\(id)/history_item.json", #"{"id":"\#(id)","task":"Refactor the API"}"#)
        lines("\(editors)/Cursor/User/globalStorage/rooveterinaryinc.roo-cline/tasks/_index.json", #"{"entries":[]}"#)
        lines("\(editors)/Windsurf/User/globalStorage/kilocode.kilo-code/tasks/\(id)/ui_messages.json", #"[{"type":"say","say":"text","text":"Speed up the search"}]"#)

        var titles = AISessionTitles()
        let found = AISessionStore.all.flatMap { store in store.sessions(in: mac.home).map { "\(store.label) · \(titles.title(of: $0) ?? "?")" } }
        let expected = [
            "Claude · Cart", "Claude · Fix the price", "Claude · untitled, garden", "Claude · A long talk", "Codex · Deploy script", "Codex · Add tests",
            "Claude · Check the weather", "Cursor · Make it blue", "Gemini · Code tour", "Gemini · Old question", "Gemini · Inside a list",
            "Gemini · untitled, Rose garden", "Qwen · Login page", "Copilot · Release notes", "Copilot · Write a poem",
            "Kimi · Sort photos", "Kimi · Trip plan", "Droid · Invoice export", "Pi · Renaming", "Continue · Regex help", "Cline · Build a form",
            "Roo Code · Refactor the API", "Kilo Code · Speed up the search"
        ]
        let missing = Set(expected).subtracting(found), extra = Set(found).subtracting(expected)
        for name in expected { check("session: \(name)", !missing.contains(name)) }
        check("session: nothing else", extra.isEmpty && found.count == expected.count, "\(extra) \(found.count)")

        let long = "~/.pi/agent/sessions/--shop--/long.jsonl"
        lines(long, #"{"type":"session_info","name":"\#(String(repeating: "word ", count: 60))"}"#)
        let title = titles.title(of: mac.path(long)) ?? ""
        check("session: a long name is cut", title.count <= 120 && title.hasSuffix("…"), title)
    }
}

extension CleanupChecks {
    /// The folder is called temporary, but chats, memory and plans of Gemini CLI are in it.
    static func geminiFolder() async {
        let mac = FixtureMac(home: home)
        let project = "~/.gemini/tmp/shop"
        let text = String(repeating: #"{"type":"user","content":"Explain the code"}"# + "\n", count: 5_000)
        for file in ["chats/session-2026-01-02T03-04-0199aaaa.jsonl", "logs/session.jsonl", "memory/notes.md", "checkpoints/a.json", "plans/plan.md", "logs.json"] {
            mac.file("\(project)/\(file)", text: text, daysAgo: 500)
        }
        // Another agent, because on a Mac where Gemini CLI is open its files are left alone.
        mac.file("~/.qwen/projects/-shop/chats/a.jsonl", text: #"{"type":"user","message":{"role":"user","parts":[{"text":"Hello"}]}}"# + "\n" + text, daysAgo: 500)
        mac.file("~/.qwen/tmp/shop/checkpoints/a.json", text: text, daysAgo: 500)
        mac.file("~/.qwen/projects/-shop/chats/new.jsonl", text: text, daysAgo: 400)
        let groups = await CleanService().scanAICleanup(olderThanDays: 30).groups
        let rows = groups.flatMap { group in group.entries.filter { $0.path.hasPrefix(home) }.map { "\(group.id) \($0.name) \($0.isSelected)" } }.sorted()
        check("agents: sessions are not a cache", rows.filter { !$0.contains("Gemini") } == ["ai_old_sessions Qwen · Hello false"]
            && Set(rows.filter { $0.contains("Gemini") }).isSubset(of: ["ai_caches Gemini CLI Logs · shop true", "ai_old_sessions Gemini · Explain the code false"]), "\(rows)")

        let targets = ["", "/memory", "/plans/plan.md", "/checkpoints", "/logs.json", "/chats"].map { (name: "a", path: mac.path(project + $0), sizeBytes: Int64(1)) }
            + [(name: "a", path: mac.path("~/.gemini/tmp"), sizeBytes: 1)]
        let result = await CleanService().cleanPaths(targets, moveToTrash: false) { _, _ in }
        check("agents: only single chats of Gemini can be removed", result.removedCount == 0 && exists(mac.path("\(project)/memory/notes.md")), "\(result)")
    }
}
