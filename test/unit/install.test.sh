#!/usr/bin/env bash
# Unit tests for install.sh.
#
# install.sh cannot source lib/compat.sh (it runs before the repo exists), so
# it carries its own copy of version_ge. These tests exist specifically to
# catch the two copies drifting apart.

ROOT="$(cd "$(dirname "$0")/../.." && pwd -P)"
# shellcheck source=../harness.sh
. "$ROOT/test/harness.sh"

CX_INSTALL_LIB_ONLY=1
export CX_INSTALL_LIB_ONLY
# shellcheck source=../../install.sh
. "$ROOT/install.sh"

describe "install.sh version_ge (must match lib/compat.sh)"

it "accepts equal versions"
assert_ok version_ge 3.2 3.2

it "accepts bash's suffixed version against the 3.2 floor"
assert_ok version_ge "3.2.57(1)-release" 3.2

it "accepts OpenSSH's portable suffix against the 7.3 floor"
assert_ok version_ge 9.6p1 7.3

it "rejects OpenSSH 7.2, which predates ssh_config Include"
assert_fail version_ge 7.2 7.3

it "compares numerically rather than lexically (7.10 >= 7.9)"
assert_ok version_ge 7.10 7.9

describe "install.sh agrees with lib/compat.sh"

# Load the real shim under a different name and compare on a matrix of cases.
# Drift between these two implementations would mean install.sh admits a
# machine that cx itself then fails on, or vice versa.
_compat_ge() (
  # shellcheck source=../../lib/compat.sh
  . "$ROOT/lib/compat.sh"
  cx_version_ge "$1" "$2"
)

for case_pair in \
  "3.2:3.2" "3.1:3.2" "5.2.21:3.2" "3.2.57(1)-release:3.2" \
  "7.3:7.3" "7.2:7.3" "9.6p1:7.3" "7.10:7.9" "10.0:9.9" "1.7.1:1.6"; do
  _a="${case_pair%%:*}"
  _b="${case_pair##*:}"
  if version_ge "$_a" "$_b"; then _r1=y; else _r1=n; fi
  if _compat_ge "$_a" "$_b"; then _r2=y; else _r2=n; fi
  it "both agree on '$_a' >= '$_b'"
  assert_eq "$_r1" "$_r2"
done

describe "install_hint"

it "renders an apt command when apt-get is the package manager"
_out=$(detect_pm() { echo apt-get; } && install_hint jq)
assert_contains "$_out" 'apt-get install'

it "renders a brew command on macOS with Homebrew present"
_out=$(detect_pm() { echo brew; } && install_hint jq)
assert_eq "$_out" 'brew install jq'

it "tells macOS users without Homebrew how to get it"
_out=$(detect_pm() { echo none-macos; } && install_hint jq)
assert_contains "$_out" 'brew.sh'

it "degrades to generic advice on an unrecognised package manager"
_out=$(detect_pm() { echo none; } && install_hint jq)
assert_contains "$_out" 'package manager'

describe "exit code constants are the documented contract"

it "0 means ready"
assert_eq "$EXIT_OK" 0
it "1 means a required dependency is missing"
assert_eq "$EXIT_MISSING_REQUIRED" 1
it "2 means only optional dependencies are missing"
assert_eq "$EXIT_MISSING_OPTIONAL" 2
it "3 means unsupported platform"
assert_eq "$EXIT_UNSUPPORTED" 3

describe "detect_os"

it "recognises this machine"
case "$(detect_os)" in
  linux | macos | bsd | windows) _t_ok "$_T_NAME" ;;
  *) _t_no "$_T_NAME" "got: $(detect_os)" ;;
esac

describe "completions"

# A throwaway HOME: nothing here may touch the real ~/.oh-my-zsh or
# ~/.local/share/bash-completion.
_ctmp=$(mktemp -d "${TMPDIR:-/tmp}/cx-inst.XXXXXX")
(
  HOME="$_ctmp/home"
  CX_SHARE="$HOME/.local/share/cx"
  unset XDG_DATA_HOME BASH_COMPLETION_USER_DIR ZSH ZSH_CUSTOM
  mkdir -p "$CX_SHARE/completions/omz/cx" "$HOME/.oh-my-zsh/custom"
  : >"$CX_SHARE/completions/cx.bash"
  : >"$HOME/.oh-my-zsh/oh-my-zsh.sh"
  install_completions >/dev/null
  install_completions >/dev/null # idempotent
  printf 'bash=%s\n' "$(readlink "$HOME/.local/share/bash-completion/completions/cx")"
  printf 'omz=%s\n' "$(readlink "$HOME/.oh-my-zsh/custom/plugins/cx")"
  SHELL=/bin/zsh
  printf 'zshrc=%s\n' "$(shell_lines | tr '\n' ' ')"
  uninstall_completions >/dev/null
  printf 'after=%s%s\n' "$(ls "$HOME/.local/share/bash-completion/completions")" \
    "$(ls "$HOME/.oh-my-zsh/custom/plugins")"
  # Someone's own file is never replaced.
  printf 'mine\n' >"$HOME/.local/share/bash-completion/completions/cx"
  install_completions >/dev/null
  printf 'own=%s\n' "$(cat "$HOME/.local/share/bash-completion/completions/cx")"
  uninstall_completions >/dev/null
  printf 'kept=%s\n' "$(cat "$HOME/.local/share/bash-completion/completions/cx")"
) >"$_ctmp/out" 2>&1
_out=$(cat "$_ctmp/out")
rm -rf "$_ctmp"

it "links the bash completion where bash-completion loads it on demand"
assert_contains "$_out" "bash=$_ctmp/home/.local/share/cx/completions/cx.bash"
it "links the oh-my-zsh plugin into the custom plugins directory"
assert_contains "$_out" "omz=$_ctmp/home/.local/share/cx/completions/omz/cx"
it "does not also source cx.zsh from ~/.zshrc when oh-my-zsh has the plugin"
assert_contains "$_out" "plugins=(...)"
assert_not_contains "$_out" "cx.zsh"
it "uninstall removes both links"
assert_contains "$_out" "after="$'\n'"own="
it "never replaces a file that is not its own"
assert_contains "$_out" "own=mine"
it "and never removes one"
assert_contains "$_out" "kept=mine"

describe "install_tree"

# A source tree with the shape of the repository, copied into a throwaway
# CX_SHARE. The demo GIFs live under docs/, which ships; they must not.
_itmp=$(mktemp -d "${TMPDIR:-/tmp}/cx-inst.XXXXXX")
(
  _isrc="$_itmp/src"
  mkdir -p "$_isrc/bin" "$_isrc/lib" "$_isrc/server" "$_isrc/completions" \
    "$_isrc/docs/media" "$_isrc/docs/demo/tapes" "$_isrc/test"
  : >"$_isrc/bin/cx"
  : >"$_isrc/config.example"
  : >"$_isrc/docs/cx-driver.agent.md"
  : >"$_isrc/docs/media/hero.gif"
  : >"$_isrc/docs/demo/record.sh"
  : >"$_isrc/test/run.sh"
  CX_SHARE="$_itmp/share"
  script_dir() { printf '%s' "$_isrc"; }
  install_tree >/dev/null
  cd "$CX_SHARE" && find . -type f | sort
) >"$_itmp/out" 2>&1
_out=$(cat "$_itmp/out")
rm -rf "$_itmp"

it "ships the docs a user needs"
assert_contains "$_out" "./docs/cx-driver.agent.md"
it "does not ship the demo GIFs"
assert_not_contains "$_out" "docs/media"
it "does not ship the pipeline that records them"
assert_not_contains "$_out" "docs/demo"
it "does not ship the tests"
assert_not_contains "$_out" "./test/"

describe "install_web: the cx web server from the release"

# A release on disk, served as file://, so this needs no network: the binary
# for this machine and a SHA256SUMS naming it.
_wtmp=$(mktemp -d "${TMPDIR:-/tmp}/cx-instweb.XXXXXX")
_wname=$(web_platform) || _wname=""
if [ -z "$_wname" ] || ! sha256_of /dev/null >/dev/null 2>&1 || ! have curl; then
  printf '  (skipped: no release platform, sha256 tool or curl here)\n'
else
  web_run() {
    (
      # shellcheck disable=SC2034  # read by install_web
      CX_SHARE="$_wtmp/share" CX_RELEASE_URL="file://$_wtmp/rel" NO_COLOR=1
      install_web
      if [ -x "$CX_SHARE/web/bin/cx-web" ]; then echo "installed=$("$CX_SHARE/web/bin/cx-web" --version)"; fi
    ) 2>&1
  }
  mkdir -p "$_wtmp/share/bin" "$_wtmp/share/web" "$_wtmp/rel/v9.9.9"
  printf 'CX_VERSION="9.9.9"\n' >"$_wtmp/share/bin/cx"
  printf '#!/bin/sh\necho 9.9.9\n' >"$_wtmp/rel/v9.9.9/$_wname"
  printf '%s  %s\n' "$(sha256_of "$_wtmp/rel/v9.9.9/$_wname")" "$_wname" >"$_wtmp/rel/v9.9.9/SHA256SUMS"

  it "installs the binary for this machine when its checksum matches"
  assert_contains "$(web_run)" "installed=9.9.9"
  it "and leaves one already installed for this version alone"
  assert_contains "$(web_run)" "already installed"

  it "discards a download that does not match SHA256SUMS"
  rm -rf "$_wtmp/share/web/bin"
  printf '#!/bin/sh\necho tampered\n' >"$_wtmp/rel/v9.9.9/$_wname"
  _o=$(web_run)
  assert_contains "$_o" "did not match"
  assert_not_contains "$_o" "installed="

  it "is not an error when the release has no binary"
  rm -f "$_wtmp/rel/v9.9.9/$_wname"
  _o=$(web_run)
  assert_contains "$_o" "no release binary for 9.9.9"
  assert_not_contains "$_o" "installed="
fi
rm -rf "$_wtmp"

describe "install.sh — a server's own data shares the directory"

# A made-up repository rather than this one, so uncommitted files and the
# clone's history do not matter.
TMP=$(mktemp -d "${TMPDIR:-/tmp}/cx-instdata.XXXXXX") || exit 1
SRC="$TMP/src-repo"
mkdir -p "$SRC/bin" "$SRC/lib" "$SRC/server" "$SRC/completions" "$SRC/docs" "$SRC/test"
for _f in bin/cx lib/a.sh server/cx-agent completions/cx.bash config.example docs/a.md test/t.sh README.md; do
  printf 'new\n' >"$SRC/$_f"
done
have git && (cd "$SRC" && git init -q . && git checkout -q -b main && git add -A &&
  git -c user.name=t -c user.email=t@example.com commit -q -m one)

_share_saved=$CX_SHARE _url_saved=$CX_REPO_URL
CX_REPO_URL="$SRC"
# seed_data — what cx-agent keeps there
seed_data() {
  rm -rf "$CX_SHARE"
  mkdir -p "$CX_SHARE/state" "$CX_SHARE/chat"
  printf '{"projects":[]}\n' >"$CX_SHARE/projects.json"
  printf '{"sessions":{}}\n' >"$CX_SHARE/sessions.json"
  printf '{"goals":{}}\n' >"$CX_SHARE/goals.json"
  printf 'idle\n' >"$CX_SHARE/state/u1"
}
data_there() { (cd "$CX_SHARE" 2>/dev/null && cat projects.json sessions.json goals.json state/u1 2>/dev/null | wc -l | tr -d ' '); }

if ! have git; then
  printf '  (skipped: no git here)\n'
else
  CX_SHARE="$TMP/share-data"
  seed_data
  mkdir -p "$CX_SHARE/bin"
  printf 'old\n' >"$CX_SHARE/bin/cx"
  # script_dir finds no source next to a script read from a pipe.
  (
    script_dir() { return 1; }
    install_tree
  ) >/dev/null 2>&1
  it "curl | bash updates cx there"
  assert_eq "$(cat "$CX_SHARE/bin/cx")" new
  it "...and keeps the data"
  assert_eq "$(data_there)" 4
  it "...and copies a runtime, not the repository"
  assert_fail test -e "$CX_SHARE/test"

  _o=$(remove_tree && echo gone || echo kept)
  it "uninstall removes cx"
  assert_fail test -e "$CX_SHARE/bin"
  it "...keeps the data, and says so"
  assert_eq "$_o $(data_there)" "kept 4"

  CX_SHARE="$TMP/share-clone"
  (
    script_dir() { return 1; }
    install_tree
  ) >/dev/null 2>&1
  printf '{}\n' >"$CX_SHARE/projects.json"
  remove_tree || true
  it "uninstall of a git clone leaves only the data"
  assert_eq "$(ls -A "$CX_SHARE")" projects.json
  rm -f "$CX_SHARE/projects.json"
  mkdir -p "$CX_SHARE/bin"
  remove_tree || true
  it "and with no data, nothing at all"
  assert_fail test -e "$CX_SHARE"
fi
CX_SHARE=$_share_saved CX_REPO_URL=$_url_saved
rm -rf "$TMP"

summary
