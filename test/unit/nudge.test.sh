#!/usr/bin/env bash
# Unit tests for `cx-agent nudge --key`: one key pressed in a session's tmux
# pane, to answer a permission prompt from somewhere else (Studio's chat on a
# terminal session). tmux is a fake that records what it is asked to send.

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
# shellcheck source=../harness.sh
. "$ROOT/test/harness.sh"

if ! command -v jq >/dev/null 2>&1; then
  describe "cx-agent nudge --key"
  it "needs jq"
  skip "unavailable"
  summary
  exit $?
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/cx-nudge.XXXXXX")
TMP=$(cd "$TMP" && pwd -P)
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
export CX_DATA_DIR="$TMP/data" CX_CLAUDE_DIR="$TMP/claude"
export CX_REGISTRY="$TMP/data/projects.json" CX_SESSIONS="$TMP/data/sessions.json"
export CX_GOALS="$TMP/data/goals.json" CX_STATE_DIR="$TMP/data/state"
export CX_CHAT_DIR="$TMP/data/chat" CX_NOTIFY="$TMP/no-notifier"
export TMPDIR="$TMP/tmp" FAKE_DIR="$TMP/fake"
unset CX_AGENT_BIN TMUX
mkdir -p "$HOME/.local/bin" "$CX_DATA_DIR" "$CX_CLAUDE_DIR" "$TMPDIR" "$FAKE_DIR" "$TMP/api"
printf '{"version":1,"root":"%s","projects":[{"name":"api","path":"%s/api"}]}\n' "$TMP" "$TMP" >"$CX_REGISTRY"

# The agent puts $HOME/.local/bin first on its PATH: no real tmux is reached.
cat >"$HOME/.local/bin/tmux" <<'EOS'
#!/bin/sh
# Live sessions are the names in $FAKE_DIR/tmux-live; send-keys is recorded.
case "$1" in
  has-session) grep -qx "${3#=}" "$FAKE_DIR/tmux-live" 2>/dev/null ;;
  send-keys) shift; printf '%s\n' "$*" >>"$FAKE_DIR/sent" ;;
  *) exit 0 ;;
esac
EOS
chmod +x "$HOME/.local/bin/tmux"

AGENT="$ROOT/server/cx-agent"
nudge() {
  OUT=$("$AGENT" nudge "$@" </dev/null 2>"$TMP/err")
  RC=$?
}

describe "cx-agent nudge --key"

TNAME="${CX_TMUX_PREFIX:-cx-}api"
printf '%s\n' "$TNAME" >"$FAKE_DIR/tmux-live"

it "enter presses Enter in the session's pane"
nudge api --force --key enter
assert_eq "$RC" 0
assert_eq "$(cat "$FAKE_DIR/sent")" "-t =$TNAME: Enter"
assert_eq "$(jq -c '{target, sent, key}' <<<"$OUT")" '{"target":"api","sent":true,"key":"enter"}'

it "escape presses Escape"
: >"$FAKE_DIR/sent"
nudge api --force --key escape
assert_eq "$RC:$(cat "$FAKE_DIR/sent")" "0:-t =$TNAME: Escape"

it "refuses a key it doesn't know, and sends nothing"
: >"$FAKE_DIR/sent"
nudge api --force --key space
assert_eq "$RC" 3
assert_contains "$(cat "$TMP/err")" "unknown key"
assert_eq "$(cat "$FAKE_DIR/sent")" ""

it "says so when the session isn't running"
: >"$FAKE_DIR/tmux-live"
nudge api --force --key enter
assert_contains "$OUT" '"dead"'
assert_eq "$(cat "$FAKE_DIR/sent")" ""

summary
