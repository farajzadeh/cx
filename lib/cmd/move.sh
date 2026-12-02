#!/usr/bin/env bash
# lib/cmd/move.sh — `cx move` and `cx share` — a conversation to another server.
#
# share.sh is a symlink to this file: the same command in two modes, the way
# resume.sh and shell.sh are cx open.
#
#   move   the conversation leaves the source: copied, then renamed away there
#   share  the destination gets a fork: its own conversation id, and from
#          then on the two go their own ways
#
# There is no "shared and kept in step". Two servers writing one conversation
# id is two writers with no merge (invariant 12), so a share is a fork and a
# move is a copy followed by the source letting go — in that order, so a
# failure part way leaves two copies, never none.
#
# The data goes `ssh A cx-agent export | ssh B cx-agent import`, through this
# process and nowhere else: nothing is written here, and the servers need no
# SSH access to each other. Why the agent rewrites paths and how a fork is
# made are in the export/import section of server/cx-agent.

# shellcheck source=../target.sh
. "$CX_HOME/lib/target.sh"
# shellcheck source=../pick.sh
. "$CX_HOME/lib/pick.sh"

cmd_move() { _move_common move "$@"; }
cmd_share() { _move_common share "$@"; }

_move_help() {
  if [ "$1" = move ]; then
    cat <<EOF
${C_BOLD}cx move${C_RESET} — move a session's conversation to another server

  cx move <host>:<project>[/<worktree>][@<label>] <host2>:
  cx move <host>:<target> <host2>:<project>[/<worktree>][@<label>]

The conversation is copied to <host2>, then renamed away on <host> so that
neither cx nor Claude Code resumes it there again. A destination given as
just ${C_BOLD}<host2>:${C_RESET} keeps the same project, worktree and label.

The project (and worktree) must already exist on <host2>: cx moves the
conversation, not the code. Push the branch and ${C_BOLD}cx new${C_RESET} / ${C_BOLD}cx wt add${C_RESET} there
first.

Paths inside the conversation that name the old directory are rewritten to
the new one, so files Claude saved and later reads still open.
--no-rewrite leaves them as they were.

The session must not be running on either side. A conversation that grows
while it is being copied is not renamed away: both copies are kept, and cx
says which is which.

  --no-rewrite     keep the paths in the conversation as they were
  --dry-run        check both sides and say what would happen

Related: cx share (a copy that carries on separately), cx forget
EOF
  else
    cat <<EOF
${C_BOLD}cx share${C_RESET} — give another server its own copy of a conversation

  cx share <host>:<project>[/<worktree>][@<label>] <host2>:
  cx share <host>:<target> <host2>:<project>[/<worktree>][@<label>]

The destination gets a fork: the whole history under a new conversation id.
From then on the two are separate conversations — nothing keeps them in step,
because two servers writing one conversation would lose turns.

The source is left exactly as it was and may even be running. A destination
of just ${C_BOLD}<host2>:${C_RESET} keeps the same project, worktree and label; the same
server with another ${C_BOLD}@label${C_RESET} works too.

The project (and worktree) must already exist on the destination.

  --no-rewrite     keep the paths in the conversation as they were
  --dry-run        check both sides and say what would happen

Related: cx move (the conversation leaves the source)
EOF
  fi
}

# _mv_str HOST PROJECT WORKTREE LABEL — the target, written out.
_mv_str() {
  local s="$1:$2"
  [ -n "$3" ] && s="$s/$3"
  [ -n "$4" ] && s="$s@$4"
  printf '%s' "$s"
}

# _mv_size BYTES — 317553 as "310 KB".
_mv_size() {
  awk -v b="$1" 'BEGIN {
    if (b >= 1048576) printf "%.1f MB", b / 1048576
    else if (b >= 1024) printf "%d KB", b / 1024
    else printf "%d bytes", b
  }'
}

# _mv_args WORKTREE LABEL — the agent's --worktree/--session, into _MV_ARGS.
_mv_args() {
  _MV_ARGS=()
  [ -n "$1" ] && _MV_ARGS=(--worktree "$1")
  [ -n "$2" ] && _MV_ARGS=("${_MV_ARGS[@]+"${_MV_ARGS[@]}"}" --session "$2")
  return 0
}

# _mv_agent_ok HOST — the agent is there, and new enough.
_mv_agent_ok() {
  local ver=""
  ver=$(cx_agent "$1" version 2>/dev/null) || true
  if [ -z "$ver" ]; then
    err "the cx agent is not installed on $1 (or $1 is unreachable)"
    hint "install it with: cx provision $1"
    return 1
  fi
  cx_agent_supports "$1" "moving conversations" 0.9.0 "$ver"
}

_move_common() {
  local mode="$1"
  shift
  local src="" dst="" norewrite=0 dryrun=0

  while [ $# -gt 0 ]; do
    case "$1" in
      -h | --help)
        _move_help "$mode"
        return 0
        ;;
      --no-rewrite) norewrite=1 ;;
      --dry-run | -n) dryrun=1 ;;
      -*)
        err "unknown option: $1"
        return 3
        ;;
      *)
        if [ -z "$src" ]; then
          src="$1"
        elif [ -z "$dst" ]; then
          dst="$1"
        else
          err "too many arguments: $1"
          return 3
        fi
        ;;
    esac
    shift
  done

  if [ -z "$src" ]; then
    src=$(cx_target_or_pick any "$mode" \
      "usage: cx $mode <host>:<project>[@<label>] <host2>:") || return $?
  fi
  if [ -z "$dst" ]; then
    err "no destination given"
    hint "usage: cx $mode $src <host2>:   (or <host2>:<project>[/<worktree>][@<label>])"
    return 3
  fi

  # --- the two ends --------------------------------------------------------
  cx_target_resolve "$src" || return $?
  local sh="$CX_T_HOST" sp="$CX_T_PROJECT" sw="$CX_T_WORKTREE" ss="$CX_T_SESSION"
  local dh dp dw ds
  case "$dst" in
    # Just a server: the same project, worktree and label there.
    *:)
      dh="${dst%:}"
      cx_target_resolve "$dh:$sp" || return $?
      dp="$sp"
      dw="$sw"
      ds="$ss"
      ;;
    *)
      cx_target_resolve "$dst" || return $?
      dh="$CX_T_HOST"
      dp="$CX_T_PROJECT"
      dw="$CX_T_WORKTREE"
      ds="$CX_T_SESSION"
      ;;
  esac
  local from to
  from=$(_mv_str "$sh" "$sp" "$sw" "$ss")
  to=$(_mv_str "$dh" "$dp" "$dw" "$ds")
  if [ "$from" = "$to" ]; then
    err "$from is both the source and the destination"
    return 3
  fi

  _mv_agent_ok "$sh" || return 1
  if [ "$dh" != "$sh" ]; then _mv_agent_ok "$dh" || return 1; fi

  # On one server a move cannot keep the id: the original and the copy would
  # be one conversation in two places of the same store, and Claude resumes
  # whichever it finds first. So it is a fork with the original renamed away.
  local fork=0
  [ "$mode" = share ] && fork=1
  [ "$dh" = "$sh" ] && fork=1

  # --- check both ends before anything is sent ------------------------------
  # export would refuse the same things, but by then import is already
  # reading, and its complaint about an empty bundle would bury the reason.
  local sargs=() dargs=() info="" rc=0
  _mv_args "$sw" "$ss"
  sargs=("${_MV_ARGS[@]+"${_MV_ARGS[@]}"}")
  _mv_args "$dw" "$ds"
  dargs=("${_MV_ARGS[@]+"${_MV_ARGS[@]}"}")

  info=$(cx_agent "$sh" export "$sp" "${sargs[@]+"${sargs[@]}"}" --check) || rc=$?
  case "$rc" in
    0) ;;
    4)
      [ "$mode" = move ] && hint "stop it first with: cx stop $from"
      [ "$mode" = share ] && hint "a running session is shared once it stops: cx stop $from"
      return 4
      ;;
    *) return "$rc" ;;
  esac
  local uuid bytes
  uuid=$(printf '%s' "$info" | jq -r '.uuid // empty' 2>/dev/null) || uuid=""
  bytes=$(printf '%s' "$info" | jq -r '.bytes // empty' 2>/dev/null) || bytes=""
  if [ -z "$uuid" ] || [ -z "$bytes" ]; then
    err "$sh answered the check with something cx cannot read"
    return 1
  fi

  local icheck=(--check)
  if [ "$fork" = 1 ]; then icheck=(--check --fork); else icheck=(--check --uuid "$uuid"); fi
  rc=0
  cx_agent "$dh" import "$dp" "${dargs[@]+"${dargs[@]}"}" "${icheck[@]+"${icheck[@]}"}" >/dev/null || rc=$?
  case "$rc" in
    0) ;;
    2)
      hint "create it there first: cx $([ -n "$dw" ] && printf 'wt add %s:%s/%s' "$dh" "$dp" "$dw" || printf 'new %s:%s' "$dh" "$dp")"
      hint "cx moves the conversation, not the code: push the branch first"
      return 2
      ;;
    *) return "$rc" ;;
  esac

  if [ "$dryrun" = 1 ]; then
    if [ "${CX_JSON:-0}" = 1 ]; then
      jq -nc --arg m "$mode" --arg f "$from" --arg t "$to" --arg u "$uuid" \
        --argjson b "$bytes" --argjson fork "$([ "$fork" = 1 ] && echo true || echo false)" \
        '{mode: $m, from: $f, to: $t, uuid: $u, bytes: $b, fork: $fork, dry_run: true}'
      return 0
    fi
    say "would $mode $from → $to"
    note "conversation $uuid, $(_mv_size "$bytes")"
    [ "$fork" = 1 ] && note "the copy gets its own conversation id"
    [ "$mode" = move ] && note "then $from's copy is renamed away"
    return 0
  fi

  if [ "$mode" = move ] && [ "${CX_ASSUME_YES:-0}" != 1 ]; then
    note "Moving $from to $to: the conversation is copied, then renamed away on $sh."
    cx_confirm "Move $from to $to?" || {
      note "Left alone."
      return 0
    }
  fi

  # --- copy -----------------------------------------------------------------
  local iflags=()
  [ "$fork" = 1 ] && iflags=(--fork)
  [ "$norewrite" = 1 ] && iflags=("${iflags[@]+"${iflags[@]}"}" --no-rewrite)

  cx_spinner_start "copying $from to $dh"
  local out="" st erc irc
  # Both ends' statuses, through one subshell: PIPESTATUS is gone the moment
  # the substitution returns, so it is printed as the last line.
  out=$(
    cx_agent "$sh" export "$sp" "${sargs[@]+"${sargs[@]}"}" |
      cx_agent "$dh" import "$dp" "${dargs[@]+"${dargs[@]}"}" "${iflags[@]+"${iflags[@]}"}"
    printf '\n%s %s' "${PIPESTATUS[0]}" "${PIPESTATUS[1]}"
  )
  cx_spinner_stop
  st=$(printf '%s' "$out" | tail -n 1)
  out=$(printf '%s' "$out" | sed '$d')
  erc="${st%% *}"
  irc="${st##* }"
  # The destination may have changed even when something failed.
  cx_cache_invalidate "$dh"
  if [ "$erc" != 0 ]; then
    err "$sh could not send $from (exit $erc)"
    return "$erc"
  fi
  if [ "$irc" != 0 ]; then
    err "$dh could not take $from (exit $irc)"
    return "$irc"
  fi

  local cver here
  cver=$(printf '%s' "$out" | jq -r '.claude_version.source // empty' 2>/dev/null) || cver=""
  here=$(printf '%s' "$out" | jq -r '.claude_version.here // empty' 2>/dev/null) || here=""

  # --- the source lets go ---------------------------------------------------
  local retired=false
  if [ "$mode" = move ]; then
    rc=0
    cx_agent "$sh" retire "$sp" "${sargs[@]+"${sargs[@]}"}" \
      --uuid "$uuid" --bytes "$bytes" >/dev/null || rc=$?
    cx_cache_invalidate "$sh"
    if [ "$rc" != 0 ]; then
      err "$to has the conversation, but $from still has it too"
      if [ "$rc" = 4 ]; then
        hint "it was carried on at $from while being copied, so $to's copy is behind"
        hint "keep $from's: cx forget $to, then cx move again once $from is stopped"
        hint "keep $to's:   cx forget $from"
      else
        hint "finish by hand: cx forget $from"
      fi
      return "$rc"
    fi
    retired=true
  fi

  if [ -n "$cver" ] && [ -n "$here" ] && ! cx_version_ge "$here" "$cver"; then
    warn "$dh runs Claude Code $here; the conversation was last written by $cver"
    hint "if it will not resume there, update Claude Code on $dh"
  fi

  if [ "${CX_JSON:-0}" = 1 ]; then
    printf '%s\n' "$out" | jq -c --arg m "$mode" --arg f "$from" --arg t "$to" \
      --argjson r "$retired" '. + {mode: $m, from: $f, to: $t, retired: $r}'
    return 0
  fi
  if [ "$mode" = move ]; then
    say "moved $from → $to"
  else
    say "shared $from → $to"
    note "a fork: $to is its own conversation from here on"
  fi
  case "$(printf '%s' "$out" | jq -r '.memory' 2>/dev/null)" in
    kept) note "$to's project already had Claude memory; it was kept, not merged" ;;
  esac
  hint "carry on there: cx open $to"
}
