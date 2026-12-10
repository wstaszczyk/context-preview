#!/usr/bin/env python3
"""E2 backtest: replay past Claude Code + Codex sessions and see where handoff zones would have fired.

Read-only. Writes aggregates (no prompt text) to argv[1].
A session is cut at its first compaction (context resets after it).
"""
import json, glob, os, sys, statistics, collections
from datetime import datetime

OUT = sys.argv[1]
os.makedirs(OUT, exist_ok=True)
HOME = os.path.expanduser("~")
PAIRS = [(120_000, 200_000), (150_000, 250_000), (200_000, 300_000)]


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00"))


def claude_sessions():
    for path in glob.glob(f"{HOME}/.claude/projects/*/*.jsonl"):
        calls, prompts, comp, seen = [], [], None, set()
        for line in open(path, errors="ignore"):
            try:
                d = json.loads(line)
            except Exception:
                continue
            if d.get("isSidechain"):
                continue
            if d.get("compactMetadata") and comp is None and calls:
                comp = ts(d["timestamp"])
            if d.get("type") == "user" and not d.get("isMeta"):
                c = (d.get("message") or {}).get("content")
                text = c if isinstance(c, str) else " ".join(x.get("text", "") for x in c if isinstance(x, dict) and x.get("type") == "text") if isinstance(c, list) else ""
                # v2: newer logs mark real prompts with origin.kind == "human"; older records use the v1 rule.
                if d.get("compactMetadata") or d.get("isCompactSummary"):
                    pass
                elif "origin" in d:
                    if (d.get("origin") or {}).get("kind") == "human":
                        prompts.append(ts(d["timestamp"]))
                elif text.strip() and not text.lstrip().startswith("<"):
                    prompts.append(ts(d["timestamp"]))
            if d.get("type") == "assistant":
                m = d.get("message") or {}
                u = m.get("usage")
                if not u or m.get("model") in (None, "<synthetic>"):
                    continue
                rid = d.get("requestId") or m.get("id")
                if rid in seen:
                    continue
                seen.add(rid)
                calls.append((ts(d["timestamp"]), (u.get("input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0)))
        if calls:
            yield "claude-code", sorted(calls), sorted(prompts), comp


def codex_sessions():
    for path in glob.glob(f"{HOME}/.codex/sessions/**/rollout-*.jsonl", recursive=True):
        calls, prompts, comp, sub = [], [], None, False
        for line in open(path, errors="ignore"):
            try:
                d = json.loads(line)
            except Exception:
                continue
            t, p = d.get("type"), d.get("payload") or {}
            if t == "session_meta" and isinstance(p.get("source"), dict) and "subagent" in p["source"]:
                sub = True
            elif t == "compacted" and calls and comp is None:
                comp = ts(d["timestamp"])
            elif t == "event_msg" and p.get("type") == "task_started":
                prompts.append(ts(d["timestamp"]))
            elif t == "event_msg" and p.get("type") == "token_count" and p.get("info"):
                last = p["info"].get("last_token_usage") or {}
                if last.get("input_tokens") is not None:
                    calls.append((ts(d["timestamp"]), last["input_tokens"]))
        if calls and not sub:
            yield "codex", sorted(calls), sorted(prompts), comp


def first_cross(calls, limit, until):
    for t, c in calls:
        if until and t >= until:
            return None
        if c >= limit:
            return t
    return None


rows = []
for tool, calls, prompts, comp in list(claude_sessions()) + list(codex_sessions()):
    end = comp or calls[-1][0]
    seg = [(t, c) for t, c in calls if t <= end]
    seg_prompts = [t for t in prompts if t <= end]
    r = {"tool": tool, "compacted": comp is not None, "prompts": len(seg_prompts), "peak": max(c for _, c in seg)}
    for a, h in PAIRS:
        key = f"{a//1000}/{h//1000}K"
        ta, th = first_cross(seg, a, comp), first_cross(seg, h, comp)
        r[key] = {
            "amber": ta is not None, "red": th is not None,
            "prompts_after_amber": sum(1 for t in seg_prompts if ta and t > ta),
            "prompts_after_red": sum(1 for t in seg_prompts if th and t > th),
            "red_before_compaction": (th is not None) if comp else None,
        }
    rows.append(r)


def q(v, p):
    if not v:
        return None
    v = sorted(v); k = (len(v) - 1) * p; f = int(k); c = min(f + 1, len(v) - 1)
    return round(v[f] + (v[c] - v[f]) * (k - f), 1)


report = {"generated": datetime.now().isoformat(timespec="minutes"), "pairs": {}}
for tool in ("claude-code", "codex", "all"):
    R = [r for r in rows if tool == "all" or r["tool"] == tool]
    comp = [r for r in R if r["compacted"]]
    short = [r for r in R if r["prompts"] <= 5]
    tr = {"sessions": len(R), "compacted_sessions": len(comp), "short_sessions_<=5_prompts": len(short),
          "peak_before_first_compaction_K_median": q([r["peak"] / 1000 for r in R], .5)}
    for a, h in PAIRS:
        key = f"{a//1000}/{h//1000}K"
        tr[key] = {
            "sessions_turning_amber": sum(r[key]["amber"] for r in R),
            "sessions_turning_red": sum(r[key]["red"] for r in R),
            "compacted_sessions_red_before_compaction": f"{sum(1 for r in comp if r[key]['red_before_compaction'])} of {len(comp)}",
            "prompts_left_after_red_median": q([r[key]["prompts_after_red"] for r in R if r[key]["red"]], .5),
            "prompts_left_after_red_p25": q([r[key]["prompts_after_red"] for r in R if r[key]["red"]], .25),
            "prompts_left_after_amber_median": q([r[key]["prompts_after_amber"] for r in R if r[key]["amber"]], .5),
            "short_sessions_staying_green": f"{sum(1 for r in short if not r[key]['amber'])} of {len(short)}",
        }
    report["pairs"][tool] = tr

json.dump(report, open(os.path.join(OUT, "zone-backtest.json"), "w"), indent=2)
print(json.dumps(report, indent=1))
