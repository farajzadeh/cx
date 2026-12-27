#!/usr/bin/env bash
# Unit tests for `cx doctor`'s server lines, with ssh stubbed.

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
# shellcheck source=../harness.sh
. "$ROOT/test/harness.sh"

export CX_HOME="$ROOT" CX_VERSION="$CX_VERSION_EXPECTED"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/cx-doctor.XXXXXX")
trap 'rm -rf "$TMP"' EXIT
export CX_CACHE_DIR="$TMP/cache" CX_SSHD_DIR="$TMP/ssh.d"
export CX_CONFIG_FILE="$TMP/no-such-config"
mkdir -p "$CX_SSHD_DIR"
for _h in web1 web2 web3; do printf 'Host %s\n' "$_h" >"$CX_SSHD_DIR/$_h.conf"; done

# shellcheck source=../../lib/compat.sh
. "$ROOT/lib/compat.sh"
# shellcheck source=../../lib/config.sh
. "$ROOT/lib/config.sh"
# shellcheck source=../../lib/ui.sh
. "$ROOT/lib/ui.sh"
# shellcheck source=../../lib/cache.sh
. "$ROOT/lib/cache.sh"
cx_config_load
# shellcheck source=../../lib/cmd/doctor.sh
. "$ROOT/lib/cmd/doctor.sh"

# ssh reads stdin whether or not the far side wants it. web1's agent is this
# version, web2's is older, and nobody has signed in on web3.
cx_probe() {
  cat >/dev/null
  printf 'ok'
}
cx_agent() {
  local ver="$CX_VERSION" signed=true
  cat >/dev/null
  case "$1" in web2) ver=0.0.1 ;; web3) signed=false ;; esac
  printf '{"agent_version":"%s","claude":{"installed":true,"logged_in":%s}}\n' "$ver" "$signed"
}

OUT=$(cmd_doctor 2>/dev/null </dev/null)

describe "cx doctor — every server"

it "checks each one, though ssh reads stdin"
assert_eq "$(printf '%s\n' "$OUT" | grep -c '^  web[123] ')" 3

# cx Studio reads these words off the server's line.
it "says a server is signed in"
assert_contains "$(printf '%s\n' "$OUT" | grep web1)" "agent $CX_VERSION, signed in"
it "...and says so when its agent is another version"
assert_contains "$(printf '%s\n' "$OUT" | grep web2)" "agent 0.0.1, signed in (client is $CX_VERSION)"
it "...and when it is not"
assert_contains "$(printf '%s\n' "$OUT" | grep web3)" "not signed in"

summary
