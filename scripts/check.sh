#!/usr/bin/env bash
# Project checks. Each rule here replaced a sentence of prose in CLAUDE.md.
#   scripts/check.sh           lints + rule tests (~10 s)
#   scripts/check.sh --build   also a Release xcodebuild
set -uo pipefail
cd "$(dirname "$0")/.."
APP=app/ContextPreview/ContextPreview
fail=0
bad() { echo "FAIL  $1"; [ -n "${2:-}" ] && echo "$2" | sed 's/^/      /'; fail=1; }
ok()  { echo "ok    $1"; }
lint() { # name, matches (empty = pass)
  if [ -n "$2" ]; then bad "$1" "$2"; else ok "$1"; fi
}

# 1. Local files only, no network (app and discovery scripts).
lint "no network APIs in the app" \
  "$(grep -nE 'URLSession|URLRequest|NWConnection|NWPathMonitor|import Network|import WebKit|https?://' $APP/*.swift)"
lint "no network APIs in scripts" \
  "$(grep -nE '^\s*(import|from)\s+(urllib|requests|http|socket|httpx|aiohttp)' scripts/*.py)"

# 2. Read-only on the logs: only SessionScanner touches ~/.claude / ~/.codex, and it has no write APIs.
lint "only SessionScanner.swift references ~/.claude or ~/.codex" \
  "$(grep -lE '\.claude/|\.codex/' $APP/*.swift | grep -v SessionScanner.swift)"
lint "SessionScanner has no write APIs" \
  "$(grep -nE 'forWriting|forUpdating|\.write\(|createFile|removeItem|moveItem|copyItem|createDirectory|truncate' $APP/SessionScanner.swift)"
lint "scripts open session logs read-only" \
  "$(grep -nE "open\([^)]*(\.claude|\.codex|path)[^)]*['\"](w|a|r\+)" scripts/*.py)"

# 3. Tokens, not % of the window.
lint "no percent-of-window in the app" \
  "$(grep -niE 'percent|contextWindow|windowSize|%%\"' $APP/*.swift)"

# 4. App and docs are English (Polish only in *.pl.md).
lint "no Polish text outside *.pl.md" \
  "$(git ls-files -- '*.swift' '*.py' '*.md' | grep -v '\.pl\.md$' | xargs perl -CSD -Mutf8 -ne 's/"[^"]*"//g; print "$ARGV:$.\n" if /[ąćęłńśźżĄĆĘŁŃŚŹŻ]/; close ARGV if eof')"

# 5. Docs must not drift from code defaults.
W=$(sed -nE 's/.*wrapUpKDefault = ([0-9]+).*/\1/p' $APP/ContextStore.swift)
H=$(sed -nE 's/.*handOffKDefault = ([0-9]+).*/\1/p' $APP/ContextStore.swift)
for f in README.md app/README.md; do
  [ -f "$f" ] || continue
  grep -q "Fresh below ${W}K, Wrap up from ${W}K, Hand off from ${H}K" "$f" \
    && ok "$f zones match code (${W}K/${H}K)" || bad "$f zones do not match code defaults (${W}K/${H}K)"
done

# 6. Rule tests (data rules as executable checks).
OUT=$(mktemp -d)
if swiftc -swift-version 5 -default-isolation MainActor -o "$OUT/ruletests" \
     $APP/SessionScanner.swift $APP/ContextStore.swift app/ContextPreview/Tests/main.swift 2>"$OUT/err"; then
  "$OUT/ruletests" | grep -E '^(FAIL|all|[0-9]+ rule)' ; [ "${PIPESTATUS[0]}" -eq 0 ] && ok "rule tests" || bad "rule tests"
else
  bad "rule tests compile" "$(tail -20 "$OUT/err")"
fi

# 7. Optional full build.
if [ "${1:-}" = "--build" ]; then
  (cd app/ContextPreview && xcodebuild -project ContextPreview.xcodeproj -scheme ContextPreview \
     -configuration Release -derivedDataPath build build -quiet) >"$OUT/build" 2>&1 \
     && ok "xcodebuild Release" || bad "xcodebuild Release" "$(grep -E 'error' "$OUT/build" | head -10)"
  # The built binary must run headless (eval finding: agents often built but never ran it).
  BIN=app/ContextPreview/build/Build/Products/Release/ContextPreview.app/Contents/MacOS/ContextPreview
  [ -x "$BIN" ] && "$BIN" --dump >/dev/null 2>&1 && ok "built app runs (--dump exits 0)" || bad "built app --dump failed"
fi

[ $fail -eq 0 ] && echo "ALL CHECKS PASSED" || echo "CHECKS FAILED"
exit $fail
