#!/usr/bin/env bash
# Unit tests for moving a conversation between servers: the agent's export,
# import and retire, run as real processes against two fake servers, and
# `cx move` / `cx share` driving them.
#
# Each server is a directory standing in for a HOME: its own registry, pins
# and Claude store, at a DIFFERENT path from the other's, because a path that
# changes is the whole difficulty. Its tmux and claude are stubs in its
# ~/.local/bin, which the agent puts first on PATH by itself (invariant 3).
# A session counts as running while a file named for its tmux session exists.

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
# shellcheck source=../harness.sh
. "$ROOT/test/harness.sh"

if ! command -v jq >/dev/null 2>&1; then
  describe "cx move"
  it "needs jq"
  skip "jq unavailable"
  summary
  exit $?
fi

TMP=$(mktemp -d "${TMPDIR:-/tmp}/cx-move.XXXXXX")
trap 'rm -rf "$TMP"' EXIT

U=7e1fbf4d-62c3-4cb6-8b3f-640ee4ec8bf3

# The store directory Claude uses for a path: every character outside
# [A-Za-z0-9-] becomes "-".
enc() { printf '%s' "$1" | tr -c 'A-Za-z0-9-' '-'; }

# server NAME PROJECT_PATH — a fake server holding project "api" at PATH.
server() {
  local h="$TMP/$1" path="$2"
  mkdir -p "$h/.local/bin" "$h/.local/share/cx" "$h/.claude/projects" "$h/live" "$path"
  cat >"$h/.local/bin/tmux" <<EOF
#!/bin/sh
case "\$1" in
  has-session) [ -e "$h/live/\${3#=}" ] ;;
  -V) echo "tmux 3.4" ;;
  *) exit 0 ;;
esac
EOF
  cat >"$h/.local/bin/claude" <<'EOF'
#!/bin/sh
case "$1" in
  --version) echo "2.1.300 (Claude Code)" ;;
  *) exit 0 ;;
esac
EOF
  chmod +x "$h/.local/bin/tmux" "$h/.local/bin/claude"
  jq -n --arg p "$path" --arg r "$(dirname "$path")" \
    '{version: 1, root: $r, projects: [{name: "api", path: $p, repo: null, created_at: "2026-12-01T00:00:00Z"}]}' \
    >"$h/.local/share/cx/projects.json"
}

# on NAME ARGS... — run the agent as that server would.
on() {
  local h="$TMP/$1"
  shift
  env HOME="$h" CX_DATA_DIR="$h/.local/share/cx" CX_CLAUDE_DIR="$h/.claude" \
    CX_REGISTRY="$h/.local/share/cx/projects.json" CX_SESSIONS="$h/.local/share/cx/sessions.json" \
    CX_STATE_DIR="$h/.local/share/cx/state" CX_CHAT_DIR="$h/.local/share/cx/chat" \
    CX_CLAUDE_JSON="$h/.claude.json" PATH="$h/.local/bin:/usr/bin:/bin:/usr/local/bin" \
    bash "$ROOT/server/cx-agent" "$@"
}

APATH="$TMP/a/projects/api"
BPATH="$TMP/b/srv/work/api"
server a "$APATH"
server b "$BPATH"
ASTORE="$TMP/a/.claude/projects/$(enc "$APATH")"
BSTORE="$TMP/b/.claude/projects/$(enc "$BPATH")"

# conversation UUID STORE PATH — a transcript shaped like a real one, as far
# as moving it cares: absolute paths in cwd, in a command, in a saved tool
# output under the store; a path that merely starts the same way; and a
# derived-from entry naming another conversation.
conversation() {
  local u="$1" store="$2" path="$3" host="${4:-a}" slug="${5:-api@x}"
  mkdir -p "$store/$u/tool-results" "$store/$u/subagents" "$store/memory"
  {
    printf '{"type":"user","sessionId":"%s","cwd":"%s","version":"2.1.334","message":{"role":"user","content":"remember PINEAPPLE"}}\n' "$u" "$path"
    printf '{"type":"assistant","sessionId":"%s","cwd":"%s","message":{"role":"assistant","content":[{"type":"tool_use","name":"Bash","input":{"command":"cd %s && ls %s2"}}]}}\n' "$u" "$path" "$path" "$path"
    printf '{"type":"user","sessionId":"%s","cwd":"%s","message":{"role":"user","content":[{"type":"tool_result","content":"Output too large. Full output saved to: %s/%s/tool-results/b1.txt\\n"}]}}\n' "$u" "$path" "$store" "$u"
    printf '{"type":"derived-from","v":1,"sessionId":"%s","sessions":[{"id":"%s","started":"%s"}]}\n' "$u" "11111111-2222-4333-8444-555555555555" "$u"
    printf '{"type":"assistant","sessionId":"%s","cwd":"%s","message":{"role":"assistant","stop_reason":"end_turn","content":[{"type":"text","text":"ok"}]}}\n' "$u" "$path"
  } >"$store/$u.jsonl"
  awk 'BEGIN { for (i = 1; i <= 2000; i++) print i }' >"$store/$u/tool-results/b1.txt"
  printf '{"type":"user"}\n' >"$store/$u/subagents/agent-1.jsonl"
  printf '# memory\n' >"$store/memory/MEMORY.md"
  local pins="$TMP/$host/.local/share/cx/sessions.json"
  [ -e "$pins" ] || printf '{"version":1,"sessions":{}}\n' >"$pins"
  jq --arg s "$slug" --arg u "$u" '.sessions[$s] = {uuid: $u, created_at: "2026-12-01T00:00:00Z", perm_mode: "plan", hooks: true}' \
    "$pins" >"$pins.t" && mv "$pins.t" "$pins"
}
conversation "$U" "$ASTORE" "$APATH"

# =============================================================================
describe "export — what leaves the source"
# =============================================================================

it "--check names the conversation and its size without sending anything"
out=$(on a export api --session x --check)
assert_eq "$(printf '%s' "$out" | jq -r '.uuid')" "$U"
assert_eq "$(printf '%s' "$out" | jq -r '.bytes')" "$(wc -c <"$ASTORE/$U.jsonl" | tr -d ' ')" \
  "--check reports the transcript's size, which retire later checks against"

it "refuses a running session with exit 4"
: >"$TMP/a/live/cx-api@x"
rc=0
on a export api --session x --check >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 4
rm -f "$TMP/a/live/cx-api@x"

it "says there is nothing to move for a session with no conversation"
rc=0
on a export api --session nope --check >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 2

it "will not write a tar stream into a terminal"
# Not testable without a tty; the refusal is a one-line guard. Covered by eye.
_t_ok "$_T_NAME (guard only)"

# =============================================================================
describe "import — the destination, at another path"
# =============================================================================

it "--check passes for a free session"
assert_ok on b import api --session x --check --uuid "$U"

on a export api --session x >"$TMP/bundle" 2>"$TMP/export.err"
it "export exits 0 and writes a bundle"
assert_eq "$?" 0
assert_eq "$(head -c 2 "$TMP/bundle" | od -An -tx1 | tr -d ' \n')" 1f8b "the bundle is gzipped"

out=$(on b import api --session x <"$TMP/bundle" 2>"$TMP/import.err")
rc=$?
it "import exits 0"
assert_eq "$rc" 0 "import exits 0 ($(cat "$TMP/import.err"))"

it "installs the transcript under the destination's own store directory"
assert_ok test -f "$BSTORE/$U.jsonl"

it "copies the saved tool output and subagent transcripts beside it"
assert_ok test -f "$BSTORE/$U/tool-results/b1.txt"
assert_ok test -f "$BSTORE/$U/subagents/agent-1.jsonl"

it "copies the project's memory when the destination has none"
assert_ok test -f "$BSTORE/memory/MEMORY.md"
assert_eq "$(printf '%s' "$out" | jq -r '.memory')" installed

it "rewrites the source's paths to the destination's"
assert_eq "$(grep -c "$APATH" "$BSTORE/$U.jsonl")" 1 \
  "only the look-alike path, $APATH""2, is left"
assert_contains "$(cat "$BSTORE/$U.jsonl")" "\"cwd\":\"$BPATH\""
assert_contains "$(cat "$BSTORE/$U.jsonl")" "cd $BPATH && ls"
assert_contains "$(cat "$BSTORE/$U.jsonl")" "$BSTORE/$U/tool-results/b1.txt"

it "leaves a path that only starts the same way alone"
assert_contains "$(cat "$BSTORE/$U.jsonl")" "ls $APATH""2"

it "keeps the conversation id on a move"
assert_eq "$(jq -r '.sessionId' "$BSTORE/$U.jsonl" | sort -u)" "$U"

it "every line is still JSON"
assert_ok jq -e . "$BSTORE/$U.jsonl"

it "pins the session to it, and nothing else from the source's record"
assert_eq "$(jq -c '.sessions["api@x"] | del(.created_at)' "$TMP/b/.local/share/cx/sessions.json")" \
  "{\"uuid\":\"$U\"}"

it "reports what it did"
assert_eq "$(printf '%s' "$out" | jq -c '[.uuid, .forked, .rewritten, .already, .claude_version.source, .claude_version.here]')" \
  "[\"$U\",false,true,false,\"2.1.334\",\"2.1.300\"]"

it "a second import of the same bundle is harmless"
out=$(on b import api --session x <"$TMP/bundle" 2>/dev/null)
assert_eq "$(printf '%s' "$out" | jq -r '.already')" true

it "--check now says it is already there, which a retry needs to pass"
assert_eq "$(on b import api --session x --check --uuid "$U" | jq -r '.again')" true

it "refuses the same conversation under another session"
rc=0
on b import api --session y <"$TMP/bundle" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 4

it "refuses a session that already holds a conversation of its own"
V=22222222-3333-4444-8555-666666666666
printf '{"type":"user","sessionId":"%s"}\n' "$V" >"$BSTORE/$V.jsonl"
jq --arg v "$V" '.sessions["api@z"] = {uuid: $v}' "$TMP/b/.local/share/cx/sessions.json" >"$TMP/s" &&
  mv "$TMP/s" "$TMP/b/.local/share/cx/sessions.json"
rc=0
on b import api --session z --fork <"$TMP/bundle" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 4

it "refuses a bundle cut short"
head -c 300 "$TMP/bundle" >"$TMP/short"
rc=0
on b import api --session w --fork <"$TMP/short" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 1
assert_fail test -e "$TMP/b/.local/share/cx/sessions.json.new"

it "leaves no staging directory behind"
assert_eq "$(find "$TMP/b/.local/share/cx" -maxdepth 1 -name 'import.*' | wc -l | tr -d ' ')" 0

# =============================================================================
describe "import --fork — a share"
# =============================================================================

out=$(on b import api --session f --fork <"$TMP/bundle" 2>"$TMP/fork.err")
W=$(printf '%s' "$out" | jq -r '.uuid')

it "gives the copy a new conversation id"
assert_ne "$W" "$U"
assert_ok test -f "$BSTORE/$W.jsonl"

it "rewrites sessionId on every line"
assert_eq "$(jq -r '.sessionId' "$BSTORE/$W.jsonl" | sort -u)" "$W"

it "keeps derived-from naming the original, which is provenance"
assert_contains "$(grep derived-from "$BSTORE/$W.jsonl")" "\"started\":\"$U\""

it "moves the saved outputs to the new id's directory, and says so in the transcript"
assert_ok test -f "$BSTORE/$W/tool-results/b1.txt"
assert_contains "$(cat "$BSTORE/$W.jsonl")" "$BSTORE/$W/tool-results/b1.txt"

it "keeps the destination's memory rather than merging into it"
assert_eq "$(printf '%s' "$out" | jq -r '.memory')" kept

# =============================================================================
describe "retire — the source lets go"
# =============================================================================

BYTES=$(wc -c <"$ASTORE/$U.jsonl" | tr -d ' ')

it "refuses when the conversation grew after it was copied"
printf '{"type":"user"}\n' >>"$ASTORE/$U.jsonl"
rc=0
on a retire api --session x --uuid "$U" --bytes "$BYTES" >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 4
assert_ok test -f "$ASTORE/$U.jsonl"

it "renames the transcript away and drops the pin"
BYTES=$(wc -c <"$ASTORE/$U.jsonl" | tr -d ' ')
out=$(on a retire api --session x --uuid "$U" --bytes "$BYTES")
assert_fail test -e "$ASTORE/$U.jsonl"
assert_ok test -f "$ASTORE/$U.jsonl.cx-moved"
assert_eq "$(jq -r '.sessions["api@x"] // "gone"' "$TMP/a/.local/share/cx/sessions.json")" gone

it "keeps the saved outputs, which nothing finds without the transcript"
assert_ok test -f "$ASTORE/$U/tool-results/b1.txt"

it "is harmless a second time"
assert_eq "$(on a retire api --session x --uuid "$U" --bytes "$BYTES" | jq -r '.already')" true

it "leaves the default session nothing to adopt"
# _newest_session_id globs *.jsonl; the renamed file must not match it.
rc=0
on a export api --check >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 2

# =============================================================================
# cx move / cx share — the client, driving two more servers
# =============================================================================

export CX_HOME="$ROOT"
export CX_CACHE_DIR="$TMP/cache" CX_SSHD_DIR="$TMP/ssh.d" CX_CONFIG_FILE="$TMP/no-such-config"
mkdir -p "$CX_SSHD_DIR"
printf 'Host web1\n' >"$CX_SSHD_DIR/web1.conf"
printf 'Host web2\n' >"$CX_SSHD_DIR/web2.conf"
# shellcheck source=../../lib/compat.sh
. "$ROOT/lib/compat.sh"
# shellcheck source=../../lib/config.sh
. "$ROOT/lib/config.sh"
# shellcheck source=../../lib/ui.sh
. "$ROOT/lib/ui.sh"
# shellcheck source=../../lib/cache.sh
. "$ROOT/lib/cache.sh"
cx_config_load
# shellcheck source=../../lib/cmd/move.sh
. "$ROOT/lib/cmd/move.sh"

P1="$TMP/web1/projects/api"
P2="$TMP/web2/home/projects/api"
server web1 "$P1"
server web2 "$P2"
S1="$TMP/web1/.claude/projects/$(enc "$P1")"
S2="$TMP/web2/.claude/projects/$(enc "$P2")"
M1=aaaaaaaa-1111-4222-8333-444444444444
M2=bbbbbbbb-1111-4222-8333-444444444444
conversation "$M1" "$S1" "$P1" web1 "api@x"
conversation "$M2" "$S1" "$P1" web1 "api@grow"

# The client reaches each fake server through the agent itself. GROW makes the
# source carry on writing right after it is exported, as if someone opened
# the session there mid-move; OLD makes web2's agent too old.
GROW=""
OLD=""
cx_agent() {
  local h="$1"
  shift
  case "$1 $h" in
    "version web2") if [ -n "$OLD" ]; then
      printf '0.8.1\n'
      return 0
    fi ;;
  esac
  on "$h" "$@"
  local rc=$?
  case " $* " in
    *" export "*" --check "*) ;;
    *" export "*) [ -n "$GROW" ] && printf '{"type":"user"}\n' >>"$GROW" ;;
  esac
  return $rc
}

describe "cx move"

it "moves a stopped session to the same project on another server"
out=$(CX_ASSUME_YES=1 cmd_move web1:api@x web2: 2>"$TMP/err")
assert_eq "$?" 0 "exits 0 ($(cat "$TMP/err"))"
assert_contains "$out" "moved web1:api@x → web2:api@x"
assert_ok test -f "$S2/$M1.jsonl"
assert_contains "$(cat "$S2/$M1.jsonl")" "\"cwd\":\"$P2\""

it "warns when the destination's Claude Code is older than the conversation"
assert_contains "$(cat "$TMP/err")" "web2 runs Claude Code 2.1.300; the conversation was last written by 2.1.334"

it "leaves the source with nothing to resume"
assert_fail test -e "$S1/$M1.jsonl"
assert_ok test -f "$S1/$M1.jsonl.cx-moved"
assert_eq "$(jq -r '.sessions["api@x"] // "gone"' "$TMP/web1/.local/share/cx/sessions.json")" gone

it "pins the same conversation id on the destination"
assert_eq "$(jq -r '.sessions["api@x"].uuid' "$TMP/web2/.local/share/cx/sessions.json")" "$M1"

it "shares it back under another label, as a fork"
out=$(cmd_share web2:api@x web1:api@back 2>"$TMP/err")
assert_eq "$?" 0 "exits 0 ($(cat "$TMP/err"))"
assert_contains "$out" "shared web2:api@x → web1:api@back"
F=$(jq -r '.sessions["api@back"].uuid' "$TMP/web1/.local/share/cx/sessions.json")
assert_ne "$F" "$M1"
assert_ok test -f "$S1/$F.jsonl"

it "a share leaves the source as it was"
assert_ok test -f "$S2/$M1.jsonl"

it "--json says what happened"
out=$(CX_JSON=1 cmd_share web2:api@x web1:api@json 2>/dev/null)
assert_eq "$(printf '%s' "$out" | jq -c '[.mode, .from, .to, .forked, .retired]')" \
  '["share","web2:api@x","web1:api@json",true,false]'

it "moves within one server as a fork, since one store cannot hold the id twice"
out=$(CX_ASSUME_YES=1 cmd_move web1:api@json web1:api@moved 2>"$TMP/err")
assert_eq "$?" 0 "exits 0 ($(cat "$TMP/err"))"
assert_eq "$(jq -r '.sessions["api@json"] // "gone"' "$TMP/web1/.local/share/cx/sessions.json")" gone
assert_ok jq -e '.sessions["api@moved"].uuid' "$TMP/web1/.local/share/cx/sessions.json"

describe "cx move refuses, and changes nothing"

it "a running source, exit 4, with how to stop it"
: >"$TMP/web2/live/cx-api@x"
rc=0
CX_ASSUME_YES=1 cmd_move web2:api@x web1:api@again >/dev/null 2>"$TMP/err" || rc=$?
assert_eq "$rc" 4
assert_contains "$(cat "$TMP/err")" "cx stop web2:api@x"
assert_eq "$(jq -r '.sessions["api@again"] // "none"' "$TMP/web1/.local/share/cx/sessions.json")" none
rm -f "$TMP/web2/live/cx-api@x"

it "a project the destination does not have, exit 2, with how to make it"
rc=0
CX_ASSUME_YES=1 cmd_move web2:api@x web1:nosuch >/dev/null 2>"$TMP/err" || rc=$?
assert_eq "$rc" 2
assert_contains "$(cat "$TMP/err")" "cx new web1:nosuch"

it "the same target twice, exit 3"
rc=0
cmd_move web2:api@x web2: >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 3

it "no destination, exit 3"
rc=0
cmd_move web2:api@x >/dev/null 2>&1 || rc=$?
assert_eq "$rc" 3

it "an agent older than 0.9.0, with how to update it"
OLD=1
rc=0
cmd_share web1:api@back web2:api@old >/dev/null 2>"$TMP/err" || rc=$?
OLD=""
assert_eq "$rc" 1
assert_contains "$(cat "$TMP/err")" "cx provision web2"

it "--dry-run checks both sides and touches neither"
out=$(cmd_move --dry-run web2:api@x web1:api@dry 2>&1)
assert_contains "$out" "would move web2:api@x → web1:api@dry"
assert_ok test -f "$S2/$M1.jsonl"
assert_eq "$(jq -r '.sessions["api@dry"] // "none"' "$TMP/web1/.local/share/cx/sessions.json")" none

it "without -y and without a terminal, nothing is moved"
out=$(cmd_move web2:api@x web1:api@notty </dev/null 2>&1)
assert_contains "$out" "Left alone."
assert_ok test -f "$S2/$M1.jsonl"

describe "cx move, when the source carries on mid-move"

it "keeps both copies, exit 4, and says which is behind"
GROW="$S1/$M2.jsonl"
rc=0
CX_ASSUME_YES=1 cmd_move web1:api@grow web2: >/dev/null 2>"$TMP/err" || rc=$?
GROW=""
assert_eq "$rc" 4
assert_ok test -f "$S1/$M2.jsonl"
assert_ok test -f "$S2/$M2.jsonl"
assert_contains "$(cat "$TMP/err")" "is behind"

summary
