import Foundation

/// Which tool a session belongs to.
nonisolated enum Tool: String, Sendable {
    case claudeCode = "Claude Code"
    case codex = "Codex"
}

/// One session as read from its local log. Read-only: the app never writes to these files.
nonisolated struct SessionInfo: Sendable, Identifiable, Equatable {
    let id: String            // file path (unique across tools)
    let tool: Tool
    let shortID: String       // first 8 chars of the session id, for display/debug
    let project: String       // basename of the working directory
    let lastPrompt: Date      // when the user last sent a prompt here
    let tokens: Int?          // context size after the latest reply; nil until the first reply
}

/// Parsed state of one log file, updated incrementally as the file grows.
nonisolated struct FileState {
    var offset: UInt64 = 0
    var size: UInt64 = 0
    var tool: Tool
    var shortID: String
    var project = "?"
    var lastPrompt: Date?
    var tokens: Int?
    var isSubagent = false
}

/// Scans `~/.claude/projects/*/*.jsonl` and `~/.codex/sessions/**/rollout-*.jsonl`.
/// Rules follow `scripts/e1_watch.py` (v2), which matched `/context` within 0.1%; `scripts/check.sh` tests them.
actor SessionScanner {
    private var files: [String: FileState] = [:]
    private let home = FileManager.default.homeDirectoryForCurrentUser.path
    /// Files untouched for longer than this are not read at all (a prompt inside the window implies a write inside it).
    private let fileWindow: TimeInterval = 12 * 3600
    /// On first sight of a big file, only its tail is read; if that tail holds no prompt, a longer one.
    private let initialTailBytes: UInt64 = 4_000_000
    private let fallbackTailBytes: UInt64 = 48_000_000

    func scan() -> [SessionInfo] {
        let now = Date()
        var seen = Set<String>()
        for (path, tool) in candidateFiles(now: now) {
            seen.insert(path)
            update(path: path, tool: tool)
        }
        files = files.filter { seen.contains($0.key) }
        return files.compactMap { path, st in
            guard !st.isSubagent, let lp = st.lastPrompt else { return nil }
            return SessionInfo(id: path, tool: st.tool, shortID: st.shortID, project: st.project,
                               lastPrompt: lp, tokens: st.tokens)
        }
        .sorted { $0.lastPrompt > $1.lastPrompt }
    }

    // MARK: - Finding files

    private func candidateFiles(now: Date) -> [(String, Tool)] {
        let fm = FileManager.default
        var out: [(String, Tool)] = []
        func fresh(_ p: String) -> Bool {
            guard let m = (try? fm.attributesOfItem(atPath: p))?[.modificationDate] as? Date else { return false }
            return now.timeIntervalSince(m) < fileWindow
        }
        // Claude Code: top-level session files only (subagent logs live in subfolders).
        let claudeRoot = home + "/.claude/projects"
        for dir in (try? fm.contentsOfDirectory(atPath: claudeRoot)) ?? [] {
            let d = claudeRoot + "/" + dir
            for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where f.hasSuffix(".jsonl") {
                let p = d + "/" + f
                if fresh(p) { out.append((p, .claudeCode)) }
            }
        }
        // Codex: sessions/YYYY/MM/DD/rollout-*.jsonl. Only today's and yesterday's folders (local date).
        let cal = Calendar.current
        for back in 0...1 {
            guard let day = cal.date(byAdding: .day, value: -back, to: now) else { continue }
            let c = cal.dateComponents([.year, .month, .day], from: day)
            let d = String(format: "%@/.codex/sessions/%04d/%02d/%02d", home, c.year!, c.month!, c.day!)
            for f in (try? fm.contentsOfDirectory(atPath: d)) ?? [] where f.hasPrefix("rollout-") && f.hasSuffix(".jsonl") {
                let p = d + "/" + f
                if fresh(p) { out.append((p, .codex)) }
            }
        }
        return out
    }

    // MARK: - Incremental parsing

    private func update(path: String, tool: Tool) {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? UInt64 else { return }
        if let old = files[path] {
            if size == old.size { return }
            if size > old.size { files[path] = Self.read(path: path, tool: tool, state: old, from: old.offset, size: size); return }
        }
        // New (or replaced) file: read a tail; widen it once if no prompt was found.
        let fresh = Self.newState(path: path, tool: tool)
        var st = Self.read(path: path, tool: tool, state: fresh, from: size > initialTailBytes ? size - initialTailBytes : 0, size: size, header: true)
        if st.lastPrompt == nil, size > initialTailBytes {
            st = Self.read(path: path, tool: tool, state: fresh, from: size > fallbackTailBytes ? size - fallbackTailBytes : 0, size: size, header: true)
        }
        files[path] = st
    }

    /// Parses complete lines from `from` to the end. When `from` is inside the file and this is a first read,
    /// the first (partial) line is dropped.
    private static func read(path: String, tool: Tool, state: FileState, from: UInt64, size: UInt64, header: Bool = false) -> FileState {
        var st = state
        st.offset = from

        guard let fh = FileHandle(forReadingAtPath: path) else { return st }
        defer { try? fh.close() }
        if header && tool == .codex { readCodexHeader(fh, into: &st) }
        try? fh.seek(toOffset: from)
        guard let data = try? fh.readToEnd(), let lastNL = data.lastIndex(of: 0x0A) else { return st }
        // Only consume complete lines; a half-written last line is read next time.
        let chunk = data[data.startIndex...lastNL]
        var lines = chunk.split(separator: 0x0A, omittingEmptySubsequences: true)
        if header && from > 0, !lines.isEmpty { lines.removeFirst() }
        for line in lines {
            switch tool {
            case .claudeCode: parseClaude(line, into: &st)
            case .codex: parseCodex(line, into: &st)
            }
        }
        st.offset = from + UInt64(chunk.count)
        st.size = st.offset
        return st
    }

    private static func newState(path: String, tool: Tool) -> FileState {
        let name = (path as NSString).lastPathComponent
        let short: String
        switch tool {
        case .claudeCode: short = String(name.prefix(8))
        case .codex: short = String(name.dropLast(6).suffix(8))   // ...-<uuid>.jsonl → last 8 of uuid
        }
        return FileState(tool: tool, shortID: short)
    }

    /// Codex `session_meta` sits on the first line; it carries the cwd and marks subagent sessions.
    private static func readCodexHeader(_ fh: FileHandle, into st: inout FileState) {
        try? fh.seek(toOffset: 0)
        guard let head = try? fh.read(upToCount: 2_000_000),
              let nl = head.firstIndex(of: 0x0A) else { return }
        parseCodex(head[head.startIndex..<nl], into: &st)
    }

    private static func json(_ line: Data.SubSequence) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
    }

    private static func contains(_ line: Data.SubSequence, _ needle: Data) -> Bool {
        line.firstRange(of: needle) != nil
    }

    private static let kUser = Data(#""type":"user""#.utf8)
    private static let kAssistant = Data(#""type":"assistant""#.utf8)
    private static let kOrigin = Data(#""origin":"#.utf8)
    private static let kHuman = Data(#""human""#.utf8)
    private static let kToolUseID = Data(#""tool_use_id""#.utf8)
    private static let kTaskStarted = Data("task_started".utf8)
    private static let kTokenCount = Data("token_count".utf8)
    private static let kSessionMeta = Data("session_meta".utf8)
    private static let kTurnContext = Data("turn_context".utf8)

    /// Claude Code rules (prompt rule v2):
    /// - prompt = `type:"user"`, not isMeta / isSidechain / isCompactSummary, and `origin.kind == "human"`;
    ///   records without `origin` fall back to string content not starting with `<`.
    /// - tokens = input + cache_read + cache_creation of the latest non-synthetic, non-sidechain assistant usage.
    static func parseClaude(_ line: Data.SubSequence, into st: inout FileState) {
        let isUser = contains(line, kUser), isAssistant = contains(line, kAssistant)
        guard isUser || isAssistant else { return }
        // Cheap pre-filter for user records (most are large tool results): a prompt either has
        // origin.kind "human", or (older records, no origin) is not a tool result.
        if isUser && !isAssistant {
            if contains(line, kOrigin) { if !contains(line, kHuman) { return } }
            else if contains(line, kToolUseID) { return }
        }
        guard let d = json(line) else { return }
        if (d["isSidechain"] as? Bool) == true { return }
        guard let tsString = d["timestamp"] as? String else { return }
        if let cwd = d["cwd"] as? String, !cwd.isEmpty { st.project = basename(cwd) }
        let type = d["type"] as? String
        if type == "user", (d["isMeta"] as? Bool) != true, (d["isCompactSummary"] as? Bool) != true {
            var isPrompt = false
            if let origin = d["origin"] {
                isPrompt = ((origin as? [String: Any])?["kind"] as? String) == "human"
            } else if let c = (d["message"] as? [String: Any])?["content"] as? String {
                let t = c.trimmingCharacters(in: .whitespacesAndNewlines)
                isPrompt = !t.isEmpty && !t.hasPrefix("<")
            }
            if isPrompt, let ts = parseDate(tsString) { st.lastPrompt = ts }
        } else if type == "assistant", let m = d["message"] as? [String: Any],
                  let u = m["usage"] as? [String: Any], (m["model"] as? String) != "<synthetic>" {
            st.tokens = int(u["input_tokens"]) + int(u["cache_read_input_tokens"]) + int(u["cache_creation_input_tokens"])
        }
    }

    /// Codex rules: prompt = `event_msg` with `payload.type == "task_started"`;
    /// tokens = `token_count.info.last_token_usage.input_tokens`; subagent sessions are skipped.
    static func parseCodex(_ line: Data.SubSequence, into st: inout FileState) {
        guard contains(line, kTaskStarted) || contains(line, kTokenCount)
                || contains(line, kSessionMeta) || contains(line, kTurnContext),
              let d = json(line) else { return }
        let type = d["type"] as? String
        let p = d["payload"] as? [String: Any] ?? [:]
        switch type {
        case "session_meta":
            if let cwd = p["cwd"] as? String { st.project = basename(cwd) }
            if let src = p["source"] as? [String: Any], src["subagent"] != nil { st.isSubagent = true }
        case "turn_context":
            if let cwd = p["cwd"] as? String { st.project = basename(cwd) }
        case "event_msg":
            if p["type"] as? String == "task_started", let s = d["timestamp"] as? String, let ts = parseDate(s) {
                st.lastPrompt = ts
            } else if p["type"] as? String == "token_count", let info = p["info"] as? [String: Any],
                      let last = info["last_token_usage"] as? [String: Any], let n = last["input_tokens"] {
                st.tokens = int(n)
            }
        default: break
        }
    }

    private static func int(_ v: Any?) -> Int { (v as? NSNumber)?.intValue ?? 0 }

    private static func basename(_ path: String) -> String {
        let t = path.hasSuffix("/") ? String(path.dropLast()) : path
        return (t as NSString).lastPathComponent
    }

    private static let isoFrac: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]; return f
    }()
    private static let iso: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f
    }()
    static func parseDate(_ s: String) -> Date? { isoFrac.date(from: s) ?? iso.date(from: s) }
}
