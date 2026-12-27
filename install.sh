#!/usr/bin/env bash
# install.sh — installer for the cx client.
#
#   curl -fsSL https://raw.githubusercontent.com/farajzadeh/cx/main/install.sh | bash
#   git clone https://github.com/farajzadeh/cx && cd cx && ./install.sh
#
# STANDALONE BY NECESSITY: this runs before the repo exists on the machine, so
# it cannot source lib/compat.sh. The small amount of duplicated portability
# logic below is the price of a working one-liner install, and is kept minimal.
#
# Targets bash 3.2 (macOS's default) — see docs/ARCHITECTURE.md.

# Re-exec under bash if invoked as `sh install.sh`.
# shellcheck disable=SC2128
if [ -z "${BASH_VERSION:-}" ]; then
  exec bash "$0" "$@"
fi

set -u

# ---------------------------------------------------------------------------
# Constants
# ---------------------------------------------------------------------------

CX_REPO_URL="${CX_REPO_URL:-https://github.com/farajzadeh/cx}"
CX_REPO_BRANCH="${CX_REPO_BRANCH:-main}"

MIN_BASH=3.2
MIN_SSH=7.3 # 7.3 introduced `Include` in ssh_config

# Exit codes — stable and documented, so `install.sh --check` is usable inside
# someone else's provisioning script.
EXIT_OK=0
EXIT_MISSING_REQUIRED=1
EXIT_MISSING_OPTIONAL=2
EXIT_UNSUPPORTED=3

# ---------------------------------------------------------------------------
# Output
# ---------------------------------------------------------------------------

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
  C_RESET=$(printf '\033[0m')
  C_BOLD=$(printf '\033[1m')
  C_DIM=$(printf '\033[2m')
  C_RED=$(printf '\033[31m')
  C_GREEN=$(printf '\033[32m')
  C_YELLOW=$(printf '\033[33m')
  C_CYAN=$(printf '\033[36m')
else
  C_RESET='' C_BOLD='' C_DIM='' C_RED='' C_GREEN='' C_YELLOW='' C_CYAN=''
fi

say() { printf '%s\n' "$*"; }
hdr() { printf '\n%s%s%s\n' "$C_BOLD" "$*" "$C_RESET"; }
err() { printf '%s✗%s %s\n' "$C_RED" "$C_RESET" "$*" >&2; }
note() { printf '%s%s%s\n' "$C_DIM" "$*" "$C_RESET"; }

# row STATUS NAME VALUE [HINT]
# STATUS: ok | miss | opt | info
row() {
  local status="$1" name="$2" value="$3" hint="${4:-}" mark color
  case "$status" in
    ok) mark='✓' color="$C_GREEN" ;;
    miss) mark='✗' color="$C_RED" ;;
    opt) mark='-' color="$C_YELLOW" ;;
    *) mark=' ' color="$C_DIM" ;;
  esac
  printf '  %s%s%s %-14s %s%s%s\n' \
    "$color" "$mark" "$C_RESET" "$name" "$C_DIM" "$value" "$C_RESET"
  if [ -n "$hint" ]; then
    printf '      %s→ %s%s\n' "$C_CYAN" "$hint" "$C_RESET"
  fi
}

# ---------------------------------------------------------------------------
# Portability helpers (minimal duplicates of lib/compat.sh)
# ---------------------------------------------------------------------------

have() { command -v "$1" >/dev/null 2>&1; }

# version_ge A B — true if version A >= version B. Trims non-numeric suffixes
# so "3.2.57(1)-release" and "9.6p1" compare correctly.
version_ge() {
  local a="$1" b="$2" ai bi pair
  # shellcheck disable=SC2086
  set -- ${a//./ }
  local a1="${1:-0}" a2="${2:-0}" a3="${3:-0}"
  # shellcheck disable=SC2086
  set -- ${b//./ }
  local b1="${1:-0}" b2="${2:-0}" b3="${3:-0}"
  for pair in "$a1:$b1" "$a2:$b2" "$a3:$b3"; do
    ai=$(printf '%s' "${pair%%:*}" | sed 's/[^0-9].*$//')
    bi=$(printf '%s' "${pair##*:}" | sed 's/[^0-9].*$//')
    [ -n "$ai" ] || ai=0
    [ -n "$bi" ] || bi=0
    [ "$ai" -gt "$bi" ] && return 0
    [ "$ai" -lt "$bi" ] && return 1
  done
  return 0
}

detect_os() {
  case "$(uname -s 2>/dev/null)" in
    Linux*) echo linux ;;
    Darwin*) echo macos ;;
    *BSD*) echo bsd ;;
    CYGWIN* | MINGW* | MSYS*) echo windows ;;
    *) echo unknown ;;
  esac
}

# detect_distro — a human label for the report, best effort only.
detect_distro() {
  if [ -r /etc/os-release ]; then
    # shellcheck disable=SC1091
    . /etc/os-release 2>/dev/null
    printf '%s %s' "${NAME:-linux}" "${VERSION_ID:-}"
  elif [ "$(detect_os)" = macos ]; then
    printf 'macOS %s' "$(sw_vers -productVersion 2>/dev/null || echo '')"
  else
    uname -sr 2>/dev/null
  fi
}

# detect_pm — the package manager, used to render an actionable fix command.
detect_pm() {
  if [ "$(detect_os)" = macos ]; then
    have brew && echo brew || echo none-macos
    return
  fi
  for pm in apt-get dnf yum pacman zypper apk; do
    have "$pm" && {
      echo "$pm"
      return
    }
  done
  echo none
}

# install_hint PACKAGE — how to install PACKAGE on this machine.
install_hint() {
  local pkg="$1"
  case "$(detect_pm)" in
    apt-get) echo "sudo apt-get install -y $pkg" ;;
    dnf) echo "sudo dnf install -y $pkg" ;;
    yum) echo "sudo yum install -y $pkg" ;;
    pacman) echo "sudo pacman -S --noconfirm $pkg" ;;
    zypper) echo "sudo zypper install -y $pkg" ;;
    apk) echo "sudo apk add $pkg" ;;
    brew) echo "brew install $pkg" ;;
    none-macos) echo "install Homebrew (https://brew.sh), then: brew install $pkg" ;;
    *) echo "install '$pkg' with your package manager" ;;
  esac
}

# Version extractors. Each tool reports its version differently, and ssh
# writes to stderr rather than stdout.
ver_bash() { printf '%s' "${BASH_VERSION%%(*}"; }
ver_ssh() { ssh -V 2>&1 | sed -n 's/^OpenSSH_\([0-9][^ ,]*\).*/\1/p' | head -1; }
ver_jq() { jq --version 2>/dev/null | sed 's/^jq-//'; }
ver_git() { git --version 2>/dev/null | sed -n 's/^git version \([0-9.]*\).*/\1/p'; }

# ---------------------------------------------------------------------------
# Requirement check
# ---------------------------------------------------------------------------

MISSING_REQUIRED=0
MISSING_OPTIONAL=0

check_requirements() {
  local os distro v

  os=$(detect_os)
  distro=$(detect_distro)

  hdr "System"
  row info "os" "$os${distro:+ ($distro)}"
  row info "arch" "$(uname -m 2>/dev/null || echo unknown)"
  row info "shell" "$(basename "${SHELL:-unknown}")"
  row info "package mgr" "$(detect_pm)"

  if [ "$os" = unknown ]; then
    hdr "Result"
    err "Unsupported platform: $(uname -s 2>/dev/null)"
    say "  cx targets Linux and macOS. Windows users: install under WSL."
    return "$EXIT_UNSUPPORTED"
  fi
  if [ "$os" = windows ]; then
    hdr "Result"
    err "Native Windows is not supported."
    say "  Install cx inside WSL instead: https://learn.microsoft.com/windows/wsl/install"
    return "$EXIT_UNSUPPORTED"
  fi

  hdr "Required"

  # bash — we are already running under it, so this can only fail on an
  # ancient system, but reporting it beats a confusing syntax error later.
  v=$(ver_bash)
  if version_ge "$v" "$MIN_BASH"; then
    row ok "bash" "$v"
  else
    row miss "bash" "$v (need >= $MIN_BASH)" "$(install_hint bash)"
    MISSING_REQUIRED=$((MISSING_REQUIRED + 1))
  fi

  # ssh — the version gate is real: `Include` in ssh_config landed in 7.3,
  # and cx's host management depends on it.
  if have ssh; then
    v=$(ver_ssh)
    if [ -z "$v" ]; then
      row ok "ssh" "present (version unreadable)"
    elif version_ge "$v" "$MIN_SSH"; then
      row ok "ssh" "$v"
    else
      row miss "ssh" "$v (need >= $MIN_SSH for Include)" "$(install_hint openssh-client)"
      MISSING_REQUIRED=$((MISSING_REQUIRED + 1))
    fi
  else
    row miss "ssh" "not found" "$(install_hint openssh-client)"
    MISSING_REQUIRED=$((MISSING_REQUIRED + 1))
  fi

  if have scp; then
    row ok "scp" "present"
  else
    row miss "scp" "not found" "$(install_hint openssh-client)"
    MISSING_REQUIRED=$((MISSING_REQUIRED + 1))
  fi

  # jq — the only dependency most users will not already have.
  if have jq; then
    row ok "jq" "$(ver_jq)"
  else
    row miss "jq" "not found" "$(install_hint jq)"
    MISSING_REQUIRED=$((MISSING_REQUIRED + 1))
  fi

  if have git; then
    row ok "git" "$(ver_git)"
  else
    row miss "git" "not found" "$(install_hint git)"
    MISSING_REQUIRED=$((MISSING_REQUIRED + 1))
  fi

  # POSIX text tools. Absent only on unusually stripped systems, but a clear
  # message here beats a mysterious failure inside a pipeline.
  local missing_posix=""
  for t in awk sed grep find; do
    have "$t" || missing_posix="$missing_posix $t"
  done
  if [ -z "$missing_posix" ]; then
    row ok "awk/sed/grep" "present"
  else
    row miss "posix tools" "missing:$missing_posix" "$(install_hint coreutils)"
    MISSING_REQUIRED=$((MISSING_REQUIRED + 1))
  fi

  hdr "Optional"

  if have code; then
    row ok "code" "present" ""
  else
    row opt "code" "not found" "cx code will be unavailable — https://code.visualstudio.com"
    MISSING_OPTIONAL=$((MISSING_OPTIONAL + 1))
  fi

  if have tmux; then
    row ok "tmux" "present (local; only servers need it)"
  else
    row opt "tmux" "not found" "not needed on this machine — cx provision installs it on servers"
  fi

  # Report the state of things install.sh will touch, so --check genuinely
  # previews the install rather than only listing dependencies.
  hdr "Install targets"
  local prefix="${CX_PREFIX:-$HOME/.local}"
  row info "tree" "$HOME/.local/share/cx$([ -d "$HOME/.local/share/cx" ] && echo ' (exists, will update)')"
  row info "shim" "$prefix/bin/cx$([ -e "$prefix/bin/cx" ] && echo ' (exists, will replace)')"
  row info "config" "$HOME/.config/cx/config$([ -e "$HOME/.config/cx/config" ] && echo ' (exists, will keep)')"
  row info "completion" "$(completion_preview "$(bash_completion_dir)/cx")"
  local omz
  if omz=$(omz_custom_dir); then
    row info "oh-my-zsh" "$(completion_preview "$omz/plugins/cx")"
  else
    row info "oh-my-zsh" "not found — zsh completion comes from the rc line"
  fi

  if [ -e "$HOME/.ssh/config" ]; then
    if grep -q 'cx/ssh.d' "$HOME/.ssh/config" 2>/dev/null; then
      row info "ssh Include" "already present"
    else
      row info "ssh Include" "will be added (backup taken first)"
    fi
  else
    # shellcheck disable=SC2088  # display text for the user, not a path to expand
    row info "ssh Include" "~/.ssh/config will be created (mode 600)"
  fi

  case ":$PATH:" in
    *":$prefix/bin:"*) row info "PATH" "$prefix/bin already on PATH" ;;
    *) row info "PATH" "$prefix/bin NOT on PATH — shell setup needed" ;;
  esac

  hdr "Result"
  if [ "$MISSING_REQUIRED" -gt 0 ]; then
    err "$MISSING_REQUIRED required dependency(ies) missing."
    say "  Install the items marked ✗ above, then re-run."
    return "$EXIT_MISSING_REQUIRED"
  fi
  if [ "$MISSING_OPTIONAL" -gt 0 ]; then
    printf '%s✓%s Ready to install. %d optional feature(s) unavailable.\n' \
      "$C_GREEN" "$C_RESET" "$MISSING_OPTIONAL"
    return "$EXIT_MISSING_OPTIONAL"
  fi
  printf '%s✓%s All requirements satisfied.\n' "$C_GREEN" "$C_RESET"
  return "$EXIT_OK"
}

# ---------------------------------------------------------------------------
# Install
# ---------------------------------------------------------------------------

CX_SHARE="$HOME/.local/share/cx"
CX_CONFIG_DIR="$HOME/.config/cx"
CX_SSHD_DIR="$CX_CONFIG_DIR/ssh.d"

# script_dir — where this installer lives, if it was run from a checkout.
# Empty when piped from curl, which is how we tell the two modes apart.
script_dir() {
  local d
  case "$0" in
    bash | sh | -bash | -sh | /dev/fd/*) return 1 ;; # piped from curl
  esac
  d=$(cd "$(dirname "$0")" 2>/dev/null && pwd -P) || return 1
  [ -f "$d/bin/cx" ] || return 1
  printf '%s' "$d"
}

confirm() {
  local prompt="$1"
  [ "$ASSUME_YES" = 1 ] && return 0
  # No TTY (curl | bash without -y) means we cannot ask; decline rather than
  # silently modifying a file the user never saw a prompt for.
  [ -t 0 ] || {
    note "  (no terminal for prompts — skipping; re-run with --yes to accept)"
    return 1
  }
  printf '%s [y/N] ' "$prompt"
  local reply=""
  read -r reply || return 1
  case "$reply" in y | Y | yes | YES) return 0 ;; *) return 1 ;; esac
}

# What an install puts in $CX_SHARE. The agent of a machine that is also a
# server keeps its projects, sessions and goals in the same directory, so
# nothing here may ever delete $CX_SHARE itself: only these.
CX_TREE="bin lib server completions config.example docs web"

# copy_tree SRC — the runtime part of a source tree, into $CX_SHARE.
#
# Contents rather than the directory itself, and without VCS and test
# scaffolding: users get a runtime, not a working copy.
copy_tree() {
  local src="$1" p paths=""
  for p in $CX_TREE; do
    [ -e "$src/$p" ] && paths="$paths $p"
  done
  mkdir -p "$CX_SHARE" || return 1
  # shellcheck disable=SC2086
  (cd "$src" && tar -cf - $paths) | (cd "$CX_SHARE" && tar -xf -) || return 1
  # docs/ ships for the driver subagent and the reference pages, but not
  # the README's GIFs (several MB) or the pipeline that records them —
  # a runtime has no use for either. Removed after the copy rather than
  # excluded from it, because tar's --exclude matches differently in GNU
  # and BSD tar. Only ever in the copy: $CX_SHARE is never $src here.
  rm -rf "$CX_SHARE/docs/media" "$CX_SHARE/docs/demo"
  # A server binary in the source tree is that tree's own build, for
  # whatever version it was; install_web puts the release's in its place.
  rm -rf "$CX_SHARE/web/bin"
}

# remove_tree — what an install put in $CX_SHARE, and then the directory if
# that was all there was. Returns 1 when something else is left in it.
remove_tree() {
  local p
  # An install by git clone has the whole repository there.
  if [ -d "$CX_SHARE/.git" ] && have git; then
    git -C "$CX_SHARE" ls-tree --name-only HEAD 2>/dev/null | while IFS= read -r p; do
      [ -n "$p" ] && rm -rf "${CX_SHARE:?}/$p"
    done
  fi
  for p in .git $CX_TREE; do
    rm -rf "${CX_SHARE:?}/$p"
  done
  rmdir "$CX_SHARE" 2>/dev/null
}

install_tree() {
  local src tmp
  hdr "Installing"

  if src=$(script_dir); then
    if [ "$src" = "$CX_SHARE" ]; then
      row ok "source" "already installed in place"
    else
      copy_tree "$src" || {
        err "failed to copy cx to $CX_SHARE"
        return 1
      }
      row ok "source" "copied from $src"
    fi
  else
    if ! have git; then
      err "git is required to install from a remote source"
      return 1
    fi
    if [ -d "$CX_SHARE/.git" ]; then
      (cd "$CX_SHARE" && git fetch --quiet origin "$CX_REPO_BRANCH" &&
        git reset --hard --quiet "origin/$CX_REPO_BRANCH") || {
        err "failed to update $CX_SHARE"
        return 1
      }
      row ok "source" "updated from $CX_REPO_URL"
    elif [ -d "$CX_SHARE" ]; then
      # There already, and not a clone: an earlier copy, or this server's own
      # data, or both. Cloned elsewhere and copied over it.
      tmp=$(mktemp -d "${TMPDIR:-/tmp}/cx-src.XXXXXX") || return 1
      git clone --quiet --depth 1 --branch "$CX_REPO_BRANCH" \
        "$CX_REPO_URL" "$tmp/cx" && copy_tree "$tmp/cx" || {
        rm -rf "$tmp"
        err "failed to install from $CX_REPO_URL"
        return 1
      }
      rm -rf "$tmp"
      row ok "source" "copied from $CX_REPO_URL"
    else
      git clone --quiet --depth 1 --branch "$CX_REPO_BRANCH" \
        "$CX_REPO_URL" "$CX_SHARE" || {
        err "failed to clone $CX_REPO_URL"
        return 1
      }
      row ok "source" "cloned from $CX_REPO_URL"
    fi
  fi

  chmod 755 "$CX_SHARE/bin/cx" "$CX_SHARE/server/cx-agent" 2>/dev/null || true
  return 0
}

# web_platform — the release binary's name for this machine, or nothing
# when no release is built for it.
web_platform() {
  local os arch
  case "$(uname -s 2>/dev/null)" in
    Linux) os=linux ;;
    Darwin) os=darwin ;;
    *) return 1 ;;
  esac
  case "$(uname -m 2>/dev/null)" in
    x86_64 | amd64) arch=amd64 ;;
    arm64 | aarch64) arch=arm64 ;;
    *) return 1 ;;
  esac
  printf 'cx-web-%s-%s' "$os" "$arch"
}

# sha256_of FILE — the hex digest, from whichever tool this system has.
sha256_of() {
  # portable-ok on both: guarded, and shasum is the BSD fallback.
  if have sha256sum; then             # portable-ok
    sha256sum "$1" | awk '{print $1}' # portable-ok
  elif have shasum; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    return 1
  fi
}

# fetch URL DEST — https (or a local file:// release, for tests) only, and no
# redirect may leave https.
fetch() {
  if have curl; then
    curl -fsSL --proto '=https,file' --proto-redir '=https' -o "$2" "$1" 2>/dev/null
  elif have wget; then
    case "$1" in https://*) wget -q -O "$2" "$1" ;; *) return 1 ;; esac
  else
    return 1
  fi
}

# install_web — the cx web server for this release, when one was built.
#
# Optional twice over: cx web is the only command that needs it, and it
# builds its own with Go when there is none. So nothing here fails the
# install. The download is checked against the release's SHA256SUMS before
# it is put anywhere it can run from, and one that does not match is thrown
# away rather than kept "just in case".
install_web() {
  local ver name base tmp want sum
  [ -d "$CX_SHARE/web" ] || return 0
  ver=$(sed -n 's/^CX_VERSION="\(.*\)"$/\1/p' "$CX_SHARE/bin/cx" 2>/dev/null | head -1)
  if ! name=$(web_platform) || [ -z "$ver" ]; then
    row opt "cx web" "no release build for this platform" "cx web builds its own with Go 1.21+"
    return 0
  fi
  if [ -x "$CX_SHARE/web/bin/cx-web" ] &&
    [ "$("$CX_SHARE/web/bin/cx-web" --version 2>/dev/null)" = "$ver" ]; then
    row ok "cx web" "server $ver already installed"
    return 0
  fi
  base="${CX_RELEASE_URL:-$CX_REPO_URL/releases/download}/v$ver"
  tmp=$(mktemp -d "${TMPDIR:-/tmp}/cx-web.XXXXXX") || return 0
  if ! fetch "$base/$name" "$tmp/$name" || ! fetch "$base/SHA256SUMS" "$tmp/SHA256SUMS"; then
    rm -rf "$tmp"
    row opt "cx web" "no release binary for $ver" "cx web builds its own with Go 1.21+"
    return 0
  fi
  want=$(awk -v n="$name" '$2 == n || $2 == "*" n {print $1; exit}' "$tmp/SHA256SUMS")
  sum=$(sha256_of "$tmp/$name") || sum=""
  if [ -z "$want" ] || [ "$sum" != "$want" ]; then
    rm -rf "$tmp"
    row miss "cx web" "the downloaded server did not match SHA256SUMS; discarded" \
      "cx web builds its own with Go 1.21+"
    return 0
  fi
  mkdir -p "$CX_SHARE/web/bin" &&
    chmod 755 "$tmp/$name" &&
    mv -f "$tmp/$name" "$CX_SHARE/web/bin/cx-web"
  rm -rf "$tmp"
  row ok "cx web" "server $ver ($name), checksum verified"
}

install_shim() {
  local bindir="$CX_PREFIX/bin"
  mkdir -p "$bindir"
  # A shim rather than a symlink: it pins CX_HOME so bin/cx can find lib/
  # regardless of how it was invoked or where PATH points.
  cat >"$bindir/cx" <<EOF
#!/usr/bin/env bash
# Generated by the cx installer. Safe to delete; re-run install.sh to restore.
CX_HOME="$CX_SHARE"
export CX_HOME
exec "\$CX_HOME/bin/cx" "\$@"
EOF
  chmod 755 "$bindir/cx"
  row ok "shim" "$bindir/cx"
}

install_config() {
  mkdir -p "$CX_CONFIG_DIR" "$CX_SSHD_DIR"
  chmod 700 "$CX_SSHD_DIR"
  if [ -e "$CX_CONFIG_DIR/config" ]; then
    row ok "config" "$CX_CONFIG_DIR/config (kept — not overwritten)"
  elif [ -f "$CX_SHARE/config.example" ]; then
    cp "$CX_SHARE/config.example" "$CX_CONFIG_DIR/config"
    row ok "config" "$CX_CONFIG_DIR/config (created from template)"
  else
    : >"$CX_CONFIG_DIR/config"
    row ok "config" "$CX_CONFIG_DIR/config (created empty)"
  fi
}

# The single edit cx makes to a user-owned file. Backed up, idempotent, and
# shown before it happens. Connection tuning is NOT written here — the client
# passes those as -o flags, so cx never changes how your other SSH sessions
# behave.
install_ssh_include() {
  local cfg="$HOME/.ssh/config" line="Include ~/.config/cx/ssh.d/*.conf" backup

  mkdir -p "$HOME/.ssh"
  chmod 700 "$HOME/.ssh" 2>/dev/null || true

  if [ -e "$cfg" ] && grep -q 'cx/ssh.d' "$cfg" 2>/dev/null; then
    row ok "ssh config" "Include already present"
    return 0
  fi

  if [ ! -e "$cfg" ]; then
    printf '%s\n\n' "$line" >"$cfg"
    chmod 600 "$cfg"
    row ok "ssh config" "created $cfg with Include (mode 600)"
    return 0
  fi

  say ""
  note "  cx needs one line at the top of $cfg:"
  printf '      %s%s%s\n' "$C_BOLD" "$line" "$C_RESET"
  note "  It must come first: ssh uses first-match-wins for host options."
  note "  A timestamped backup will be written alongside it."
  say ""

  if ! confirm "  Add it?"; then
    row opt "ssh config" "skipped — add the line above by hand to use cx host"
    return 0
  fi

  backup="$cfg.cx-backup-$(date +%Y%m%d%H%M%S)"
  cp -p "$cfg" "$backup" || {
    err "could not back up $cfg — aborting this step"
    return 1
  }

  # Prepend via a temp file: no sed -i, and the original survives a failure.
  local tmp="$cfg.cx-new.$$"
  {
    printf '%s\n\n' "$line"
    cat "$cfg"
  } >"$tmp" && mv -f "$tmp" "$cfg" || {
    rm -f "$tmp"
    err "could not write $cfg (backup at $backup)"
    return 1
  }
  chmod 600 "$cfg"
  row ok "ssh config" "Include added (backup: $backup)"
}

# ---------------------------------------------------------------------------
# Completions
# ---------------------------------------------------------------------------
#
# Linked, never copied, so re-running the installer (which replaces the tree)
# updates them too. Only links cx made are ever replaced or removed: a real
# file at one of these paths is someone's own and is left alone.

# bash_completion_dir — where bash-completion 2.x looks for a user's own
# completions. It loads them on the first TAB after `cx`, with no rc line; a
# shell without bash-completion ignores the directory and uses the rc line.
bash_completion_dir() {
  printf '%s/completions' \
    "${BASH_COMPLETION_USER_DIR:-${XDG_DATA_HOME:-$HOME/.local/share}/bash-completion}"
}

# omz_custom_dir — oh-my-zsh's custom directory; fails when there is none.
omz_custom_dir() {
  if [ -n "${ZSH_CUSTOM:-}" ] && [ -d "$ZSH_CUSTOM" ]; then
    printf '%s' "$ZSH_CUSTOM"
    return 0
  fi
  local omz="${ZSH:-$HOME/.oh-my-zsh}"
  [ -f "$omz/oh-my-zsh.sh" ] || return 1
  printf '%s/custom' "$omz"
}

# ours PATH — is PATH a symlink this installer made?
ours() {
  [ -L "$1" ] || return 1
  case "$(readlink "$1" 2>/dev/null)" in
    "$CX_SHARE"/*) return 0 ;;
  esac
  return 1
}

# completion_preview DEST — what install would do at DEST, for --check.
completion_preview() {
  if ours "$1"; then
    printf '%s (linked, will update)' "$1"
  elif [ -e "$1" ] || [ -L "$1" ]; then
    printf '%s (exists, not cx'"'"'s — will leave alone)' "$1"
  else
    printf '%s (will link)' "$1"
  fi
}

# link_into SRC DEST NAME — point DEST at SRC unless DEST is someone else's.
link_into() {
  local src="$1" dest="$2" name="$3"
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    if ! ours "$dest"; then
      row info "$name" "$dest exists and is not cx's — left alone"
      return 1
    fi
  fi
  mkdir -p "$(dirname "$dest")" 2>/dev/null &&
    ln -sfn "$src" "$dest" 2>/dev/null || {
    row opt "$name" "could not link $dest"
    return 1
  }
  return 0
}

install_completions() {
  local dir omz
  dir=$(bash_completion_dir)
  if link_into "$CX_SHARE/completions/cx.bash" "$dir/cx" "completion"; then
    row ok "completion" "$dir/cx"
  fi
  if omz=$(omz_custom_dir); then
    if link_into "$CX_SHARE/completions/omz/cx" "$omz/plugins/cx" "oh-my-zsh"; then
      row ok "oh-my-zsh" "plugin at $omz/plugins/cx" "add cx to plugins=(...) in ~/.zshrc"
    fi
  fi
  return 0
}

uninstall_completions() {
  local p omz
  for p in "$(bash_completion_dir)/cx" "$(omz_custom_dir 2>/dev/null)/plugins/cx"; do
    if ours "$p"; then
      rm -f "$p"
      row ok "completion" "removed $p"
    fi
  done
  if omz_custom_dir >/dev/null 2>&1; then
    note "  Remove cx from plugins=(...) in ~/.zshrc if you added it."
  fi
  return 0
}

# rc_file — the shell rc file to advise editing, per shell and platform.
rc_file() {
  case "$(basename "${SHELL:-sh}")" in
    zsh) printf '%s/.zshrc' "$HOME" ;;
    fish) printf '%s/.config/fish/config.fish' "$HOME" ;;
    bash)
      # macOS Terminal starts login shells, which read .bash_profile, not
      # .bashrc — a classic source of "it works on Linux" install bugs.
      if [ "$(detect_os)" = macos ] && [ -e "$HOME/.bash_profile" ]; then
        printf '%s/.bash_profile' "$HOME"
      else
        printf '%s/.bashrc' "$HOME"
      fi
      ;;
    *) printf '%s/.profile' "$HOME" ;;
  esac
}

shell_lines() {
  local shell_name comp
  shell_name=$(basename "${SHELL:-sh}")
  case "$shell_name" in
    fish) comp="$CX_SHARE/completions/cx.fish" ;;
    zsh) comp="$CX_SHARE/completions/cx.zsh" ;;
    *) comp="$CX_SHARE/completions/cx.bash" ;;
  esac

  if [ "$shell_name" = fish ]; then
    printf '# added by cx\n'
    printf 'set -gx PATH %s/bin $PATH\n' "$CX_PREFIX"
    printf 'test -f %s; and source %s\n' "$comp" "$comp"
  elif [ "$shell_name" = zsh ] && omz_custom_dir >/dev/null 2>&1; then
    # oh-my-zsh loads completion from the plugin; sourcing cx.zsh as well
    # would only register it twice.
    printf '# added by cx (completion: add cx to plugins=(...) above)\n'
    printf 'export PATH="%s/bin:$PATH"\n' "$CX_PREFIX"
  else
    printf '# added by cx\n'
    printf 'export PATH="%s/bin:$PATH"\n' "$CX_PREFIX"
    printf '[ -f "%s" ] && . "%s"\n' "$comp" "$comp"
  fi
}

setup_shell() {
  local rc lines
  rc=$(rc_file)
  lines=$(shell_lines)

  if [ -e "$rc" ] && grep -q '# added by cx' "$rc" 2>/dev/null; then
    row ok "shell" "$rc already configured"
    return 0
  fi

  if [ "$SHELL_SETUP" != 1 ]; then
    hdr "Shell setup"
    note "  Add these lines to $rc:"
    say ""
    printf '%s\n' "$lines" | sed 's/^/      /'
    say ""
    note "  Or re-run with --shell-setup to have the installer append them."
    return 0
  fi

  hdr "Shell setup"
  note "  Appending to $rc:"
  say ""
  printf '%s\n' "$lines" | sed 's/^/      + /'
  say ""
  if ! confirm "  Append these lines?"; then
    row opt "shell" "skipped"
    return 0
  fi
  {
    printf '\n'
    printf '%s\n' "$lines"
  } >>"$rc"
  row ok "shell" "appended to $rc"
}

do_install() {
  install_tree || return 1
  install_web
  install_shim
  install_completions
  install_config
  install_ssh_include || true
  setup_shell

  hdr "Next steps"
  case ":$PATH:" in
    *":$CX_PREFIX/bin:"*) ;;
    *)
      note "  1. Restart your shell (or source $(rc_file)) so cx is on PATH"
      ;;
  esac
  cat <<EOF
  $(printf '%s' "$C_BOLD")cx host add$(printf '%s' "$C_RESET")            add your first server
  $(printf '%s' "$C_BOLD")cx provision <host>$(printf '%s' "$C_RESET")    install the agent on it
  $(printf '%s' "$C_BOLD")cx login <host>$(printf '%s' "$C_RESET")        one-time Claude Code sign-in
  $(printf '%s' "$C_BOLD")cx new <host>:<name>$(printf '%s' "$C_RESET")   create a project
  $(printf '%s' "$C_BOLD")cx ls$(printf '%s' "$C_RESET")                  see everything

  Docs: $CX_SHARE/docs/
EOF
  return 0
}

do_uninstall() {
  hdr "Uninstalling"

  if [ -d "$CX_SHARE" ]; then
    if remove_tree; then
      row ok "tree" "removed $CX_SHARE"
    else
      row ok "tree" "removed cx from $CX_SHARE; this server's projects and sessions stay there"
    fi
  else
    row info "tree" "not present"
  fi

  if [ -e "$CX_PREFIX/bin/cx" ]; then
    rm -f "$CX_PREFIX/bin/cx"
    row ok "shim" "removed $CX_PREFIX/bin/cx"
  else
    row info "shim" "not present"
  fi

  uninstall_completions

  local cfg="$HOME/.ssh/config"
  if [ -e "$cfg" ] && grep -q 'cx/ssh.d' "$cfg" 2>/dev/null; then
    local backup tmp
    backup="$cfg.cx-backup-$(date +%Y%m%d%H%M%S)"
    cp -p "$cfg" "$backup"
    tmp="$cfg.cx-new.$$"
    grep -v 'cx/ssh.d' "$cfg" >"$tmp" && mv -f "$tmp" "$cfg"
    chmod 600 "$cfg"
    row ok "ssh config" "Include removed (backup: $backup)"
  else
    row info "ssh config" "no Include to remove"
  fi

  hdr "Kept"
  # Deliberate: uninstalling the client must never destroy the user's server
  # definitions or anything on the servers themselves.
  note "  $CX_CONFIG_DIR      your config and host definitions"
  note "  $HOME/.cache/cx     disposable cache"
  note "  your servers        untouched — remove agents with: rm ~/.local/bin/cx-agent"
  say ""
  note "  Remove your shell rc lines by hand (search for '# added by cx')."
  return 0
}

# ---------------------------------------------------------------------------
# Entry point
# ---------------------------------------------------------------------------

usage() {
  cat <<'EOF'
cx installer

USAGE
  ./install.sh [OPTIONS]

OPTIONS
  --check          Report requirements and what would change. Writes nothing.
  --yes            Non-interactive; accept all prompts. For CI and dotfiles.
  --prefix DIR     Install the shim to DIR/bin (default: ~/.local).
  --shell-setup    Write PATH and completion lines to your shell rc file
                   after showing a diff. Without it, the lines are printed.
  --uninstall      Remove the tree, shim, and SSH Include. Keeps your config,
                   cache, and servers untouched.
  -h, --help       This message.

EXIT CODES
  0  ready / installed
  1  a required dependency is missing
  2  installed, but an optional dependency is missing
  3  unsupported platform

ENVIRONMENT
  CX_PREFIX        Same as --prefix.
  CX_REPO_URL      Source repository (default: the upstream project).
  CX_RELEASE_URL   Where release binaries are (default: CX_REPO_URL's
                   GitHub releases). Only cx web's server comes from there.
  NO_COLOR         Disable colored output.
EOF
}

ASSUME_YES=0
SHELL_SETUP=0

main() {
  local mode=install

  while [ $# -gt 0 ]; do
    case "$1" in
      --check) mode=check ;;
      --uninstall) mode=uninstall ;;
      --yes | -y) ASSUME_YES=1 ;;
      --shell-setup) SHELL_SETUP=1 ;;
      --prefix)
        shift
        CX_PREFIX="${1:-}"
        ;;
      --prefix=*) CX_PREFIX="${1#--prefix=}" ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        err "unknown option: $1"
        say ""
        usage
        exit 64
        ;;
    esac
    shift
  done

  export CX_PREFIX="${CX_PREFIX:-$HOME/.local}"

  printf '%scx installer%s\n' "$C_BOLD" "$C_RESET"

  case "$mode" in
    check)
      check_requirements
      exit $?
      ;;
    uninstall)
      do_uninstall
      exit $?
      ;;
    install)
      check_requirements
      local rc=$?
      # A missing optional dependency (exit 2) is not a reason to refuse —
      # it only means one feature will be unavailable.
      if [ "$rc" = "$EXIT_MISSING_REQUIRED" ] || [ "$rc" = "$EXIT_UNSUPPORTED" ]; then
        exit "$rc"
      fi
      do_install || exit 1
      exit "$rc"
      ;;
  esac
}

# Tests source this file to exercise version_ge, install_hint, and friends
# without triggering an install.
if [ "${CX_INSTALL_LIB_ONLY:-0}" != 1 ]; then
  main "$@"
fi
