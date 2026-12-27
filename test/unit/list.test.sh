#!/usr/bin/env bash
# Unit tests for `cx-agent list`: the facts it derives for each project and
# worktree, and that deriving them does not cost a process for each one.
#
# The second half is why this file exists. The list once ran stat for every
# conversation and a dozen processes for every worktree; with 6,800 and 269 of
# them it took over a minute, and everything that asks for a list timed out.

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
# shellcheck source=../harness.sh
. "$ROOT/test/harness.sh"

TMP=$(mktemp -d "${TMPDIR:-/tmp}/cx-list.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
TMP=$(cd "$TMP" && pwd -P)
export CX_DATA_DIR="$TMP/data" CX_CLAUDE_DIR="$TMP/claude"
export CX_REGISTRY="$TMP/data/projects.json" CX_SESSIONS="$TMP/data/sessions.json"
export CX_GOALS="$TMP/data/goals.json" CX_STATE_DIR="$TMP/data/state"
export CX_AGENT_NO_MAIN=1
mkdir -p "$CX_DATA_DIR" "$CX_CLAUDE_DIR/projects"

# shellcheck source=../../server/cx-agent
. "$ROOT/server/cx-agent"
set +eu

if ! have jq || ! have git; then
  describe "list"
  it "needs jq and git"
  skip "jq or git unavailable"
  summary
  exit $?
fi

export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

# The machine running the tests may have real sessions; these are ours.
tmux() {
  [ "$1" = list-sessions ] || return 1
  printf '%s\n' "${CX_TMUX_PREFIX}my_app" "${CX_TMUX_PREFIX}my_app/ahead" \
    "${CX_TMUX_PREFIX}my_app/ahead@review" "${CX_TMUX_PREFIX}my_app-other"
}

# conversations PATH UUID... — files in the store for the directory PATH.
conversations() {
  local d u
  d=$(_session_dir "$1")
  shift
  mkdir -p "$d"
  for u in "$@"; do : >"$d/$u.jsonl"; done
}

APP="$TMP/p/my.app" WT="$TMP/p/.worktrees/my.app"
mkdir -p "$APP" "$TMP/p/plain"
git -C "$APP" init -q
git -C "$APP" symbolic-ref HEAD refs/heads/main
git -C "$APP" commit -q --allow-empty -m one
git -C "$APP" worktree add -q -b feature/a "$WT/merged" 2>/dev/null
git -C "$APP" worktree add -q -b feature/ab "$WT/ahead" 2>/dev/null
git -C "$WT/ahead" commit -q --allow-empty -m two
: >"$WT/ahead/untracked"
git -C "$APP" worktree add -q --detach "$WT/detached" 2>/dev/null
git -C "$APP" worktree add -q -b gone "$WT/gone" 2>/dev/null
mv "$WT/gone" "$TMP/moved-away"
conversations "$APP" u1 u2
conversations "$WT/ahead" u3
touch -t 203001020304 "$(_session_dir "$APP")/u1.jsonl"
jq -n --arg p "$TMP/p" '{version: 1, root: $p, projects: [
  {name: "my.app", path: ($p + "/my.app")},
  {name: "plain", path: ($p + "/plain")},
  {name: "nopath"}]}' >"$CX_REGISTRY"

OUT=$(cmd_list --git 2>/dev/null)
project() { jq -c --arg n "$1" ".projects[] | select(.name == \$n) | $2" <<<"$OUT"; }
worktree() {
  jq -c --arg n "$1" ".projects[0].worktrees[] | select(.name == \$n) | $2" <<<"$OUT"
}

describe "list — what it says about a project"

it "gives the branch, the conversations and the live sessions"
assert_eq "$(project my.app '[.branch, .dirty, .sessions, .tmux_count]')" '["main",false,2,1]'

it "takes last_active from the newest conversation"
assert_eq "$(project my.app .last_active)" "$(_mtime "$(_session_dir "$APP")/u1.jsonl")"

it "has no branch for a directory that is not a repository, and zero history"
assert_eq "$(project plain '[.branch, .sessions, .last_active]')" '[null,0,null]'

it "says nothing about a project without a path"
assert_eq "$(project nopath '[.branch, .sessions]')" '[null,null]'

describe "list — what it says about a worktree"

it "knows a branch with work the project lacks"
assert_eq "$(worktree ahead '[.branch, .dirty, .sessions, .tmux_count, .merged]')" \
  '["feature/ab",true,1,2,false]'

it "knows a merged branch, though another's name begins with it"
assert_eq "$(worktree merged '[.branch, .dirty, .sessions, .merged]')" '["feature/a",false,0,true]'

it "names a detached worktree by its commit"
assert_eq "$(worktree detached '[.branch, .merged]')" \
  "[\"$(git -C "$APP" rev-parse --short HEAD)\",false]"

it "has no branch for a worktree whose directory is gone"
assert_eq "$(worktree gone '[.branch, .dirty]')" '[null,null]'

describe "list — the newest conversation"

it "is the one touched last, not the last by name"
assert_eq "$(_newest_session_id "$APP")" u1

it "is nothing where there is no history"
mkdir -p "$(_session_dir "$TMP/p/plain")"
assert_fail _newest_session_id "$TMP/p/plain"

it "is the same without a stat to ask"
assert_eq "$(_STAT=none && _newest_session_id "$APP")" u1

describe "list — what it costs"

# A PATH of wrappers that note each start.
mkdir -p "$TMP/bin"
for c in git stat awk tr sed jq; do
  printf '#!/bin/sh\necho %s >>"%s"\nexec "%s" "$@"\n' "$c" "$TMP/starts" "$(command -v "$c")" >"$TMP/bin/$c"
  chmod +x "$TMP/bin/$c"
done
starts() {
  : >"$TMP/starts"
  (PATH="$TMP/bin:$PATH" && hash -r && cmd_list) >/dev/null 2>&1
  wc -l <"$TMP/starts" | tr -d ' '
}

it "starts no more processes for more conversations and worktrees"
BEFORE=$(starts)
i=0
while [ "$i" -lt 12 ]; do
  i=$((i + 1))
  git -C "$APP" worktree add -q -b "more$i" "$WT/more$i" 2>/dev/null
  conversations "$WT/more$i" a b c
done
assert_eq "$(starts)" "$BEFORE"

it "and the count is a real one"
assert_ok test "$BEFORE" -gt 5

summary
