# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## What this is

`cx` manages Claude Code sessions across multiple servers over SSH. The client
holds **no credentials and never runs Claude Code locally** — Claude runs on
the servers, signed in there interactively, once per server. Every other
design decision follows from that constraint.

Two halves:

- **Client** (`bin/cx`, `lib/`) — resolves targets, fans out over SSH, caches,
  renders. Stateless and disposable.
- **Agent** (`server/cx-agent`) — owns each server's project registry and its
  goals, drives tmux, invokes Claude Code. Copied to servers by `cx provision`.

`cx web` (`web/`) is a client of the client: a small Go server that runs
`cx` for a browser, and holds nothing either — see **cx web** below.

A third piece is *not* code: `docs/cx-driver.agent.md` is a Claude Code
subagent that drives sessions towards their goals through the CLI. It holds
all the judgment, because cx holds none — see invariant 11.

## Commands

```sh
./test/run.sh              # portability lint + shellcheck (if installed) + unit tests
./test/run.sh --bash32     # ALSO re-runs unit tests under real bash 3.2 (needs Docker)
./test/run.sh --all        # ALSO integration tests against SSH containers (needs Docker)

bash test/unit/compat.test.sh              # a single test file
bash test/unit/target.test.sh              # the target grammar, pure and fast
bash test/unit/completion.test.sh          # bash completion, driven the way readline drives it
bash test/unit/completion-zsh.test.sh      # zsh + oh-my-zsh completion in a real pty (skips without zsh)
bash test/unit/completion-fish.test.sh     # fish completion via complete -C (skips without fish)
bash test/unit/activity.test.sh            # session state + the transcript reader
bash test/unit/goal.test.sh                # the goal store
bash test/unit/filter.test.sh              # pattern matching and durations
bash test/unit/ls.test.sh                  # cx ls filters, --group, --sort; host/wt ls
bash test/unit/bar.test.sh                 # the status bar's one line
bash test/unit/open.test.sh                # what cx open does to your tmux
bash test/unit/tabs.test.sh                # cx tabs, against a stubbed tmux
bash test/unit/observe.test.sh             # the agent's observe: what it reads, and what it skips
bash test/unit/event.test.sh               # cx-agent event, the command Claude's hooks run
bash test/unit/peek.test.sh                # peek's client half, against new and old agents
bash test/unit/sessions.test.sh            # attach sharing, and cx-agent forget
bash test/unit/move.test.sh                # cx move / share: export, import, retire, two fake servers
bash test/unit/onstop.test.sh              # goals that drive themselves, and what they refuse
bash test/unit/worktree.test.sh            # merged worktrees, against real git
bash test/unit/jump.test.sh                # cx jump, against a stubbed tmux
bash test/unit/statusbar.test.sh           # the server's tmux bar: statusline and tmux-status
bash test/unit/pick.test.sh                # the interactive picker, fzf-less
bash test/unit/find.test.sh                # cx find, and commands that pick a missing target
bash test/unit/ask.test.sh                 # cx_ask_line / cx_ask_yn, the terminal questions
bash test/unit/create.test.sh              # new / wt add: --open, and asking for what is missing
bash test/unit/chat.test.sh                # cx chat and chat-mcp, against a fake Claude that replays real stream-json
bash test/unit/usage.test.sh               # cx usage: limits, tokens from transcripts, the incremental cache
bash test/unit/remote-control.test.sh      # Remote Control: the default ladder, the launch, what observe reports
bash test/unit/tail.test.sh                # cx tail: the cursor cx web streams with
bash test/unit/web.test.sh                 # which cx web server runs, and what it is told
bash test/unit/view.test.sh                # cx open --view: read-only, never creates
bash test/unit/signin.test.sh              # doctor's "signed in": a token or Claude's word, never a file
bash test/integration/hosts.test.sh        # a single integration suite
bash test/integration/worktrees.test.sh    # worktrees end to end
bash test/integration/driving.test.sh      # observe, nudge and goals end to end
bash test/integration/move.test.sh         # cx move / share between two real SSH servers
docker run --rm -v "$PWD":/w -w /w bash:3.2 bash test/unit/compat.test.sh

./test/lint-portability.sh                 # the bash-3.2/BSD construct ban, alone
./install.sh --check                       # requirements table; writes nothing

./test/doc-audit.sh                        # run what the docs promise, on a REAL server
CX_AUDIT_HOST=web1 ./test/doc-audit.sh     # ...against a different one

docs/demo/record.sh [name...]              # re-record docs/media/*.gif (Docker only; see docs/demo/README.md)

# the cx web server is Go (web/); test/run.sh runs this when go is installed
docker run --rm --user "$(id -u):$(id -g)" -e HOME=/tmp -e GOCACHE=/tmp/gocache \
  -v "$PWD/web":/w -w /w golang:1.22-alpine sh -c 'gofmt -l .; go vet ./... && go test ./...'
```

CI additionally runs `shellcheck` and `shfmt -d -i 2 -ci`. Run them through
containers if not installed locally — **pass `--user` or they write files back
owned by root** — and **use the shfmt CI pins (v3.8.0, in `ci.yml`)**: newer
ones accept `a; shift` on one line where 3.8.0 splits it, so a clean run with
`latest` can still fail CI's Lint job, which is how `lib/pick.sh` did:

```sh
FILES=$(git ls-files '*.sh' bin/cx server/cx-agent | grep -v 'completions/cx.\(zsh\|fish\)')
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/w -w /w \
  koalaman/shellcheck-alpine:stable shellcheck -x -e SC1091 -S warning $FILES
docker run --rm --user "$(id -u):$(id -g)" -v "$PWD":/w -w /w \
  mvdan/shfmt:v3.8.0 -w -i 2 -ci $FILES
```

Integration tests spin up throwaway `sshd` containers with real key auth and
real package installation. Claude Code is stubbed, so they need Docker but no
credentials and no network access to Anthropic.

## Invariants

Each of these is load-bearing. Breaking one produces a bug that is subtle,
already happened once, and easy to reintroduce.

**1. The client never builds shell command strings for the server.** Every
remote action goes through `cx_agent` / `cx_ssh` in `lib/remote.sh`, which
runs each argument through `cx_remote_quote`. `ssh` joins its command
arguments with spaces and hands the result to the remote login shell, which
re-splits — so anything unquoted is reinterpreted on the far side. If you find
yourself writing `ssh "$host" "cmd $var"`, stop. `cx ask` goes further and
sends the prompt over **stdin**, so it never touches a shell at all.

**2. The agent's stdout is machine-readable; stderr is for humans.** Never
capture with `2>&1`. This already caused a silent bug where `git clone`
progress output landed inside the JSON and `cx new` succeeded printing
nothing. Under `set -e`, a failed command substitution in an assignment aborts
the function silently — guard extractions with `|| true`.

**3. Non-interactive SSH has a minimal PATH.** `ssh host 'cmd'` reads neither
`~/.bashrc` nor `~/.profile`, so `~/.local/bin` is absent — which is exactly
where Claude Code installs itself. Both `cx-agent` and `bootstrap.sh` prepend
it explicitly, and `_find_claude` falls back to known install locations. The
agent is always invoked by absolute path for the same reason. This caused a
real bug: cx reported "Claude Code not installed" on servers where it was
installed and signed in.

**4. The cache is never a source of truth.** `rm -rf ~/.cache/cx` must change
speed and nothing else. Anything that changes server state must call
`cx_cache_invalidate "$host"` **before returning** — a cache that is wrong
immediately after the user's own change is worse than no cache.

**5. Servers own their registries, and record only what cannot be derived.**
Each server's `~/.local/share/cx/projects.json` is authoritative. The client
merges, never stores. Only non-derivable fields are recorded (`name`, `path`,
`repo`, `created_at`, and one preference, `remote_control`, set by `cx rc`);
`branch`, `dirty`, `tmux_live`, `tmux_count`, `sessions`, `last_active` and
**`worktrees`** are computed fresh on every `list`. Worktrees in particular come from `git worktree list --porcelain` and
are never written down — a second copy of a fact git maintains is a copy that
drifts, and deriving means a worktree made by hand over SSH shows up in cx and
one deleted by hand disappears. The same goes for a worktree's **`merged`**:
`git merge-base --is-ancestor` against the project's HEAD, on every list.
`worktree rm --merged` removes only what is merged, clean and idle, and names
the reason for everything it keeps.

**6. `server/cx-agent` is deliberately monolithic.** It is `scp`'d to servers
as a single file and cannot source anything. It duplicates a little of
`lib/compat.sh` for that reason. Do not factor it into `lib/`.

**7. `server/bootstrap.sh` is POSIX sh, not bash.** A minimal server (Alpine,
some container images) has no bash, and bootstrap is what installs it. Tested
under busybox `ash`.

**8. Every tmux target uses the exact-match `=name` form.** A bare `-t cx-api`
is a *prefix* match: once `cx-api@review` exists, `has-session -t cx-api`
succeeds and `attach -t cx-api` lands in the review session. Verified against
tmux 3.x. Two shapes, and they are not interchangeable — session commands
(`has-session`, `kill-session`, `attach`) take `=name`, while **`send-keys`
takes a pane target and needs the trailing colon: `=name:`**. `send-keys -t
"=name"` fails outright with "can't find pane".

**9a. Permission mode is fixed at session creation, so it must be recorded.**
`--permission-mode` (and `--dangerously-skip-permissions`, which is
`bypassPermissions`) is passed to the `claude` process the pane launches;
reattaching cannot change it, and from inside an attached session there is no
way to tell which mode you are in. So `cmd_open` records `perm_mode` on the
session entry (`_session_set_perm_mode`) and `cx status` shows it as MODE,
with `bypassPermissions` rendered `no-perms`. Agents before 0.3.0 wrote a
`dangerous: true` boolean instead; `cx status` still reads it, and clearing
drops it too. Claude's own default is **deleted rather than stored** — absent
already means default, and writing it would turn `sessions.json` from a list
of pins into a list of every session ever opened. Clearing still happens
explicitly on each creation, because a previous session under the same slug
may have set a mode and a stale one makes `cx status` lie, possibly in the
dangerous direction. Note `.sessions[$s] |= ...` on a missing key *creates* it
holding null, so the clearing path is guarded with `has($s)`. The same rule
covers `hooks: true` (`_session_set_hooks`) and `remote_control: true` with its
`rc_name` (`_session_set_remote_control`), which is why an entry can exist
with no `uuid` — anything counting pins must count only entries with one.

**9. A cx session pins a Claude conversation id.** `claude --continue` means
"the newest conversation in this directory", so two sessions on one project
both resume the same conversation and the second silently hijacks the first —
which is the whole reason parallel sessions did not work before. The agent
records slug → uuid in `~/.local/share/cx/sessions.json` and launches
`--session-id <uuid>` the first time, `--resume <uuid>` afterwards, choosing
between them by whether that conversation's `.jsonl` exists. Claude reuses the
id on resume unless `--fork-session` is passed. The file is a cache, not state
cx owns: delete it and sessions start fresh conversations.

**10. Names that tmux mangles.** tmux silently rewrites `.` to `_` in a
session name (`cx-my.app` becomes `cx-my_app`), so the tmux name cannot always
be reversed into the thing it names. Project names have always allowed dots,
so `cmd_sessions` recovers the project by looking it up in the registry rather
than parsing it out. Worktree names and session labels are cx's own namespaces
and simply **forbid** dots (`_validate_label`), which keeps the ambiguity to
that one component.

**11. cx contains no judgment, and therefore no loop.** The client and agent
classify *structure* — does this transcript's last main-thread message end in
`stop_reason: end_turn` — and never *meaning* — is this definition of done
met. Meaning belongs to the driver subagent (`docs/cx-driver.agent.md`), which
reaches cx only through the CLI.

The corollary is the load-bearing half: **every verb is one-shot and returns.**
No `--follow`, no `--wait`, no daemon, nothing that polls. A client daemon
would contradict "the client is stateless and disposable"; a server daemon
would need a driver Claude with its own conversation and session pin, which is
a recursion into the problem being solved; and mechanically there is no
`timeout(1)`, no `wait -n` and no `setsid`, so every loop you could write here
is a hand-rolled `sleep` holding an SSH connection open for its duration. The
interval comes from whatever is calling cx.

This is also why `cx goal pause` works without touching anything: there is no
process to signal, only a driver that re-reads the goal each pass and stops.

**`cx web` is the one cx process that keeps running**, and it stays inside
this invariant by only answering requests: no timer, no poller, no state of
its own. The loop is the browser's — the board's refresh, and an SSE stream
whose every connection is one `cx tail` — the way `status-interval` is tmux's
loop for `cx bar`. See **cx web** below.

**The one place cx starts Claude by itself** is `cx goal on-stop`: a member's
Stop hook runs one `claude -p` driver pass. It does not break this invariant,
and the reasons are the design. There is no daemon: Claude fires the hook,
`cx-agent event` runs once, and the pass exits. There is no pinned
conversation: every pass is a fresh `-p`, whose memory is the goal log. So it
is not the driver-with-its-own-session recursion described above. What it does
have is a feedback edge — the pass nudges a member, the member finishes, its
Stop starts another pass — so it is bounded three ways, each checked before
anything launches. It is opt-in per goal and only while the goal is active;
at most `max_per_hour` passes are counted from the goal log; and one pass per
goal at a time is held by a lock with the pass's pid in it. A Stop that
arrives while that lock is held is not dropped but remembered, and the pass
replays it through the same path on its way out: it is usually the reply to
the nudge that pass just sent, and on a real server, dropping it left a goal
stalled for good with its definition of done already met. The pass gets
`--permission-mode dontAsk` and `--allowedTools "Bash(<agent> *)"`, because a
permission prompt in a process nobody is watching would wait forever. Its
instructions are `docs/cx-driver.agent.md`, which `cx provision` copies to
`~/.local/share/cx/`, rather than a copy inside the agent that would drift.
And it is why `cx nudge` declines a busy session rather than queueing — cx has
nowhere to keep a queue that is not state it owns, and draining one would need
the daemon it does not have.

**12. One conversation, one writer.** A Claude conversation id is owned by
exactly one live process. `claude -p --resume <uuid>` against a uuid a tmux
session is already holding gives two writers appending to one transcript with
no merge, and the turns of whichever loses are silently orphaned. `cx ask
<target>@<label>` did exactly this until 0.3.0; it now refuses with exit 4 when
that session is live. **Steering a running session is `tmux send-keys` into its
pane — never a second `claude`.**

`cx chat` is the writer with no tmux session to find, so it leaves a claim
in `~/.local/share/cx/chat/<uuid>/owner` (pid and start time, checked like
Claude's status files). A chat refuses a conversation tmux holds (`refused`,
exit 4), and `open` (on creation), `ask @label`, `forget` and a second chat
refuse one a chat holds.

Across servers it is why `cx share` is a fork with its own id and `cx move`
renames the source's copy away — see **Moving a conversation**.

`cx nudge` sends the text through a tmux paste buffer (`load-buffer` from
stdin, `paste-buffer -d`, then `C-m`) rather than as a `send-keys` argument.
Two reasons, both practical: a multi-line prompt is impossible with `send-keys`
because the first newline submits, and this way the prompt never becomes part
of a command line on either side of the wire.

## Portability

The client targets **bash 3.2** (macOS's default) and BSD userland.
`test/lint-portability.sh` enforces this and runs first in CI. Banned:
`declare -A`, `mapfile`, `${var^^}`, `wait -n`, globstar, `flock`, `setsid`,
`timeout`, `realpath`, `readlink -f`, `sed -i`, `grep -P`, `sort -V`,
`md5sum`, `echo -e`, `seq`. Expand arrays as `"${arr[@]+"${arr[@]}"}"` —
bash 3.2 under `set -u` errors on an empty expansion.

Use `lib/compat.sh` instead. Mark a genuine exception `# portable-ok: <reason>`.

Two shims worth knowing:

- **Locking is `mkdir`, not `flock`** — atomic on every POSIX filesystem
  including NFS, with a PID file inside so a stale lock can be reaped.
- **`CX_SSH_CONFIG` exists because OpenSSH resolves `~/.ssh/config` from the
  passwd database, not `$HOME`.** Setting `HOME` does not redirect it. This is
  what makes the test suite hermetic, and is a real feature for anyone with a
  non-standard config.

## Targets

The grammar is `[host:]project[/worktree][@session]`, parsed by
`cx_target_split` into `CX_T_HOST` / `CX_T_PROJECT` / `CX_T_WORKTREE` /
`CX_T_SESSION`. `/` and `@` are available as separators precisely because
`_validate_name` has always rejected both in a project name, so no existing
target changed meaning.

Two orthogonal axes, and the distinction is the whole user-facing story:

- **`@label`** — another conversation on the *same files*. Same directory,
  same branch, its own pinned Claude session.
- **`/worktree`** — another *branch and directory*, via `git worktree`. This
  is what makes genuinely parallel tasks safe.

`cx_target_args` turns the parsed target into the `--worktree` / `--session`
argv for the agent, emitting each flag only when non-empty — so a plain
`cx open web1:api` sends exactly the argv it always did and still works
against a pre-0.2.0 agent. When a target does need the new flags,
`cx_target_needs_units` gates on `cx_agent_units_ok`, which tells the user to
re-provision instead of surfacing "unknown option: --worktree".

## Shell completion

`completions/cx.bash` (and `cx.zsh`, `cx.fish`) do **no network work, ever** —
not even a background refresh. A tab that hangs on an unreachable server is
worse than any stale list. They read only local files that cx writes as a side
effect of commands the user ran anyway: `~/.cache/cx/targets` (any listing),
`~/.cache/cx/state` (`cx peek`, `cx bar`, seeded by `cx open` — this is where `@label`s and
the live/dead state come from), `~/.cache/cx/goals` (`cx goal ls`, `new`,
`rm`), and `~/.config/cx/ssh.d/*.conf`. All of them are caches under invariant
4: completion must degrade to fewer candidates, never to an error.

**Adding a command or a flag is a table edit**, not code: `_cx_commands`,
`_cx_subverbs`, `_cx_flags` (`--flag` is a switch, `--flag=KIND` takes a value
completed as KIND) and `_cx_positional` in `cx.bash`; `_cx_cmd_desc`,
`_cx_sub_desc` and `_cx_specs` (one `_arguments` spec per flag) in `cx.zsh`.
The target tree walk is one awk program duplicated in both files — keep them
in step. The word
scanner skips global flags wherever they sit and lets a value-taking flag
swallow the next word — `COMP_WORDS[1]` is *not* the subcommand, which is the
bug `cx --json ls <TAB>` used to have.

**`:` and `@` are in bash's default `COMP_WORDBREAKS`**, so `web1:api@re`
reaches `_cx` as five words, and whatever it returns replaces only the text
after the last break — return `web1:api@review` and the line becomes
`web1:web1:api@review`. `_cx_reassemble` glues the words back using
`COMP_LINE` (what bash-completion's `_get_comp_words_by_ref -n :` does) and
`_cx_reply` strips the prefix up to the last break (its
`__ltrim_colon_completions`). Neither depends on bash-completion being
installed, and there is no `compopt` (bash 3.2): the function is registered
`-o nospace` and every final candidate carries its own trailing space, so
`web1:` and `web1:api/` can stop without one. The unit test reproduces
readline's splitting rather than setting whole words, because only then does
this bug show up.

Targets complete as a tree: a node is offered once its parent is typed in
full, so `cx open <TAB>` lists projects and `cx open web1:api<TAB>` adds its
worktrees and sessions. Which kinds a command gets is a choice per command —
`stop`/`nudge` prefer live sessions from the state cache (and fall back to
everything when that cache is absent, which means "not looked yet", not
"nothing running"), `new` gets `host:` only, `wt add` gets `host:project/`.

`cx completion bash|zsh|fish` prints the script (`eval "$(cx completion
bash)"`). `install.sh` *links* rather than copies — into bash-completion's
per-user directory, and the oh-my-zsh plugin into `$ZSH_CUSTOM/plugins/cx`
when oh-my-zsh exists — so re-running it updates them; it only ever replaces
or removes a link that points into its own tree, never a user's file.

`cx.zsh` is also `completions/omz/cx/_cx` (a symlink), so one file is
autoloaded from `$fpath` — where the file *is* `_cx`'s body — and sourced or
eval'd from `cx completion zsh`, where it must `compdef` instead. It tells the
two apart by `zsh_eval_context[-1] == loadautofunc`. An `_arguments` action
such as `_cx_target live` is called with `_arguments`' own compadd options
added, so `$1` is not the kind — `_cx_target` scans for it. The zsh test
drives a real interactive zsh through `zsh/zpty` and records what `compadd`
receives; the fish one uses `complete -C`. Both skip when their shell is
missing, so run them in a container:

```sh
docker build -t cx-shells - <<<'FROM alpine:3.22
RUN apk add --no-cache zsh fish bash'
docker run --rm -v "$PWD":/w -w /w cx-shells bash test/unit/completion-zsh.test.sh
docker run --rm -v "$PWD":/w -w /w cx-shells bash test/unit/completion-fish.test.sh
```

## Narrowing listings

`cx ls`, `cx host ls` and `cx wt ls` share one pattern matcher,
`CX_FILTER_JQ` in `lib/filter.sh`: a string of jq definitions each command
prepends to the one jq that already formats its table, because a shell-side
matcher would cost a process per row (see "ONE jq for the whole table" in
`lib/cmd/ls.sh`). Case-insensitive; plain text is a substring, a pattern with
`*` is a glob over the whole field, and nothing else is special — branch names
have dots in them. The glob is matched by splitting on `*`, not by building a
regex, which would need escaping and leans on the least portable part of jq.

**The positional word in `cx ls WORD` is a host if one by that name is
configured, and a pattern otherwise.** It is tempting to make it always a
pattern — a host's name matches its own projects anyway — but that is wrong
twice: a pattern does not narrow the fan-out, so `cx ls web1` would contact
every server and warn about every unreachable one; and a pattern also matches
project names, so it would start listing another server's `web1-mirror`. `-f`
is the escape hatch for text that happens to be a host's name. A host that is
*not* configured is then silently a pattern, so an empty result says so.

`--host` and a positional host narrow the fan-out itself
(`cx_projects_fanout [--git] HOST...`), which is what keeps "a partial view
must announce itself" honest: only servers that were asked are reported
unreachable. A pattern does not narrow it, since an unreachable server might
hold a match.

With no filter and no sort, every step is the identity, and plain `cx ls` —
table and `--json` — must stay byte-identical. `test/fixtures/ls/` holds
output captured *before* filtering existed; never regenerate it from the
current code, or it tests nothing. `--group` is a table layout and never
changes `--json`.

## Driving sessions

Five commands, and the split between them is invariant 11 made concrete:

- **`cx peek`** — the agent's `observe` verb reports raw facts per session
  (tmux liveness, the pane's current command, the transcript's mtime and its
  last main-thread message); `lib/activity.sh` turns them into a state. The
  classifier lives on the client because the threshold is the user's
  (`CX_IDLE_GRACE`) and because a pure function is the only part of this a unit
  test can pin — inside the monolithic agent it would be untestable.

  States: `dead` (no tmux, or the pane is back at a shell) · `starting` (up,
  but Claude has not finished starting) · `fresh` (up, but this conversation
  has not started) · `idle` (last turn ended) · `working` (moving) · `blocked`
  (mid-turn and quiet past the grace period) · `unknown`.

  `fresh` deliberately never expires. Claude writes no transcript until its
  first exchange, so "just started" and "nobody has given it anything to do"
  are the same fact; whether that has gone on too long depends on what the
  caller has already sent, which only the caller knows.

  Three sources feed the classifier, in this order of trust: **Claude's own
  status file** (`idle`/`busy`/`waiting`, where `waiting` is a permission
  prompt), then **what a hook last reported**, then **the transcript**. The
  first two are exact and the third is inference; see "Claude's own status,
  and its hooks" below for why the status file outranks the hook.

  `cx peek <target>` narrows **on the server** with `observe --unit`, falling
  back to `--all` plus the client-side filter when an older agent rejects the
  flag with exit 3. The round trip was never the cost; the agent's
  per-session work was. `cx peek --goal <name>` asks each host for exactly that
  goal's members with `observe --slug`, which reports a slug even when it is
  neither running nor has a conversation: a member nobody opened is still a
  member.

  The table counts finished sessions instead of listing them (`--all` lists
  them); `--json` and a named target always show everything. **`cx forget`**
  drops one finished session's pin — exactly that slug, never its unit's
  other sessions — and refuses a running one with exit 4, because that pin is
  what the next `cx open` resumes. Never automatic: what it drops is which
  conversation a name holds.

- **`cx bar`** — the same states on one line, for a tmux status bar. It shares
  `cx_activity_rows` with peek — which is why that function lives in
  `lib/activity.sh` and not beside either command — and adds only presentation.

  This is the corollary to invariant 11 under load, because a status bar is a
  polling loop by nature and the loop is **tmux's**: `cx bar` is one shot like
  every other verb, and `status-interval` sets the pace. Two differences from
  peek, both because it runs unattended and repeatedly. It **skips a server the
  negative cache says is down**, and marks one down only on ssh's own exit 255
  — any other status came back from the far side, so the host is up and
  something else is wrong, and marking it would make `cx ls` lie about it for
  the next minute. And it **fails silently, exit 0**: a status line has one
  line, is redrawn constantly, and whoever glances at it is not in a position
  to act on an error. The single exception is a server it could not reach,
  named `!host` — an empty bar has to mean "nothing needs you" rather than "cx
  could not tell".

- **`cx bar --window <target>`** — one tmux tab's state as a glyph, for
  `window-status-format`. Runs once per window per redraw, so it does **no**
  network work: it reads `~/.cache/cx/state`, rewritten as a side effect by
  every `cx bar` and every unnarrowed `cx peek` — the same arrangement
  completion has with the `targets` file. Prints nothing for anything it cannot
  answer (no target, no cache, older than `CX_STATE_TTL`, unknown session),
  because an icon asserted from a stale file is worse than no icon.

  **No colour and plain shapes, by default.** The terminal and the tmux theme
  own colour, and any colour cx picks is illegible against someone's
  background; the glyph's shape carries the state on its own. The Nerd Font set
  is opt-in (`CX_BAR_ICONS=nerd`) because in a font without it every icon is an
  empty box. Glyphs are written as octal escapes, never literals — the Nerd Font
  ones are Private Use Area codepoints that render as nothing in a diff.

  The window learns its target from `cx open`, which records it as a tmux
  window option before handing over the terminal. **Addressed by `$TMUX_PANE`,
  never "the current window"** — current is the session's *active* window, so a
  tab opening in the background tags a different one. Nine tabs opened at once
  all tagged the last one created and the other eight silently got nothing.
  Renaming is opt-in (`CX_TMUX_TITLE`) because tmux disables `automatic-rename`
  for any window given an explicit name, which is a lasting change to the
  user's own tmux; setting a user option is invisible and so is the default.

  `cx open` seeds the cache with `fresh` for the session it is opening, **only
  if the cache has never seen it** and **keeping the file's age**. An observation
  always beats a guess, and touching the file would make every other tab's
  ten-minute-old state look current.

  Two places attached to one session used to fight. The agent attached with
  `tmux attach -d` because a phantom client left by a dropped SSH connection
  sizes a window to the smallest client; `-d` also threw out every real one.
  **On tmux 3.1+ it now sets `window-size latest` and attaches without `-d`**,
  since a phantom is never the latest client. `sessions` reports
  `attach_detaches`, and an older agent's silence means `true`.

- **`cx tabs`** — a tab per live session in the *local* tmux. The only command
  that touches tmux on the client, and the reason that is allowed: cx still
  runs no Claude here and keeps no state here, and every window it opens is a
  plain `cx open`. Enumerates with the agent's cheap `sessions` verb, not
  `observe` — a tmux question deserves a tmux answer, one second against six —
  and decorates the preview from the state cache for free.

  One shot like everything else: it builds windows and hands over the terminal,
  never watching for new sessions or closing tabs whose session ended.
  Re-running is the mechanism, so a session that already has a tab is skipped.
  Where attaching would still detach someone (`attach_detaches`), a session
  held by another terminal is skipped unless `--take`.

- **`cx jump`** — go to the tab of the session most in need of you: blocked
  first, then idle, and the next one on each press. Cache-only like
  `--window`, since a key press must never wait on a server; `-r` fetches
  first. Cycling is not state: "next" is whatever follows the tab you are on.
  Bound as `run-shell -b` in `cx bar --setup`, and answers through
  `display-message`, because a key binding's stdout lands in a pane that has to
  be dismissed.

- **The session's own tmux bar** — once attached, the bar at the bottom is the
  *server's* tmux. `cx open` sets that tmux session's `status-right` to
  `cx-agent tmux-status <slug>` — on that session only, never globally, with
  the global value kept after cx's part — and passes Claude a `statusLine` in
  the same `--settings` as the hooks, routed to `cx-agent statusline`. Claude
  hands a status line its context percentage and window size, cost, lines
  changed and, for a subscription after the first reply, the five-hour and
  weekly `rate_limits`, verified against Claude Code 2.1.272. `statusline`
  keeps that JSON in `state/<session_id>.line`; `tmux-status` renders it with
  the state from the status file of **the pane's own pid**, since the pane
  execs Claude.

  Both are run by another program, on `cmd_event`'s terms: exit 0, nothing on
  stdout but what the caller wants. For `statusline` that stdout **is Claude's
  status line**, and `--settings` outranks the user's own settings files, so it
  runs the user's `statusLine` command with the same input rather than taking
  it away. Installing one is not free: **Claude keeps a row under its prompt
  box for any status line**, and printing nothing or exiting non-zero both
  leave that row empty rather than hiding it — verified side by side against a
  Claude with none. So a session cx starts shows one empty row, and
  `CX_SERVER_BAR=0` is how to have it back.

  **Usage limits are the account's, not the session's**, so `tmux-status`
  takes them from the newest of two readings: the newest `state/*.line` any
  session wrote, or `cachedUsageUtilization` in `~/.claude.json` — Claude's own
  copy of its `/usage` screen, observed rather than documented, and the only
  one with per-model weekly limits (`weekly_scoped`). That copy is fetched
  rarely, over an hour apart on a busy server, so a reading older than fifteen
  minutes is marked `(Nh ago)`. It is what gives a session started before
  cx's status line its limits at all. A window whose `resets_at` has passed is
  dropped — which is also why every fixture's reset times are relative to now. The client sends `--bar nerd|off` (from `CX_BAR_ICONS` and
  `CX_SERVER_BAR`) only to an agent 0.5.0 or newer and only when it differs from
  the default, so an older agent gets the argv it always did. A session that
  never ran the status line falls back to its transcript: the model id and a
  token count, **never a percentage** — the transcript's model id has no
  `[1m]`, so the window size cannot be known from it.

- **`cx nudge`** — types into a live session. Declines with **exit 0** and
  `sent: false` when the session is not ready, following `cmd_stop`'s
  precedent that a non-event is not an error: a driver in a loop has to tell
  "busy, come back" apart from "this is broken". The agent refuses an
  *attached* session by itself (a fact it can check); the client refuses
  `working` and `blocked` (policy, needing the grace period).

- **`cx chat`** — a conversation for a program; the wire is `docs/chat.md`,
  with what was verified against a real Claude Code. The agent runs `claude -p
  --input-format stream-json --output-format stream-json` on the pinned id and
  hands it `--permission-prompt-tool mcp__cx_chat__permission`, an MCP stdio
  server that is the agent again (`chat-mcp`), so invariant 6 holds. Things
  that look simplifiable and are not:

  - **AskUserQuestion exists headless only with a permission prompt tool.**
    Without one it is not in the tool list at all. It arrives through that
    tool, and the answer is `updatedInput.answers` keyed by question text.
  - **Interrupt with Claude's `interrupt` control request, never SIGINT**,
    which ends `claude -p` with the turn. Interrupted while an approval waits,
    Claude sends the MCP server `notifications/cancelled` — so the server
    keeps reading while each request waits, as a background job per call.
  - **Every line to the client is written under a lock.** Several processes
    write that stream (Claude's relay, the input loop, chat-mcp's jobs) and a
    stream-json line can be megabytes; past PIPE_BUF a write can interleave
    with another. The lock is a token in a FIFO — `read -n 1` takes it,
    `printf .` gives it back — because both are builtins and the relay takes
    it once per line; `mkdir` would fork every time. chat-mcp is started BY
    CLAUDE and cannot inherit stdout, which is why everything goes through
    one `out` FIFO drained by a single `cat`.
  - **Descriptors are closed on purpose.** A background job's stdin is
    /dev/null, so the client's stdin is kept on fd 5 for the input loop.
    Claude gets none of the chat's descriptors: a copy of the `out` writer
    would keep `cat` from ever seeing EOF, and a copy of the client's stdin
    would make its EOF meaningless.
  - **FIFOs are opened `1<>`** where the other end may have gone, because a
    read-write open never blocks. Where the FIFO vanished first, `<>` makes a
    plain file, which is why only FIFOs count as pending.
  - **`closing` and `ended` are set under the out lock**, and a request checks
    them under it after registering its FIFO. So the sweep that follows either
    finds the request or the request sees the flag: none waits for an answer
    nobody will give, and nothing reaches the client after `exit`.
  - **Claude's status file says `busy`, not `waiting`, while a permission tool
    decides.** observe reports the chat's own pending count, and
    `lib/activity.sh` puts it ahead of Claude's status for a chat.
  - **Do not key on field order:** a `result` line does not start with
    `"type"`. The relay looks for `"control_request"` anywhere in a line, and
    answers one (Claude never sends it here) rather than letting a turn hang.

- **`cx goal`** — the definition of done, and who is working on it. Stored
  server-side per invariant 5, because a goal is the one thing in cx that
  cannot be derived from anything. Members are stored **as written**: a bare
  `api/authfix` means this host, a qualified `web2:api@tests` means another.
  The agent validates only the bare ones — it cannot see other servers and
  invariant 1 says it must not try — which is what lets one goal span hosts
  with no client-side state and no replication.

  `cx goal dod` records the old text in `revisions` rather than overwriting:
  changing your mind halfway through is normal, and afterwards the only way to
  know what a session was actually asked for is to have kept it.

## Adding a subcommand

Create `lib/cmd/<name>.sh` defining `cmd_<name>`, source what it needs from
`$CX_HOME/lib/`, and add a line to the usage text in `bin/cx`. Dispatch is
automatic — `load_cmd` sources the file on demand. Then give it a line in
each completion table (see **Shell completion**) — the command and its flags
are invisible to TAB until you do. `resume.sh` and `shell.sh`
are symlinks to `open.sh`; the same command in three modes. `share.sh` is a
symlink to `move.sh` the same way. `worktree.sh` is a
symlink to `wt.sh` the same way, and so is `pick.sh` to `find.sh` (which is
why `lib/cmd/pick.sh` defines `cmd_find`, not the picker — that is
`lib/pick.sh`).

Global flags (`-r`, `--no-cache`, `--stale`, `--json`, `-y`, `--no-color`) are
stripped from anywhere in the argv before the subcommand is chosen, so
`cx --json ls` and `cx ls --json` are equivalent. `-h`/`--help` is deliberately
**not** global, so `cx host --help` documents `host`.

## Interactive picking

`lib/pick.sh` is the one place cx asks a human to choose. `cx_pick` takes
`value<TAB>col<TAB>col...` rows on stdin and prints the chosen **value** on
stdout; the menu itself goes to the terminal. fzf when installed, a built-in
numbered menu with a word filter otherwise (`CX_PICKER=fzf|builtin|none`).

A picker is a prompt, so `cx_pick_ok` gates it the way every prompt is gated:
stdin and stderr must be terminals, and `--json`, `-y` and `CX_PICKER=none`
all mean no. Without a human, a missing target is still exit 3 — scripts
never see a menu. A cancel is **130**, not 3: backing out is an interrupt,
not a usage error.

The built-in menu reads from `/dev/tty` on fd 3, opened once — stdin is where
the candidates came from, and reopening the file per read would re-read its
first line in the tests (`CX_PICK_TTY_IN` / `CX_PICK_TTY_OUT`). Once per
*question*, though: a flow that asks twice (a menu, then a label) reads the
test file from its first line each time, so those tests choose keys that mean
the right thing to every question — see `--new` in `test/unit/pick.test.sh`.

`cx_pick_candidates KIND` builds rows without asking, so tests can check what
would be offered. Kinds: `project`, `unit` (projects + worktrees), `worktree`,
`session` (live tmux sessions, `@label` ones included), `any` (unit + session,
one row per target), `finished` (sessions the state cache last saw `dead`,
then every unit — what `cx forget` takes). Everything comes from the cached
listing and the state cache **except live sessions**: a label exists only in
tmux, so `session`/`any` fan the agent's `sessions` verb out in parallel (as
`cx tabs` does), skipping hosts the cache remembers as down and warning about
one that does not answer — silently, a failed host read as "nothing running".

**The fzf preview never touches the network.** fzf re-runs it on every cursor
move, so a slow one freezes the menu. `cx_pick_preview` (reached as the hidden
`cx find --preview TARGET`) reads the cached listing at any age and the state
file, and labels how old each is. It strips whitespace from its argument
defensively: fzf 0.62 hands `{1}` over clean, but field placeholders have
carried their delimiter in some versions.

`cx_target_or_pick [--always-ask] [--new] KIND VERB [HINT...]` is the one
place a command's missing target becomes a menu: not interactive → the same
`no target given` + the command's own hints + exit 3 as before; cancel → a dim
`cancelled` and 130. `--always-ask` suppresses the "only one candidate, so
take it" shortcut for commands that act without confirming (`cx stop`) — and
so does a pre-seeded `--query` that leaves one row, though text the human
types still chooses a sole match. `--new` appends `+ new session…`, which asks for a unit and
then a label checked by `_cx_target_label_ok`.

`cx find [query]` (alias `cx pick`) offers `any`, then an action menu; each
action is the ordinary `cmd_*` run through `load_cmd`, so find has no
behaviour of its own to drift. `--print` prints only the target on stdout —
the menu is on the terminal and every message on stderr, which is what makes
`$(cx find --print)` work. It still needs `cx_pick_ok`: stdout being a pipe is
fine, stdin and stderr must be the terminal.

Which commands pick, and what they offer: `open`/`resume`/`shell` → `any` +
`--new`; `code` → `unit`; `stop` → `session` (`unit` with `--all`), always
asked; `nudge` → `session`, and then asks for the prompt on the terminal when
stdin is one; `forget` → `finished`; `rm` → `project`; `wt rm` → `worktree`
(`project` with `--merged`; pick.sh is sourced inside `_wt_rm` so the change
stays local to it). **Not** `peek`, where no target already means "all", and
not `ask`, which is the scriptable entry point — `cx ask "$(cx find --print)"`
covers it. A new command that takes an existing target should use
`cx_target_or_pick` in place of its `no target given` block.

`cx_ask_line` and `cx_ask_yn`, appended to the same file, ask for a line of
text or a yes/no under the same gate and the same test hooks. They leave the
answer in `CX_ASK_REPLY` instead of printing it, so they run in the caller's
shell rather than a `$(...)` subshell — which is what keeps their input open
on fd 4 from one question to the next. fd 4, because the picker closes 3 when
it returns and a question asked after a pick must not find its input gone.
End of input (Ctrl-D) is 130, like a cancelled pick.

## Creating and opening in one step

`cx new` and `cx wt add` take `--open` (and `-d`, `--label`, `--no-hooks` and
cx open's Claude options, each of which implies it). The shared half lives in
`lib/create.sh`, and it **calls `cmd_open` rather than re-implementing it**:
the words the user typed are collected, validated early through the same
`cx_claude_opt`, and handed to `cmd_open` verbatim. Opening is the subtle part
of cx — version gates, the sign-in warning, recording the permission mode, the
bypass warning, detaching, tagging the local tmux window, exec'ing ssh — and a
second copy would drift from the first the next time either changed. Two
consequences worth knowing: the created target is saved *before* opening,
because `cmd_open` resolves into the same `CX_T_*` globals; and
`cx_cache_invalidate` runs before opening, because an attached open execs ssh
and never comes back (invariant 4). Contradictions (`--no-open -d`, `--json
--open` without `-d`) are refused before anything is created, so a failed
command never leaves a project behind. `--json -d` prints one object: what
was created, with the session under `.session`.

Without `--open`/`--no-open`, `CX_OPEN_AFTER_CREATE` (`ask` | `always` |
`never`) decides. `ask` goes through `cx_pick_ok`, so scripts, `--json` and
`-y` get exactly the old create-and-return; `always` still needs a terminal,
since opening means handing one over. Run bare at a terminal, both commands
ask for what is missing — `cx wt add web1:api`, a project with no `/name`,
included — with the questions above, and validate names client-side
(`cx_project_name_ok`, `cx_worktree_name_ok`) to re-ask before a round trip.
The agent still validates; it cannot trust the client.

## Remote Control

`--remote-control` on `cx open`, `resume`, `new` and `wt add` starts Claude
Code with its own Remote Control, so the session is also on claude.ai/code
and in the Claude app. That is the whole browser and phone experience —
messages, approvals, slash commands, interrupt — and cx rebuilds none of it.
cx's part is starting it, naming it, and reporting it.

- **The ladder is split across the wire.** The command line, the host file's
  `#cx:remote_control=` and `CX_REMOTE_CONTROL` are the client's; the
  project's own setting (`cx rc`, `remote_control` in `projects.json`) only
  the agent can read. So the client sends `--rc on|off` for a decision and
  `--rc default-on|default-off` for its default, and `_rc_resolve` puts the
  project between them. To an agent older than 0.8.0 the client sends nothing
  new: `--remote-control` is refused, and a default that would have turned it
  on is said once and dropped.
- **The name is the target with the host alias** (`--rc-name web1:api@x`),
  built by the client because only it knows the alias. `--name <slug>` is
  still passed too: that one shows inside the session.
  `--remote-control-session-name-prefix` is unused, since cx never lets
  Claude generate a name.
- **The link is never stored.** Claude's status file carries
  `bridgeSessionId` while Remote Control is on, and observe turns it into
  `https://claude.ai/code/<id>` on every call, after checking its shape. This
  also reports a session someone gave `/remote-control` by hand. The id
  survives `cx stop` and `cx open` — Claude keeps it in the transcript and
  resumes it.
- **Launch-time, like the permission mode** (9a): recorded on the pin,
  cleared on every creation, and a reattach with `--remote-control` says it
  cannot be applied. The agent refuses an explicit request on a Claude Code
  without the flag, before `new-session`, and starts without it when it only
  came from a default.
- **A Remote Control session writes its transcript the moment it starts**,
  with no message in it (verified, Claude Code 2.1.306). observe reports
  `transcript.empty` when it read the whole file and found none, and the
  classifier treats that as absent — `fresh` — except for `starting`, since
  the file proves Claude got past its startup.
- **Claude reconnects it on resume.** `--resume` of a conversation that once
  had Remote Control comes back on the same claude.ai link with no flag at
  all, so `--no-remote-control` cannot take it away. Before resuming, the
  agent looks for a `bridge-session` entry in the transcript, records the
  session as `rc` anyway so `cx status` does not lie, and points at a new
  conversation instead. Per conversation: a new `@label` in the same
  directory has none.
- **No-perms with Remote Control** means anyone signed in to that claude.ai
  account can make the session run any command. Both the client and the
  agent add that to the bypass warning.

## Moving a conversation

`cx move SRC HOST2:` and `cx share` (`lib/cmd/move.sh`) take a stopped
session's conversation to a unit that already exists on another server; the
code moves by git, never by cx. The wire is `cx_agent A export |
cx_agent B import` in one pipeline, statuses read from `PIPESTATUS` — nothing
touches the client's disk, and the servers need no SSH access to each other.
Before it, `export --check` and `import --check` run every refusal, because a
refusal once the pipe is open arrives buried under import's "bundle is
incomplete".

What was verified against Claude Code 2.1.334, and must stay true:

- **`--resume <uuid>` searches every directory of the store** and appends
  where it finds the file. So a move ends with `retire` renaming the source's
  `<uuid>.jsonl` to `.jsonl.cx-moved` (renaming the directory is not enough),
  and `import` treats a `<uuid>.jsonl` anywhere in the store as "already
  here". A retry of the same bundle into the same session is allowed —
  identical bytes, no other session pinned to it — which is what makes the
  copy idempotent.
- **Paths in the transcript are absolute**, including saved tool output at
  `~/.claude/projects/<enc>/<uuid>/tool-results/*.txt`. Import rewrites, with
  sed, the source's `<store>/<uuid>`, `<store>` and unit path (longest first)
  wherever followed by a non-name character or the end of the line, so
  `/p/api2` survives `/p/api`. Paths outside `[A-Za-z0-9._/-]` are refused
  rather than escaped. Not awk: a line can be megabytes, and an awk loop that
  re-cuts the line after each match is quadratic.
- **A share is a fork made by import**: new uuid, `<uuid>/` renamed,
  `"sessionId":"U"` rewritten (only that exact key — `derived-from` keeps
  naming U, as Claude's own fork does). `--fork-session` is not used: it
  needs U on the destination and leaves the fork's saved outputs in U's
  directory. A move within one server is also a fork.
- The bundle is a tar (gzipped where gzip exists; import reads the magic
  number) with `manifest.json` **last**, so a stream cut short has no
  manifest and is refused; the transcript's size is checked against it too.
- **Order is copy, then retire**, and retire refuses (exit 4) if the source
  transcript's size differs from what export saw: it was carried on
  mid-move, the copy is behind, and both are kept for the human to choose.
  A move never leaves zero copies.
- The destination's pin is **replaced, not merged** — `perm_mode`, `hooks`,
  `remote_control` described a process on the source (9a).
- The transcript's `session-owner` entry names the account that wrote it and
  is carried as is; Claude neither checks nor corrects it on resume (tried
  with a forged one). Different accounts on the two servers is untested.

## cx web

One page, served by `cx web`, that watches and steers every session. The
design and its threat model are `docs/WEB.md`; what follows is what would be
easy to break.

**It is a client of the CLI, never a second implementation.** The server
(`web/*.go`, Go standard library only, no `go.sum`) learns everything by
running `cx --json …` by argv: `peek --tail 0` and `ls` for the board,
`goal --host H ls` per host, `tail`, `nudge` with the text on **stdin**,
`open -d`, `-y stop`, `goal pause|resume|done`. So the classifier, the
refusals and invariant 1 are the CLI's own, and the board cannot do anything
`cx` cannot. stdout is parsed, stderr only shown (invariant 2). The page,
`web/index.html`, is read from disk on every request, so editing it needs no
rebuild. Targets are checked against the grammar (every part starts with a
letter or digit, so none is read as an option) before they reach argv.

**The browser is the loop.** `cx web` is the one process cx leaves running,
and it stays inside invariant 11 by only answering: no timer, no poller, no
state. The board refreshes on the page's interval while the tab is visible.
The live tail is SSE where **each connection is one `cx tail` and then
closes**; `EventSource` reconnects after `retry` and sends the `id:` it last
saw — `uuid:offset` — back as `Last-Event-ID`, so the cursor lives in the
browser. An event with no data still moves that id on, which is how "nothing
new" advances nothing and costs one line. A cx failure is sent as an
`event: failure` with a 200, not as an HTTP error: an error status ends an
EventSource for good, and an unreachable host is usually passing.
Identical requests in flight share one run (`flightGroup`); that is
de-duplication, not a cache, and nothing outlives the call (invariant 4).

**`cx tail` is the new verb that makes the stream cheap**: the agent reads
only the bytes after OFFSET, up to the last complete line, so a half-written
line is read whole next time; `reset: true` whenever the cursor cannot be
trusted (another uuid, a shorter file, more than 4 MB since). A first read
escalates from 256 KB to 5000 lines like `_transcript_messages` does,
because attachments are big — one exchange on a real server put 213 KB
between a prompt and its reply.

**Authentication keeps no state either.** The token is 32 random bytes as
hex in `~/.config/cx/web.token` (0600, written by temp file and rename, put
back to 0600 loudly if it drifted). The session cookie is
`issued.HMAC(token, "session|issued")` and the CSRF token
`HMAC(token, "csrf|issued")`, both checked from the token alone, so
rotating it (`--rotate-token`, picked up from the file's mtime by a running
server) ends every session at once. A `Bearer` header is for scripts and
skips CSRF, since no browser sends one by itself. Every POST with a cookie
needs all three of: `Origin` equal to `Host` (and `Sec-Fetch-Site`
same-origin when sent), `X-CX-CSRF`, and `Content-Type: application/json`.
`Host` must be loopback, the listen address, or `--allow-host` — DNS
rebinding is the attack where a foreign page reaches 127.0.0.1 under its own
origin. No CORS headers ever; OPTIONS is 403.

**The page never builds HTML from data.** Every string goes in with
`textContent` (its `el()` helper has no way to pass markup), because
transcript text is written by whatever Claude read and ran. The CSP allows
only scripts and styles carrying the per-request nonce, so the page has no
`style=` attributes and must not grow any. The token arrives in the URL
fragment, which no browser sends to a server, and the page removes it from
the address bar after signing in.

**Confirmations are checked twice, and the server's check is the one that
counts.** A nudge to a no-perms session (`perm_mode` `bypassPermissions`, or
an old agent's `dangerous`) and any `--force` need `confirm` equal to the
target; the server runs `peek` itself to know the mode rather than trusting
the page, and answers `428` with `need_confirm` otherwise. Stop needs the
target, goal done the goal's name. A refusal from `cx nudge` is a normal 200
with `sent: false`, exactly as the CLI says it. Actions run detached from the
request's context: a nudge cut off by a closed tab is worse than one whose
answer nobody read. Each action leaves one line on stderr, never the text.

**Which binary runs** (`lib/cmd/web.sh`): `web/bin/cx-web` if it says it is
this `CX_VERSION` (baked in with `-ldflags -X main.version`, which is why
`--version` cannot be the `--cx-version` flag); else a build with the local
go into `~/.cache/cx/web/cx-web-<cksum of go.mod and the non-test .go
files>`, removing older builds; else the mismatched release binary with a
warning; else exit 1 naming both remedies. `install.sh` downloads
`cx-web-<os>-<arch>` for this version from the GitHub Release and installs it
only if it matches `SHA256SUMS`. `.github/workflows/release.yml` builds the
four and the sums when a release is published, and refuses if `bin/cx` is
not the tag's version.

**The terminal view (`--terminal`)** is ttyd running `cx open --view`, the
agent's `view` verb: `tmux attach -f read-only,ignore-size` (`-r` before tmux
3.2) on a session that must already exist. ttyd listens on a Unix socket in
a 0700 directory — no TCP port at all — and cx web proxies `/term/<id>/`,
WebSocket included, behind the same sign-in, refusing a cross-origin
WebSocket. Clear the read and write deadlines on that upgrade
(`http.NewResponseController`) or the server's `WriteTimeout` cuts a
watched terminal off after 150 s. `view` is `exec`'d, so its tests fake
tmux and ssh as programs on PATH: `exec` does not run shell functions. A
watcher is an attached client, so `cx nudge` declines while someone
watches, by design.

## Exit codes

Stable, so scripts can branch on them: `0` success, `1` general error, `2` not
found, `3` usage, `4` conflict, `5` ambiguous target, `78` config error, `130` a picker was cancelled.
`install.sh --check` uses `1` missing required, `2` missing optional, `3`
unsupported platform, `64` bad usage.

## The Claude session store — a known assumption

`cx ls`, `cx peek` and `cx nudge` all read Claude Code's own storage at
`~/.claude/projects/<encoded-path>/*.jsonl`. Verified empirically, but it is an
**observed layout, not a documented API**, and `observe` leans on it hard
enough that the details matter.

Four properties are relied on, all verified against a real store:

1. **the directory name is the absolute path with every character outside
   `[A-Za-z0-9-]` replaced by `-`** — not just the slashes. `_session_dir_name`
   is the one place this is written down, and it is one place because it used
   to be two: a slashes-only copy in `_derive_dir` meant `cx ls` reported no
   history for every worktree cx has ever made, since they all live under
   `.worktrees` and the dot never got encoded. `_session_dir_names`, which
   encodes many paths in one process for `usage`, takes its character class
   from the same `_SESSION_DIR_KEEP`, so there is still one rule.
2. **each `*.jsonl` is named for the session id it contains** — the file's own
   `.sessionId` equals its basename. `_newest_session_id` uses this so the
   first open of a project adopts the conversation `--continue` would have
   picked, and `cmd_open` uses it to choose `--resume` over `--session-id`.
3. **`.type` distinguishes messages from bookkeeping, and `.isSidechain`
   distinguishes the main thread from subagent turns.** Both matter more than
   they look. Twelve `.type` values were seen in one real transcript, only two
   of which (`assistant`, `user`) are messages — so **the last line of a
   transcript is usually not a message at all**, and a reader that takes
   `tail -1` and looks at its role is wrong nearly always. Sidechain entries
   *outnumbered* main-thread ones two to one, so filtering them is essential
   rather than a refinement.
4. **`.message.stop_reason` on an assistant entry** is the whole idle/busy
   signal: `end_turn` means the turn finished and Claude is waiting for a
   human, `tool_use` means it is mid-work.

Two practical consequences for anyone touching `_transcript_messages`. The
scan window has to be far larger than the number of messages wanted, because
sidechains bury the main thread — **the last 256 KB first, and 5000 lines only
if that held too few**. Lines are too uneven to budget by: "the last 500 lines"
measured up to 6.7 MB of JSON on a real server. Observe also **does not parse a
dead session's transcript unless a tail was asked for**, since its state is
`dead` whatever the transcript says; that was 23 of 26 sessions. And every
line must be parsed with `jq -R 'fromjson? // empty'` — **the `?` is
load-bearing**: the file is append-only and being written while we read it, so
its last line is routinely a half-written object.

Two more, relied on by `cx move` (see **Moving a conversation**):
`claude --resume <uuid>` finds the conversation in **any** directory of the
store, not only the current directory's; and the transcript names paths
**absolutely**, including the files under `<uuid>/tool-results/` it saved
oversized tool output to.

Every reader degrades rather than failing: absent store → `sessions` is `null`
(rendered `?`), no adoptable id → a fresh uuid is generated, no `.jsonl` for a
pinned id → `--session-id` instead of `--resume`, nothing parsable → `cx peek`
says `unknown` and exits 0. A future Claude Code change should cost one display
column or one new conversation, never a broken `cx ls`, a session that will not
open, or a driver that cannot tell what is happening. Preserve that property —
`test/fixtures/transcript/` has a fixture for each of these failure modes.

### What `cx usage` reads

`cx usage` reads every transcript of its window, not a tail, so it leans on
three more observed properties. **An assistant entry carries
`.message.usage`** (`input_tokens`, `output_tokens`, `cache_read_input_tokens`,
`cache_creation_input_tokens`) and a UTC `.timestamp`, whose first ten
characters are the day. **One message is one line per content block**, all
with the same `.message.id`, and `output_tokens` grows from line to line
(seen: fifteen lines saying 3, the last 6706) — so summing lines is wrong, and
rows are deduplicated by id keeping the largest of each figure, **across
files** too (a resumed or forked conversation carries earlier messages along:
177 of 56,000 on one server). **Subagents write their own transcripts** under
`<session-id>/subagents/*.jsonl`; they count, under the project whose
directory they are in. A directory no registered project or worktree accounts
for (or a worktree since removed, by the `.worktrees` prefix) is counted under
project `null`, never dropped.

A naive pass over a real 1.1 GB store took twenty seconds, and the active
transcripts are the biggest ones, so the agent keeps an **incremental cache**
in `$CX_DATA_DIR/usage/`: per transcript, the byte offset read through the
last complete line (`.off`) and one compacted row per message (`.rows`). Only
bytes appended since are read, and only for transcripts touched within the
window; the last, half-written line is left for next time. The rows file is
replaced by a rename before the offset is written, so a kill only repeats
rows, which the dedupe absorbs; a file smaller than its offset is read again
from the start. One awk pass over the listings decides what changed (a shell
loop reading each offset was most of a second by itself), and one over the
rows does the sums. Delete the cache and the next run is slow and answers the
same — invariant 4. The limits come from `_limits_readings`, the same function
the tmux bar uses, so the two cannot disagree; only the usage figures leave
`~/.claude.json`, which also holds the account's id and email.

### Whether Claude is signed in

**`~/.claude.json` existing is not a sign-in.** Claude writes it the first
time it runs at all — `firstStartTime`, `machineID`, migration flags —
so `cx doctor` used to report a server nobody had signed in to as signed in.
`_claude_signed_in` in the agent (and `claude_signed_in` in `bootstrap.sh`,
the same check with `grep`, since jq may not be there yet) looks for what a
sign-in leaves: `claudeAiOauth` in `.credentials.json`, `oauthAccount` or
`primaryApiKey` in `~/.claude.json`. Failing that it asks Claude with
`claude auth status`, which prints `{"loggedIn": …}` and exits 1 for false,
so stdout is read rather than the status. That costs about 0.4 s, which is
why the files come first: `cx open` runs `doctor` every time. And only where
`claude --help` lists `auth`, because a Claude Code without that command
takes `auth status` as a prompt and starts a session with it. The test stub
answers `auth status` too, signed in only once `~/.cx-stub-signed-in`
exists.

### Claude's own status, and its hooks

Two more sources, both fast paths over the transcript and neither load-bearing:

- **`~/.claude/sessions/<pid>.json`**, which Claude Code 2.1 keeps per process:
  `sessionId`, the `tmux` pane, `kind` (`interactive` or `bg`) and `status` —
  `idle`, `busy`, or **`waiting`, which is a permission prompt on screen**,
  verified against a real session. Other values exist (`shell` has been seen)
  and are treated as no status at all, so an unknown one costs exactness and
  never correctness. Observed, not documented. The files outlive
  their processes and pids get reused, so `_observe_claude` accepts one only if
  `kill -0` succeeds **and**, where `/proc` exists, `procStart` equals field 22 of
  `/proc/<pid>/stat`. Two real files on the development server passed `kill -0`
  for reused pids. A `bg` session has no tmux at all, and cx used to report one
  as dead while it worked.
- **Claude Code hooks.** `cmd_open` passes `--settings '{"hooks":…}'` routing
  SessionStart, UserPromptSubmit, PreToolUse, PostToolUse(Failure),
  PermissionRequest, Notification, Stop and SessionEnd to `cx-agent event`,
  which writes `~/.local/share/cx/state/<session_id>`. Per launch, so the
  user's own `settings.json` is never touched. `cmd_event` is run **by Claude**,
  and three rules follow from that: **nothing on stdout** (Claude reads it as
  context, and as a decision for PermissionRequest), **exit 0 always** (a
  hook's exit status is an instruction; 2 blocks the action), and **return
  fast** (the notifier is backgrounded). The session id becomes a file name,
  so it is validated like any other input, and `event` is dispatched ahead of
  the agent's jq check because that check dies with exit 1.

**A new directory's trust prompt ends a session that is typed into.** The
first time Claude runs in a directory it has not been told to trust, it opens
on "do you trust this folder?" with **"No, exit" selected** — even with
`--dangerously-skip-permissions`. While that prompt is up it writes **no status
file, fires no hook, and has no transcript**; all three arrive once it is
answered. `cx nudge` pastes a prompt and presses Enter, and that Enter picks
"No, exit": Claude quits, and because the pane execs Claude, the session goes
with it. This broke cx's main flow — `cx open -d` then `cx nudge` — on every new
project, and a real goal-on-stop run found it. Where trust is recorded
(`~/.claude.json`) is inherited from parent directories in ways cx cannot
predict, so cx does not read it. Instead `cmd_open` records `hooks: true` for a
session it started with hooks, and **a hooked session that is running with no
status file, no hook report and no transcript is `starting`**, which is never
steerable. `cx-agent nudge` refuses it too (reason `starting`), so an older
client cannot type into it either; `--force` still overrides. A transcript on
disk overrules the missing report, which is what keeps a deleted state
directory from reading as `starting` (invariant 4).

**The status file outranks the hook.** Pressing Escape at a permission prompt
fires **no hook at all** — not Stop, nothing — so a hook's `blocked` outlives
the prompt it described, while the status file is back to `idle` at once.
Found by driving a real session through a prompt and a denial. A hook's report
is used only where no status file matched, and observe drops one older than
the tmux session it would describe: the file is keyed by conversation, and a
conversation outlives the session that held it.

Neither contradicts invariant 11. A hook is Claude's own event, and
`cx-agent event` runs once per event and exits. The notifier — the user's
executable at `~/.config/cx/notify` on the server, run with
`<target> <state> <message>` — fires only on a transition into `blocked` or
`idle`, because the hooks fire on every tool call.

## Keeping this file current

**Update `CLAUDE.md` as part of the change it describes**, not afterwards. It
is documentation of the architecture, not a snapshot taken once. Specifically:

- A new invariant, or a new reason an obvious approach is wrong → add it.
- A new command, test entry point, or lint step → update **Commands**.
- A change to exit codes, the subcommand contract, or the layout → update it.
- An assumption that turns out to be wrong → correct it rather than leaving a
  future instance to trip over the same thing.

If a change makes something here inaccurate, the change is not finished.

**`test/doc-audit.sh` checks the docs by running them.** It is not in
`test/run.sh` because it needs a real server with Claude signed in and it
spends tokens — but it is the only thing that catches a documented sequence
that no longer works. It found three: `worktree` missing from the usage text,
the environment forms of the global flags undocumented, and `cx new` followed
by `cx wt add` failing because a fresh project has no commit to branch from.
Run it when the docs change.

## Releasing

- **Two version strings, one number.** `CX_VERSION` in `bin/cx` (the client)
  and `CX_AGENT_VERSION` in `server/cx-agent` (the agent). A release sets both
  to the same number, because `cx doctor` compares them for equality and
  flags any server whose agent differs. Between releases the agent may run
  ahead: bump it with each protocol change, since `cx_agent_supports` gates
  on it. Tests read both versions from source (`test/harness.sh`), so never
  hardcode one.
- **`CHANGELOG.md`** (Keep a Changelog): add to `[Unreleased]` as you go, then
  rename it to `[X.Y.Z] - date` and update the compare links at the bottom.
  Behaviour changes go first — they are what breaks someone's script.
- **Release notes** go in `.github/release-notes/vX.Y.Z.md`: the GitHub
  Release body, under `.github/` so `install.sh` never ships it. Link media
  at the tag (`raw.githubusercontent.com/farajzadeh/cx/vX.Y.Z/docs/media/…`),
  not `main`.
- Run `./test/run.sh --all`, `--bash32`, shellcheck and shfmt, then tag
  `vX.Y.Z` on `main`, push the tag, and
  `gh release create vX.Y.Z --notes-file .github/release-notes/vX.Y.Z.md`.
  Publishing it runs `.github/workflows/release.yml`, which attaches the
  `cx-web-<os>-<arch>` binaries and `SHA256SUMS` that `install.sh` fetches.

## Conventions

- Comments explain **why**, especially where the obvious approach is wrong.
  Several non-obvious forms here are load-bearing and would otherwise be
  "simplified" back into bugs.
- `issues/` holds one markdown file per open issue. Delete the file when the
  issue is fixed rather than marking it resolved — git history keeps the
  record, and a directory of stale entries helps nobody.
- `install.sh` copies only `bin lib server completions config.example docs
  web` to users, and never a `web/bin/` from the source tree (that is a
  developer's build, for whatever version); `install_web` downloads the
  release's in its place. `test/` and `issues/` stay repo-only. The driver subagent lives in
  `docs/cx-driver.agent.md` so that it ships; `.claude/agents/cx-driver.md` is
  a symlink to it for this repo's own use, and `cx driver` prints it so a user
  can put it wherever they keep subagents. `cx provision` also copies it to
  each server's `~/.local/share/cx/`, for goals that drive themselves.
- `install.sh` is standalone by necessity — it runs before the repo exists and
  cannot source `lib/compat.sh`. Its duplicated `version_ge` is covered by a
  test asserting the two implementations agree.
