// Rule tests: the data rules that used to live as prose in CLAUDE.md, as executable checks.
// Run via scripts/check.sh (compiles this file together with the app's non-UI sources).
import Foundation

var failures = 0
func expect(_ cond: Bool, _ name: String, file: String = #file, line: Int = #line) {
    if cond { print("ok    \(name)") } else { failures += 1; print("FAIL  \(name)  (\(file):\(line))") }
}

func claude(_ lines: [String]) -> FileState {
    var st = FileState(tool: .claudeCode, shortID: "test")
    for l in lines { SessionScanner.parseClaude(Data(l.utf8)[...], into: &st) }
    return st
}
func codex(_ lines: [String]) -> FileState {
    var st = FileState(tool: .codex, shortID: "test")
    for l in lines { SessionScanner.parseCodex(Data(l.utf8)[...], into: &st) }
    return st
}
let t1 = "2026-12-03T10:00:00.000Z", t2 = "2026-12-03T10:05:00.000Z"
let d1 = SessionScanner.parseDate(t1)!

// MARK: Current session = where the user last sent a prompt (Claude Code, prompt rule v2)

let human = #"{"type":"user","timestamp":"\#(t1)","cwd":"/x/proj","origin":{"kind":"human"},"message":{"content":[{"type":"text","text":"hi"}]}}"#
expect(claude([human]).lastPrompt == d1, "origin.kind human counts as a prompt (pasted text, images, slash commands)")
expect(claude([human]).project == "proj", "project = basename of cwd")

let pastedOld = #"{"type":"user","timestamp":"\#(t1)","message":{"content":"plain typed text"}}"#
expect(claude([pastedOld]).lastPrompt == d1, "older records without origin: string content not starting with < is a prompt")

let wrapped = #"{"type":"user","timestamp":"\#(t1)","message":{"content":"<command-name>/foo</command-name>"}}"#
expect(claude([wrapped]).lastPrompt == nil, "older records without origin: content starting with < is not a prompt")

for (flag, label) in [("isMeta", "isMeta"), ("isSidechain", "sidechain"), ("isCompactSummary", "compact summary")] {
    let l = #"{"type":"user","\#(flag)":true,"timestamp":"\#(t2)","origin":{"kind":"human"},"message":{"content":"x"}}"#
    expect(claude([human, l]).lastPrompt == d1, "\(label) user record is not a prompt")
}

let toolResult = #"{"type":"user","timestamp":"\#(t2)","origin":{"kind":"tool"},"message":{"content":[{"type":"tool_result","tool_use_id":"a"}]}}"#
expect(claude([human, toolResult]).lastPrompt == d1, "non-human origin (tool results) is not a prompt")

// MARK: Tokens, not % of the window

let asst = #"{"type":"assistant","timestamp":"\#(t2)","message":{"model":"claude-x","usage":{"input_tokens":10,"cache_read_input_tokens":200000,"cache_creation_input_tokens":12000,"output_tokens":999}}}"#
expect(claude([human, asst]).tokens == 212_010, "Claude tokens = input + cache_read + cache_creation (output excluded)")

let synthetic = #"{"type":"assistant","timestamp":"\#(t2)","message":{"model":"<synthetic>","usage":{"input_tokens":0}}}"#
expect(claude([asst, synthetic]).tokens == 212_010, "synthetic assistant usage is ignored")

let sideAsst = #"{"type":"assistant","isSidechain":true,"timestamp":"\#(t2)","message":{"model":"claude-x","usage":{"input_tokens":5}}}"#
expect(claude([asst, sideAsst]).tokens == 212_010, "sidechain assistant usage is ignored")

// MARK: Codex

let meta = #"{"type":"session_meta","payload":{"cwd":"/y/cx","source":"cli"}}"#
let started = #"{"type":"event_msg","timestamp":"\#(t1)","payload":{"type":"task_started"}}"#
let tc = #"{"type":"event_msg","timestamp":"\#(t2)","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":30500},"total_token_usage":{"input_tokens":999999}}}}"#
let cx = codex([meta, started, tc])
expect(cx.lastPrompt == d1 && cx.project == "cx", "Codex prompt = event_msg task_started; project from session_meta cwd")
expect(cx.tokens == 30_500, "Codex tokens = last_token_usage.input_tokens (not total)")
let subMeta = #"{"type":"session_meta","payload":{"cwd":"/y/cx","source":{"subagent":{"x":1}}}}"#
expect(codex([subMeta]).isSubagent, "Codex subagent sessions are marked and skipped")

// MARK: Zones and display

expect(Defaults.wrapUpKDefault == 150 && Defaults.handOffKDefault == 250, "default zones: Wrap up 150K, Hand off 250K")
expect(Zone.of(149_999, wrapUp: 150_000, handOff: 250_000) == .fresh, "below Wrap up is Fresh")
expect(Zone.of(150_000, wrapUp: 150_000, handOff: 250_000) == .wrapUp, "Wrap up starts at threshold")
expect(Zone.of(250_000, wrapUp: 150_000, handOff: 250_000) == .handOff, "Hand off starts at threshold")
expect(Zone.of(nil, wrapUp: 1, handOff: 2) == nil, "no zone before the first reply")
expect(formatTokens(212_010) == "212K" && formatTokens(nil) == "—" && formatTokens(1_250_000) == "1.25M",
       "menu bar shows tokens (212K), — before the first reply")
expect(ContextStore.recentWindow == 2 * 3600, "recently active = prompt in the last 2 hours")

print(failures == 0 ? "\nall rule tests passed" : "\n\(failures) rule test(s) failed")
exit(failures == 0 ? 0 : 1)
