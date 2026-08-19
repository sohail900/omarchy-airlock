# Airlock

**A permission agent for coding agents.** Omarchy already ships a native dialog
that asks before a privileged action runs. Airlock is the same thing for Claude
Code, Codex, and OpenCode.

![Airlock panel](preview.png)

## The problem

You run three, four, six agents at once — tmux panes, herdr, worktrees,
different repos. Every one of them stops and waits for you to approve a command
or a file write. Today you get two bad options:

1. Alt-tab through panes hunting for the one that is blocked, while the others
   sit idle burning your attention.
2. Run everything on `--dangerously-skip-permissions` and hope.

Airlock gives you the third option. Every agent's permission request lands in
one panel in your bar. You answer with one keystroke, and the agent unblocks.

It also answers the question the queue alone cannot: **which of my agents is
running right now, and which of them is running unsupervised.** An agent in auto
mode never asks for anything, so it would otherwise be invisible. Airlock lists
it with an `auto` badge.

## Requirements

- Omarchy 4 (Quattro) with `omarchy-shell` running
- `jq`
- At least one of: Claude Code, Codex, OpenCode
- Optional: `tmux` or `herdr`, for jumping to the pane that is blocked

## Install

```bash
omarchy plugin add https://github.com/sohail900/omarchy-airlock.git --enable
```

That places the bar widget and starts the service. Then wire your agent up:

```bash
~/.config/omarchy/plugins/io.github.sohail900.airlock/bin/airlock install-hooks
```

This adds a `PreToolUse` hook to `~/.claude/settings.json`, keeping a timestamped
backup beside it. Restart any running Claude Code session to pick it up.

Check everything is talking to everything:

```bash
~/.config/omarchy/plugins/io.github.sohail900.airlock/bin/airlock doctor
```

Putting `bin` on your `PATH` makes the rest of this document shorter:

```bash
export PATH="$HOME/.config/omarchy/plugins/io.github.sohail900.airlock/bin:$PATH"
```

## Using it

Click the shield in the bar, or bind a key to open the panel from anywhere:

```bash
# ~/.config/hypr/bindings.conf
bindd = SUPER, A, Airlock, exec, omarchy-shell -q airlock.panel open
```

| Key | What it does |
|-----|--------------|
| `y` | Allow the selected request |
| `n` | Deny it |
| `a` | Allow it, and write a rule so this exact command never asks again here |
| `⇧A` | Allow everything in the queue |
| `e` | Jump to the tmux or herdr pane that is blocked |
| `↑` `↓` / `j` `k` | Move through the queue |
| `esc` | Close the panel and leave the queue alone |

Enter and Space deliberately do nothing. The panel takes keyboard focus the
moment a request lands, so a stray Return meant for the editor you were typing
in would otherwise approve whatever an agent just asked for. Approving is always
a deliberate `y`.

## Rules

Most approvals are boring. Rules make the boring ones stop interrupting you.
They live in `~/.config/omarchy/airlock/rules.json` and are re-read on save.

```json
{
  "version": 1,
  "autoOpen": true,
  "rules": [
    { "action": "deny",  "tool": "Bash", "match": "\\b(mkfs|shred)\\b" },
    { "action": "allow", "tool": "Bash", "match": "^git (status|diff|log)\\b" },
    { "action": "allow", "tool": "Bash", "cwd": "/home/you/src/api",
      "match": "^npm test$", "agent": "claude" }
  ]
}
```

A rule matches when every field it names matches:

- `action` — `allow` or `deny`. Required.
- `match` — a regular expression tested against the command, or the file path
  for edits. Omitted or `"*"` matches anything.
- `tool` — `Bash`, `Edit`, `Write`, and so on. Omitted matches any tool.
- `agent` — `claude`, `codex`, `opencode`. Omitted matches any agent.
- `cwd` — a directory. Matches that directory and everything under it.
- `note` — free text, shown to the agent as the reason.

**Deny always beats allow**, whatever the order in the file. A permission tool
that can be widened by accident is worse than no permission tool, so widening
never silently beats narrowing.

Pressing `a` in the panel writes the narrowest useful rule: this exact command,
this agent, this tool, this directory. Anything broader is a hand edit you make
knowingly.

The shipped defaults deny `rm -rf /`, `mkfs`, `shred`, and writes straight to a
block device, and allow read-only things like `git status`, `ls`, and `cat`.

## Which agents work

| Agent | Asking | Listed as running |
|-------|--------|-------------------|
| Claude Code | Yes — blocking `PreToolUse` hook | Yes, with its permission mode |
| Codex | Via the generic exit-code hook | Yes |
| OpenCode | Via the generic exit-code hook | Yes |

Claude Code is the one wired up by `install-hooks` and the one this was built
and tested against. Codex and OpenCode use `bin/airlock-hook <agent>`, which
speaks the generic contract — exit 0 allows, exit 2 blocks with the reason on
stderr — so point their hook configuration at it:

```bash
bin/airlock-hook codex
bin/airlock-hook opencode
```

Every agent that runs the hook shows up in the **Running** list with its
permission mode, including the ones in auto mode that never ask for anything.

## When it breaks

Airlock can stop working. It cannot silently widen your permissions.

If the shell is down, the IPC call fails, `jq` is missing, or nobody answers
within `AIRLOCK_TIMEOUT` (default 300s), the hook exits 0 printing nothing and
the agent falls back to asking in its own pane exactly as it does today. Failure
is always a pass-through to the normal prompt, never an approval.

An agent already running in `bypassPermissions` or `dontAsk` is left alone —
you already said you did not want to be asked. It still appears in the Running
list so you can see it is going.

If an agent is killed while waiting, its hook withdraws the card on the way out.
If it is killed so hard it cannot (`SIGKILL`), the request is swept after
`maxAgeSec`, default 30 minutes.

## Command line

```
airlock status         What is waiting right now
airlock agents         Which agents are running, and in what mode
airlock allow          Approve the oldest waiting request
airlock deny           Reject it
airlock open           Open the panel
airlock rules          Print the active rules file
airlock log            Recent decisions
airlock install-hooks  Route Claude Code through Airlock
airlock remove-hooks   Put Claude Code back
airlock doctor         Check every moving part
```

`allow` and `deny` make the decision path scriptable, which is what you want
when you are on the machine over ssh with no bar to click.

## Settings

Bar widget settings live on its entry in `~/.config/omarchy/shell.json`:

| Setting | Default | Meaning |
|---------|---------|---------|
| `hideWhenEmpty` | `false` | Hide the bar icon when nothing is waiting |
| `urgentAfterSec` | `60` | Mark a request urgent after this long |

Service settings live in `rules.json` beside the rules:

| Setting | Default | Meaning |
|---------|---------|---------|
| `autoOpen` | `true` | Open the panel when a request arrives |
| `maxAgeSec` | `1800` | Drop a request nobody can still be blocked on |
| `sessionTtlSec` | `900` | Forget an agent that has gone quiet this long |

State lives in `~/.local/state/omarchy/airlock/` — the published queue, and a
tab-separated log of every decision.

## Remove

```bash
airlock remove-hooks
omarchy plugin remove io.github.sohail900.airlock
```

Configuration and state are left behind. Delete them if you want them gone:

```bash
rm -rf ~/.config/omarchy/airlock ~/.local/state/omarchy/airlock
```

## Development

```bash
node test/rules.test.js   # rule semantics, no shell needed
./test/e2e.sh             # the whole path, against a running shell
./test/deploy.sh          # copy the working tree into the plugins directory
```

`test/e2e.sh` drives `bin/airlock-hook` with real Claude Code payloads and
checks what comes back out: rules deciding without a human, a request waiting
for one, denial reaching the agent, an abandoned agent withdrawing its own card,
and every failure mode passing through instead of approving.

On Omarchy 4.0.0 alpha, `omarchy plugin rescan` serves a cached compile of
changed third-party QML. Run `omarchy-restart-shell` after editing a `.qml` file.

## How it works

```
Claude Code PreToolUse hook ─┐
Codex ───────────────────────┼─→ omarchy-shell airlock request '<json>'
OpenCode ────────────────────┘            │
                                          ▼
                              Airlock service (QML, keepLoaded)
                              rules → decide now, or queue
                                          │
                            ┌─────────────┴──────────────┐
                            ▼                            ▼
                    bar icon + badge            the panel you answer in
                                                         │
                                          decision → response file → hook
```

The hook blocks on a done-file while the shell holds the request, the same
handshake the first-party image picker uses. The IPC call itself returns
immediately, because `omarchy-shell` gives callers two seconds and a human
reading a diff needs rather more than that.

Plugins run as unsandboxed code inside your long-lived shell process. Read the
source before you enable it — it is about 700 lines of QML and shell, and the
rule engine is 110 lines of dependency-free JavaScript you can run under node.

## License

MIT. See [LICENSE](LICENSE).
