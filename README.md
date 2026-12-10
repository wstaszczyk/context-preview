# Context Preview

A macOS menu-bar app that shows how full the context window is in the Claude Code or Codex session you last typed in, and nudges you once when it is time to hand off to a fresh session.

Sibling project to ClaudeUsage, which tracks the 5-hour usage limit. This one tracks context, live, per session.

## Status

**Prototype** (December 2026), a bare-minimum first version. It came out of a short product discovery cycle and is being tested in daily use.

## What it does

- **Menu bar:** the token count of the session where you last sent a prompt, e.g. `212K` (tokens, not % of the window).
- **Zones:** Fresh below 150K, Wrap up from 150K, Hand off from 250K (editable).
- **Menu:** sessions with a prompt in the last 2 hours, with project, tool and tokens.
- **One notification per session** when it crosses into Hand off, with a "Copy handoff prompt" action.
- **Settings:** open at login, thresholds, three menu-bar styles (`● 212K`, `▓▓▓▓░ 212K`, `Wrap up · 212K`), handoff prompt text.
- **Local and read-only:** reads `~/.claude/projects/**` and `~/.codex/sessions/**`. No network.

Why tokens and not %: windows differ (400K vs 1M) and automatic compaction can start at very different points, so a percentage can look safe when a session is already near the edge.

## Build and run

Requires macOS 26+ and Xcode (tested with Xcode 27.2, Swift 6.4.2).

```bash
cd app/ContextPreview
xcodebuild -project ContextPreview.xcodeproj -scheme ContextPreview -configuration Release -derivedDataPath build build
open build/Build/Products/Release/ContextPreview.app
```

Checks (lints, data-rule tests, optional build): `scripts/check.sh --build`.

More detail, including how sessions and tokens are read: [`app/README.md`](app/README.md).

## Repository layout

| Path | What it is |
|---|---|
| `app/` | The Xcode project (SwiftUI `MenuBarExtra`) |
| `scripts/` | `check.sh` (project checks) and Python scripts used in discovery: log analysis, a live watcher, a zone backtest. They read only your own local logs and write aggregates, never prompt text |
| `CLAUDE.md` | Short instructions for AI coding sessions; the data rules themselves are enforced by `scripts/check.sh` |

## Key evidence

- **Live reading works:** token counts read from local logs match `/context` within 0.1%, and the current session is found within 2 s of a prompt.
- **The zones warn in time:** replayed on past sessions that hit automatic compaction, the 150K / 250K zones turned red before compaction in almost all of them.

## Not in scope

Distance to compaction, turns-left estimates, "memory rot" detection.
