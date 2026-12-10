# Context Preview (E4 prototype)

A macOS menu-bar app that shows how full the context is in the Claude Code or Codex session where you last sent a prompt, and nudges you once when it is time to hand off.

It reads local log files only (`~/.claude/projects/*/*.jsonl`, `~/.codex/sessions/**/rollout-*.jsonl`). No network. It never writes to those files.

## Build and run

Requires macOS 26 or later and Xcode (tested with Xcode 27.2, Swift 6.4.2).

```bash
cd app/ContextPreview
xcodebuild -project ContextPreview.xcodeproj -scheme ContextPreview -configuration Release -derivedDataPath build build
open build/Build/Products/Release/ContextPreview.app
```

Or open `ContextPreview.xcodeproj` in Xcode and press Run. The app has no Dock icon; look for the number in the menu bar. Allow notifications when macOS asks.

To keep it across restarts, install it to `/Applications` and turn on **Settings → Open at login** (if macOS asks, allow it under System Settings → General → Login Items):

```bash
ditto build/Build/Products/Release/ContextPreview.app /Applications/ContextPreview.app
```

Quick check without the UI (prints what the app would show, then exits):

```bash
app/ContextPreview/build/Build/Products/Release/ContextPreview.app/Contents/MacOS/ContextPreview --dump
```

## What it shows

- **Menu bar:** tokens in the current session, e.g. `212K`. `—` until the session's first reply. The number updates when a reply completes.
- **Zones:** Fresh below 150K, Wrap up from 150K, Hand off from 250K (editable in Settings). Tokens, not %: windows (400K vs 1M) and automatic compaction points vary too much for % to mean anything.
- **Menu:** the current session (project, tool, when you last prompted), up to 5 sessions with a prompt in the last 2 hours, and a "Copy handoff prompt" button once a session is in Wrap up or Hand off.
- **Notification:** once per session, when it crosses into Hand off while the app is running. "Copy handoff prompt" (or a click on the notification) copies the prompt; paste it into the session. A session that is already past Hand off when the app starts is not announced.
- **Settings:** open at login, thresholds, menu-bar style (`● 212K`, `▓▓▓▓░ 212K`, `Wrap up · 212K`; the bar is full at Hand off) and the handoff prompt text.

## How sessions and tokens are read

Same rules as `scripts/e1_watch.py`, which matched `/context` within 0.1%:

- **Current session** = the newest prompt across both tools. Claude Code: `type:"user"`, not `isMeta` / `isSidechain` / `isCompactSummary`, with `origin.kind == "human"`; older records without `origin`: string content not starting with `<`. Codex: `event_msg` with `payload.type == "task_started"`; subagent sessions are skipped.
- **Tokens:** Claude Code = `input + cache_read + cache_creation` of the latest non-synthetic assistant usage. Codex = `token_count.info.last_token_usage.input_tokens`.
- Files modified in the last 12 hours are read (tail first, then only the new bytes every 2 s). The "last 2 hours" list uses prompt time, not file time.

## Event log

`~/Library/Application Support/ContextPreview/events.tsv` records when a Hand off notification fired and when the handoff prompt was copied (time, tool, short session id, project, tokens; no prompt text).

## Not in this prototype

Distance to compaction, turns-left estimates, % of the window.

## Known limits

- The first scan after launch takes a few seconds (it reads up to 4 MB from the end of each recent log).
- Codex live switching has not been checked against `/status` yet.
- Signed to run locally only (no developer team); macOS may ask to confirm the first launch.
