#!/usr/bin/env bash
# Integration: cx move and cx share between two real SSH servers.
#
# The conversation is written by hand in Claude Code's layout (Claude is a
# stub here) and carried over real ssh, through the client, by the real agent
# on each node. The destination keeps its projects under a different root, so
# the paths inside the conversation have to be rewritten on the way.

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
# shellcheck source=../harness.sh
. "$ROOT/test/harness.sh"
# shellcheck source=lib/nodes.sh
. "$ROOT/test/integration/lib/nodes.sh"

if ! command -v docker >/dev/null 2>&1 || ! docker info >/dev/null 2>&1; then
  describe "move integration"
  it "requires Docker"
  skip "docker unavailable"
  summary
  exit $?
fi

nodes_build || {
  describe "move integration"
  it "builds the node image"
  _t_no "$_T_NAME" "docker build failed"
  summary
  exit 1
}

HOME_DIR=$(nodes_env)
trap 'nodes_cleanup "$HOME_DIR"' EXIT

P1=$(nodes_start web1 "$HOME_DIR") && P2=$(nodes_start web2 "$HOME_DIR") || {
  describe "move integration"
  it "starts two nodes"
  _t_no "$_T_NAME" "failed"
  summary
  exit 1
}
nodes_add_host "$HOME_DIR" cx-test-web1 "$P1"
nodes_add_host "$HOME_DIR" cx-test-web2 "$P2"
cx_run "$HOME_DIR" provision cx-test-web1 >/dev/null 2>&1
cx_run "$HOME_DIR" provision cx-test-web2 >/dev/null 2>&1
cx_run "$HOME_DIR" new cx-test-web1:api >/dev/null 2>&1
cx_run "$HOME_DIR" new cx-test-web2:api --root work >/dev/null 2>&1

on() { docker exec "${CX_NODE_PREFIX}$1" su - cxuser -c "$2" 2>&1; }

U=7e1fbf4d-62c3-4cb6-8b3f-640ee4ec8bf3
SRC=/home/cxuser/projects/api
DST=/home/cxuser/work/api
SSTORE=/home/cxuser/.claude/projects/-home-cxuser-projects-api
DSTORE=/home/cxuser/.claude/projects/-home-cxuser-work-api

# A conversation in the project's default session, never pinned: cx adopts
# it the way the first cx open would.
on web1 "mkdir -p $SSTORE/$U/tool-results && cd $SSTORE &&
  printf '%s\n' '{\"type\":\"user\",\"sessionId\":\"$U\",\"cwd\":\"$SRC\",\"version\":\"2.1.334\",\"message\":{\"role\":\"user\",\"content\":\"hi\"}}' \
    '{\"type\":\"user\",\"sessionId\":\"$U\",\"cwd\":\"$SRC\",\"message\":{\"role\":\"user\",\"content\":\"saved to: $SSTORE/$U/tool-results/b1.txt\"}}' \
    '{\"type\":\"assistant\",\"sessionId\":\"$U\",\"cwd\":\"$SRC\",\"message\":{\"role\":\"assistant\",\"stop_reason\":\"end_turn\",\"content\":[]}}' \
    >$U.jsonl && echo saved >$U/tool-results/b1.txt" >/dev/null

describe "cx move between two servers"

it "--dry-run reaches both and changes nothing"
out=$(cx_run "$HOME_DIR" move --dry-run cx-test-web1:api cx-test-web2: 2>&1)
assert_contains "$out" "would move cx-test-web1:api → cx-test-web2:api"
assert_eq "$(on web2 "test -e $DSTORE/$U.jsonl && echo yes || echo no")" no

it "moves the conversation"
out=$(cx_run "$HOME_DIR" -y move cx-test-web1:api cx-test-web2: 2>&1)
assert_contains "$out" "moved cx-test-web1:api → cx-test-web2:api"

it "puts it where Claude looks for the destination's directory"
assert_eq "$(on web2 "test -f $DSTORE/$U.jsonl && test -f $DSTORE/$U/tool-results/b1.txt && echo yes")" yes

it "rewrites the directory and the saved output's path"
assert_eq "$(on web2 "grep -c '\"cwd\":\"$DST\"' $DSTORE/$U.jsonl")" 3
assert_eq "$(on web2 "grep -c '$DSTORE/$U/tool-results/b1.txt' $DSTORE/$U.jsonl")" 1
assert_eq "$(on web2 "grep -c '$SRC' $DSTORE/$U.jsonl")" 0

it "renames the source's copy away"
assert_eq "$(on web1 "ls $SSTORE")" "$U
$U.jsonl.cx-moved"

it "cx peek sees the session on the destination"
assert_contains "$(cx_run "$HOME_DIR" --json peek cx-test-web2:api 2>/dev/null)" "$U"

describe "cx share back"

it "gives the source a fork with its own id"
out=$(cx_run "$HOME_DIR" --json share cx-test-web2:api cx-test-web1:api@copy 2>/dev/null)
W=$(printf '%s' "$out" | jq -r '.uuid')
assert_ne "$W" "$U"
assert_eq "$(on web1 "test -f $SSTORE/$W.jsonl && test -f $SSTORE/$W/tool-results/b1.txt && echo yes")" yes
assert_eq "$(on web1 "grep -c '\"cwd\":\"$SRC\"' $SSTORE/$W.jsonl")" 3

it "and leaves the destination's as it was"
assert_eq "$(on web2 "test -f $DSTORE/$U.jsonl && echo yes")" yes

summary
