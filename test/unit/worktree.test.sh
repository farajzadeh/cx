#!/usr/bin/env bash
# Unit tests for merged worktrees: the `merged` fact in list and worktree list,
# and `worktree rm --merged`, against real git repositories.
#
# `--merged` deletes directories, so what matters most is what it will not
# delete: a branch with a commit the project does not have, a worktree with
# uncommitted changes, a worktree with a session running in it. Each gets a
# fixture, and each must survive with a reason.

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
# shellcheck source=../harness.sh
. "$ROOT/test/harness.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/cx-worktree.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
export CX_DATA_DIR="$TMP/data" CX_CLAUDE_DIR="$TMP/claude"
export CX_REGISTRY="$TMP/data/projects.json" CX_SESSIONS="$TMP/data/sessions.json"
export CX_GOALS="$TMP/data/goals.json" CX_STATE_DIR="$TMP/data/state"
export CX_AGENT_NO_MAIN=1
mkdir -p "$CX_DATA_DIR"

# shellcheck source=../../server/cx-agent
. "$ROOT/server/cx-agent"
set +eu

if ! have jq || ! have git; then
  describe "merged worktrees"
  it "needs jq and git"
  skip "jq or git unavailable"
  summary
  exit $?
fi

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# No tmux here: the machine running the tests may have real sessions, and the
# one fixture that needs a running session gets it from _unit_sessions below.
have() {
  [ "$1" = tmux ] && return 1
  command -v "$1" >/dev/null 2>&1
}
LIVE_UNIT=""
_unit_sessions() { [ -n "$LIVE_UNIT" ] && [ "$1" = "$LIVE_UNIT" ] && printf 'cx-%s\n' "$1"; }

P="$TMP/projects/api"
W="$TMP/projects/.worktrees/api"
mkdir -p "$P" "$W"
g() { git -C "$1" "${@:2}" >/dev/null 2>&1; }
g "$P" init
g "$P" symbolic-ref HEAD refs/heads/main
printf 'one\n' >"$P/f"
g "$P" add f
g "$P" commit -m one

# landed: a commit that main then took in.
g "$P" worktree add -b landed "$W/landed"
printf 'landed\n' >"$W/landed/d"
g "$W/landed" add d
g "$W/landed" commit -m landed
g "$P" merge --ff-only landed

# wip: a commit main does not have.
g "$P" worktree add -b wip "$W/wip"
printf 'wip\n' >"$W/wip/w"
g "$W/wip" add w
g "$W/wip" commit -m wip

# fresh: made from main, nothing committed on it — nothing to lose.
g "$P" worktree add -b fresh "$W/fresh"

# dirty: merged, but with a change nobody committed.
g "$P" worktree add -b dirty "$W/dirty"
printf 'unsaved\n' >"$W/dirty/u"

# live: merged, with a session running in it.
g "$P" worktree add -b live "$W/live"

# chatty: merged, with a cx chat in it and nothing in tmux. gone: the same,
# but the chat died without giving its claim back.
g "$P" worktree add -b chatty "$W/chatty"
g "$P" worktree add -b gone "$W/gone"
mkdir -p "$CX_CHAT_DIR/u1" "$CX_CHAT_DIR/u2"
printf '%s\t%s\t/run\tapi/chatty@web\n' "$$" "$(_proc_start $$)" >"$CX_CHAT_DIR/u1/owner"
printf '999999\t1\t/run\tapi/gone\n' >"$CX_CHAT_DIR/u2/owner"

printf '{"version":1,"root":"%s","projects":[{"name":"api","path":"%s"}]}\n' "$TMP/projects" "$P" >"$CX_REGISTRY"

describe "merged — in cx-agent list"

LIST=$(cmd_list)
merged() { jq -r --arg n "$1" '.projects[0].worktrees[] | select(.name == $n) | .merged' <<<"$LIST"; }

it "calls a branch merged once the project's branch contains it"
assert_eq "$(merged landed)" true

it "does not call a branch with its own commits merged"
assert_eq "$(merged wip)" false

it "calls a branch with nothing on it merged, since removing it loses nothing"
assert_eq "$(merged fresh)" true

describe "merged — in cx-agent worktree list"

it "reports it there too"
assert_eq "$(_wt_list api | jq -r '.worktrees[] | select(.name == "wip") | .merged')" false

describe "worktree rm --merged"

LIVE_UNIT="api/live"
OUT=$(cmd_worktree rm api --merged 2>/dev/null)
RC=$?
kept_reason() { jq -r --arg n "$1" '.kept[] | select(.name == $n) | .reason' <<<"$OUT"; }

it "succeeds"
assert_eq "$RC" 0

it "removes what is merged, clean and idle"
assert_eq "$(jq -r '.removed | sort | join(",")' <<<"$OUT")" "fresh,gone,landed"

it "really removes those directories"
assert_fail test -d "$W/landed"

it "keeps their branches"
assert_ok git -C "$P" show-ref --verify --quiet refs/heads/landed

it "keeps a branch with commits the project does not have"
assert_contains "$(kept_reason wip)" "commits"

it "keeps a worktree with uncommitted changes"
assert_contains "$(kept_reason dirty)" "uncommitted"

it "keeps a worktree with a session running in it"
assert_contains "$(kept_reason live)" "running"

it "keeps a worktree with a cx chat in it, which tmux knows nothing about"
assert_contains "$(kept_reason chatty)" "chat"

it "leaves every kept directory where it was"
assert_ok test -d "$W/wip"

it "prints only JSON, so git's own chatter cannot corrupt it"
assert_ok jq -e . <<<"$OUT"

it "refuses --merged together with a worktree name"
(cmd_worktree rm api wip --merged) >/dev/null 2>&1
assert_eq "$?" 3

describe "worktree rm, one worktree with a chat in it"

ERR=$(cmd_worktree rm api chatty 2>&1 >/dev/null)
it "refuses, with a conflict"
(cmd_worktree rm api chatty) >/dev/null 2>&1
assert_eq "$?" 4

it "names the session the chat holds"
assert_contains "$ERR" "api/chatty@web"

it "refuses with --force too"
(cmd_worktree rm api chatty --force) >/dev/null 2>&1
assert_eq "$?" 4

it "leaves it there"
assert_ok test -d "$W/chatty"

it "is not held up by a chat in another worktree whose name starts the same"
g "$P" worktree add -b chat "$W/chat"
assert_eq "$(cmd_worktree rm api chat 2>/dev/null | jq -r .removed)" true

it "removes it once the chat has ended"
rm -rf "$CX_CHAT_DIR/u1"
assert_eq "$(cmd_worktree rm api chatty 2>/dev/null | jq -r .removed)" true

describe "worktree add — where a new branch starts"

O="$TMP/origin.git"
git clone -q --bare "$P" "$O"
g "$P" remote add origin "$O"
g "$P" fetch origin
g "$P" remote set-head origin main
# Someone else pushes: origin's main moves on, and this checkout has not heard.
git clone -q "$O" "$TMP/other" 2>/dev/null
g "$TMP/other" commit --allow-empty -m theirs
g "$TMP/other" push origin main
NEW=$(git -C "$O" rev-parse main)
OLD=$(git -C "$P" rev-parse main)
at() { git -C "$W/$1" rev-parse HEAD 2>/dev/null; }
add() {
  ERR=$(cmd_worktree add api "$@" 2>&1 >"$TMP/out")
  OUT=$(cat "$TMP/out")
}

add a1
it "starts at origin's newest commit, not at the local branch"
assert_eq "$(at a1)" "$NEW"

it "leaves the project's own branch alone"
assert_eq "$(git -C "$P" rev-parse main)" "$OLD"

it "says where it started"
assert_eq "$(jq -r '"\(.from) \(.fetched)"' <<<"$OUT")" "origin/main true"

it "gives the branch no upstream, so a plain push cannot go to main"
assert_fail git -C "$W/a1" rev-parse --abbrev-ref '@{upstream}'

add a2 --from main
it "--from still means exactly what it says"
assert_eq "$(at a2)" "$OLD"

add a3 --from HEAD
it "--from HEAD is the project's own checkout"
assert_eq "$(at a3)" "$OLD"

g "$P" commit --allow-empty -m mine
add a4
it "mentions commits that were never pushed"
assert_contains "$ERR" "--from HEAD"

g "$P" branch kept "$OLD"
add kept
it "checks out a branch that already exists as it is"
assert_eq "$(at kept)" "$OLD"

g "$P" symbolic-ref -d refs/remotes/origin/HEAD
add a5
it "finds the default branch when origin/HEAD was never recorded"
assert_eq "$(at a5)" "$NEW"

g "$P" remote set-url origin "$TMP/nowhere.git"
add a6
it "falls back to what was last fetched when origin does not answer"
assert_eq "$(at a6) $(jq -r .fetched <<<"$OUT")" "$NEW false"

it "and says so"
assert_contains "$ERR" "could not fetch"

# An origin that never answers: ssh is replaced by something that hangs.
g "$P" remote set-url origin ssh://nowhere/x.git
printf '#!/bin/sh\nexec sleep 60\n' >"$TMP/hang"
chmod +x "$TMP/hang"
T0=$SECONDS
GIT_SSH="$TMP/hang" GIT_SSH_VARIANT=simple CX_FETCH_TIMEOUT=1 add a7
it "does not wait forever for one that hangs"
assert_eq "$([ $((SECONDS - T0)) -lt 30 ] && at a7)" "$NEW"

g "$P" remote remove origin
add a8
it "uses HEAD where there is no origin"
assert_eq "$(at a8) $(jq -r '"\(.from) \(.fetched)"' <<<"$OUT")" "$(git -C "$P" rev-parse HEAD) HEAD null"

summary
