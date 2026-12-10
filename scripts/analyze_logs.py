#!/usr/bin/env python3
"""Read-only analysis of local Claude Code + Codex session logs for the Signals stage.

Reads ~/.claude/projects/**/*.jsonl (main sessions, not subagents) and
~/.codex/sessions/**/rollout-*.jsonl (excluding subagent threads). Writes only
aggregates (no prompt text) to the output directory given as argv[1].
"""
import json, sys, statistics, glob, os, collections
from datetime import datetime, timedelta

OUT = sys.argv[1]
os.makedirs(OUT, exist_ok=True)
HOME = os.path.expanduser("~")


def ts(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00"))


def q(vals, p):
    if not vals:
        return None
    v = sorted(vals)
    k = (len(v) - 1) * p
    f = int(k)
    c = min(f + 1, len(v) - 1)
    return round(v[f] + (v[c] - v[f]) * (k - f), 1)


def dist(vals):
    return {"n": len(vals), "p25": q(vals, .25), "median": q(vals, .5), "p75": q(vals, .75),
            "p90": q(vals, .9), "max": max(vals) if vals else None}


sessions = []  # dicts: tool, id, project, model, window, turns[(t, ctx)], compactions[(t, trigger, pre)]

# ---------- Claude Code ----------
for path in glob.glob(f"{HOME}/.claude/projects/*/*.jsonl"):
    turns, comps, models, cwd, sid = [], [], collections.Counter(), None, None
    seen_req = set()
    with open(path, errors="ignore") as fh:
        for line in fh:
            try:
                d = json.loads(line)
            except Exception:
                continue
            if d.get("compactMetadata"):
                m = d["compactMetadata"]
                comps.append((ts(d["timestamp"]), m.get("trigger"), m.get("preTokens"), m.get("postTokens")))
            if d.get("type") != "assistant" or d.get("isSidechain"):
                continue
            msg = d.get("message") or {}
            model = msg.get("model")
            u = msg.get("usage")
            if not u or model in (None, "<synthetic>"):
                continue
            rid = d.get("requestId") or msg.get("id")
            if rid in seen_req:
                continue
            seen_req.add(rid)
            ctx = (u.get("input_tokens") or 0) + (u.get("cache_read_input_tokens") or 0) + (u.get("cache_creation_input_tokens") or 0)
            turns.append((ts(d["timestamp"]), ctx))
            models[model] += 1
            cwd = d.get("cwd") or cwd
            sid = d.get("sessionId") or sid
    if turns:
        turns.sort()
        sessions.append({"tool": "claude-code", "id": sid or os.path.basename(path), "project": (cwd or "?").rstrip("/").split("/")[-1],
                         "model": models.most_common(1)[0][0], "window": None, "turns": turns, "compactions": comps})

# ---------- Codex ----------
for path in glob.glob(f"{HOME}/.codex/sessions/**/rollout-*.jsonl", recursive=True):
    turns, comps, window, cwd, sid, sub, model, origin = [], [], None, None, None, False, None, None
    with open(path, errors="ignore") as fh:
        for line in fh:
            try:
                d = json.loads(line)
            except Exception:
                continue
            t, p = d.get("type"), d.get("payload") or {}
            if t == "session_meta":
                sid = p.get("id")
                cwd = p.get("cwd")
                origin = p.get("originator")
                src = p.get("source")
                if isinstance(src, dict) and "subagent" in src:
                    sub = True
            elif t == "turn_context":
                model = p.get("model") or model
            elif t == "compacted" and turns:  # ignore the seed 'compacted' record at thread start
                comps.append((ts(d["timestamp"]), "auto?", turns[-1][1], None))
            elif t == "event_msg" and p.get("type") == "token_count" and p.get("info"):
                info = p["info"]
                last = info.get("last_token_usage") or {}
                window = info.get("model_context_window") or window
                if last.get("input_tokens") is not None:
                    turns.append((ts(d["timestamp"]), last["input_tokens"]))
    if turns and not sub:
        turns.sort()
        sessions.append({"tool": "codex", "id": sid, "project": (cwd or "?").rstrip("/").split("/")[-1], "model": model,
                         "window": window, "origin": origin, "turns": turns, "compactions": comps})

# ---------- metrics ----------
report = {"generated": datetime.now().isoformat(timespec="minutes"), "tools": {}}
for tool in ("claude-code", "codex"):
    S = [s for s in sessions if s["tool"] == tool]
    if not S:
        report["tools"][tool] = {"sessions": 0}
        continue
    first = min(s["turns"][0][0] for s in S)
    last = max(s["turns"][-1][0] for s in S)
    final_ctx = [s["turns"][-1][1] / 1000 for s in S]
    peak_ctx = [max(c for _, c in s["turns"]) / 1000 for s in S]
    n_turns = [len(s["turns"]) for s in S]
    growth = []
    for s in S:
        c = [x for _, x in s["turns"]]
        if len(c) > 1:
            growth.append((c[-1] - c[0]) / 1000 / (len(c) - 1))
    within_gaps = [(b[0] - a[0]).total_seconds() / 60 for s in S for a, b in zip(s["turns"], s["turns"][1:])]
    comp_sessions = [s for s in S if s["compactions"]]
    comp_pre = [c[2] / 1000 for s in S for c in s["compactions"] if c[2]]
    comp_trig = collections.Counter(c[1] for s in S for c in s["compactions"])
    windows = collections.Counter(s["window"] for s in S)
    fill_final = [100 * s["turns"][-1][1] / s["window"] for s in S if s["window"]]
    fill_peak = [100 * max(c for _, c in s["turns"]) / s["window"] for s in S if s["window"]]
    thresholds = {}
    for k in (100, 200, 300, 500):
        thresholds[f">={k}K peak"] = sum(1 for p in peak_ctx if p >= k)
    report["tools"][tool] = {
        "sessions": len(S), "period": f"{first.date()} → {last.date()}",
        "models": collections.Counter(s["model"] for s in S).most_common(6),
        "origins": collections.Counter(s.get("origin") for s in S).most_common(4) if tool == "codex" else None,
        "context_windows_reported": {str(k): v for k, v in windows.items()},
        "turns_per_session": dist(n_turns),
        "context_at_session_end_K": dist(final_ctx),
        "peak_context_K": dist(peak_ctx),
        "sessions_by_peak": thresholds,
        "fill_pct_at_end": dist(fill_final) if fill_final else None,
        "fill_pct_peak": dist(fill_peak) if fill_peak else None,
        "avg_growth_K_per_turn": dist(growth),
        "gap_between_turns_in_session_min": dist(within_gaps),
        "sessions_with_compaction": len(comp_sessions),
        "compactions_total": sum(len(s["compactions"]) for s in S),
        "compaction_triggers": dict(comp_trig),
        "context_before_compaction_K": dist(comp_pre) if comp_pre else None,
    }

# ---------- cross-session behaviour (both tools) ----------
events = sorted((t, s["tool"] + ":" + str(s["id"])) for s in sessions for t, _ in s["turns"])
switches, return_gaps, last_seen = 0, [], {}
prev = None
for t, sid in events:
    if prev and sid != prev:
        switches += 1
        if sid in last_seen:
            return_gaps.append((t - last_seen[sid]).total_seconds() / 60)
    last_seen[sid] = t
    prev = sid
# concurrency: sessions with a turn in the trailing window, sampled at every turn
conc = {}
for win in (15, 30, 60, 120):
    vals = []
    recent = collections.deque()
    active = collections.Counter()
    for t, sid in events:
        recent.append((t, sid)); active[sid] += 1
        while recent and (t - recent[0][0]) > timedelta(minutes=win):
            old_t, old = recent.popleft(); active[old] -= 1
            if active[old] == 0:
                del active[old]
        vals.append(len(active))
    conc[f"{win}min"] = dist(vals)
per_day = collections.defaultdict(set)
for t, sid in events:
    per_day[t.date()].add(sid)
report["cross_session"] = {
    "turn_events": len(events),
    "session_switches": switches,
    "return_gap_min_when_switching_back": dist(return_gaps),
    "sessions_with_a_turn_in_trailing_window": conc,
    "distinct_sessions_per_active_day": dist([len(v) for v in per_day.values()]),
}

json.dump(report, open(os.path.join(OUT, "log-metrics.json"), "w"), indent=2, default=str)
print(json.dumps(report, indent=1, default=str))
