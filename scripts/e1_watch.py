#!/usr/bin/env python3
"""E1 live watcher: every 2 s, find the session where you last sent a prompt (Claude Code or Codex)
and print its current context in tokens and how old the newest log record is.

Read-only. Run it in a terminal, then switch between sessions and send short messages.
Writes one line per change to the TSV file given as argv[1] (default: e1-watch-log.tsv in the
current folder; no prompt text).
Stop with Ctrl+C.
"""
import json, glob, os, time, sys
from datetime import datetime, timezone

HOME = os.path.expanduser("~")
LOG = os.path.abspath(sys.argv[1] if len(sys.argv) > 1 else "e1-watch-log.tsv")
os.makedirs(os.path.dirname(LOG), exist_ok=True)


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00"))


def tail_lines(path, n=4000):
    with open(path, "rb") as fh:
        fh.seek(0, 2); size = fh.tell(); fh.seek(max(0, size - 4_000_000))
        return fh.read().decode("utf-8", "ignore").splitlines()[-n:]


def claude(path):
    last_prompt = ctx = last_rec = None; cwd = "?"
    for line in tail_lines(path):
        try:
            d = json.loads(line)
        except Exception:
            continue
        if d.get("isSidechain") or "timestamp" not in d:
            continue
        last_rec = d["timestamp"]; cwd = d.get("cwd") or cwd
        if d.get("type") == "user" and not d.get("isMeta") and not d.get("isCompactSummary"):
            # v2: newer logs mark real prompts with origin.kind == "human"
            # (covers pasted text, images, slash commands). Older records: fall back to v1 rule.
            if "origin" in d:
                if (d.get("origin") or {}).get("kind") == "human":
                    last_prompt = d["timestamp"]
            else:
                c = (d.get("message") or {}).get("content")
                if isinstance(c, str) and c.strip() and not c.lstrip().startswith("<"):
                    last_prompt = d["timestamp"]
        if d.get("type") == "assistant":
            m = d.get("message") or {}; u = m.get("usage")
            if u and m.get("model") != "<synthetic>":
                ctx = (u.get("input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0)
    return last_prompt, ctx, last_rec, os.path.basename(cwd.rstrip("/"))


def codex(path):
    last_prompt = ctx = last_rec = None; cwd = "?"; sub = False
    for line in tail_lines(path):
        try:
            d = json.loads(line)
        except Exception:
            continue
        t, p = d.get("type"), d.get("payload") or {}
        last_rec = d.get("timestamp", last_rec)
        if t == "session_meta":
            cwd = p.get("cwd") or cwd
            sub = isinstance(p.get("source"), dict) and "subagent" in p["source"]
        elif t == "turn_context":
            cwd = p.get("cwd") or cwd
        elif t == "event_msg" and p.get("type") == "task_started":
            last_prompt = d["timestamp"]
        elif t == "event_msg" and p.get("type") == "token_count" and p.get("info"):
            ctx = (p["info"].get("last_token_usage") or {}).get("input_tokens", ctx)
    return (None, None, None, None) if sub else (last_prompt, ctx, last_rec, os.path.basename(cwd.rstrip("/")))


def scan():
    now = time.time(); found = []
    for path in glob.glob(f"{HOME}/.claude/projects/*/*.jsonl"):
        if now - os.path.getmtime(path) < 7200:
            lp, ctx, lr, proj = claude(path)
            if lp: found.append(("claude-code", lp, ctx, lr, proj, os.path.basename(path)[:8]))
    for path in glob.glob(f"{HOME}/.codex/sessions/**/rollout-*.jsonl", recursive=True):
        if now - os.path.getmtime(path) < 7200:
            lp, ctx, lr, proj = codex(path)
            if lp: found.append(("codex", lp, ctx, lr, proj, os.path.basename(path)[-14:-6]))
    found.sort(key=lambda r: r[1], reverse=True)
    return found


print("Watching. Switch sessions and send a short message in each. Ctrl+C to stop.")
prev = None
new = not os.path.exists(LOG)
with open(LOG, "a") as out:
    if new:
        out.write("observed_at\ttool\tsession\tproject\tcontext_tokens\tsecs_since_your_prompt\tsecs_since_newest_record\trecent_sessions\n")
    while True:
        rows = scan()
        if rows:
            tool, lp, ctx, lr, proj, sid = rows[0]
            now = datetime.now(timezone.utc)
            key = (sid, ctx)
            if key != prev:
                line = f"{now.isoformat(timespec='seconds')}\t{tool}\t{sid}\t{proj}\t{ctx}\t{(now-ts(lp)).total_seconds():.0f}\t{(now-ts(lr)).total_seconds():.0f}\t{len(rows)}"
                print(line.replace("\t", "  |  ")); out.write(line + "\n"); out.flush(); prev = key
        time.sleep(2)
