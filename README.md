# Dekhrekh

An always-on-top macOS panel for people who run several Claude Code sessions at once. It shows which
session is waiting on you, which is running out of context, your usage limits, and whether CI went red.
Your agents get the same view from the terminal, so they can coordinate without you.

*Dekhrekh* (देखरेख) is Hindi for looking after something.

<p align="center">
  <img src="docs/screenshot.png" width="320" alt="Dekhrekh panel showing sessions, CI, usage, memory and a server card">
</p>

## Why

- **Claims.** Before touching a repo, a session runs `dekhrekh claims` and records which branch and
  files it is changing, so two agents don't edit the same checkout.
- **CI gates.** After a push, a session runs `dekhrekh ci --wait` and gets the failing step's log
  instead of asking you whether CI passed.
- **Context handoffs.** When a session drops below 30% context, one click has it write a handoff and
  opens a fresh session that continues from it. Results from subagents it still has running are passed on.
- **Account limits.** With two accounts on the same kind of work, a session whose account nears its
  5-hour or weekly limit gets a "Continue on ..." button: it exits and resumes, same conversation, on the other.

It watches the sessions you start in your own terminal. There is no wrapper to adopt.

## What it shows

<img src="docs/sessions.png" width="320" align="right" alt="Sessions with their stage, task progress and subagents: one waiting on a permission, one asking a question, one low on context with a handoff button">

- **Sessions.** Status, context left and what each session is working on, with its stage: the kind
  of work it is doing (exploring, editing, testing, committing, shipping, delegating...) read from its
  recent tool calls, and its progress through its own task list (`testing (pytest) · 4/7 Adding retry
  tests`). For an idle session it is the last stage it was in. A session blocked on a
  permission prompt shows what it is asking for; one that ended its turn with a question shows
  "your turn". Click a session to jump to its tab in Ghostty, iTerm2 or Terminal.app (and its tmux
  pane), or to its project window in VS Code, Cursor, Windsurf, Zed or a JetBrains IDE.
- **Usage.** 5-hour and 7-day limits, when you will hit them at the current rate, a chime at 75% and
  90%, and the running cost of today's sessions at API prices. One line per account, labelled with
  its email, counting each session under the account it actually runs on (see [Accounts](#accounts)).
- **CI and pull requests** for the repos you list: failing runs, PRs waiting on your review, and your
  own PRs that are failing or ready to merge.
- **Memory**, with the apps using the most and a hint when a restart would help.
- **Server card** (optional): memory, load and temperature of a machine you run.

It chimes when a session starts waiting or CI fails, and after a reboot offers to reopen the sessions
you had open. Collapsed, it is a single bar:

<img src="docs/compact.png" width="320" alt="Collapsed panel: 1 waiting, 1 low context">

<br clear="right">

### The office

For a second screen there is the office: an ordinary window you can make full screen, with every
session at a desk as a small pixel character that acts out its stage. Each project has its own
employee, with a name and look that stay the same from day to day, and each subagent is a named
helper; the plates show which model the session and each helper run on. Typing at a desk is editing; a
monitor turned to you is a test run, green or red; a box is a commit, a rocket a push; small helpers
are its subagents. A raised hand and "!" is a permission prompt, "?" a question, "z" a finished turn.
The wall carries the rest: CI, pull requests that need you, usage limits, this Mac's memory and the
server card. A note on the wall lists what changed while you were away (who finished, who is waiting,
tasks done, new CI failures) and clears when you click the window. Click a desk to go to its terminal.

The office is also where you hand out work. The free desk at the end of the row hires someone: pick a
project folder, an account (the one with the most room on its limit is suggested), a model and the
task, and a new Claude Code session starts in a Ghostty tab with that task as its first prompt.
Below the desks, the task board holds what you want done: add a card, drag it onto a desk to type it
into that session as its next prompt (a busy session gets it when its turn ends), or onto the free
desk to hire someone for it. A card moves to Done when its session finishes the turn or reports
100%. The board is kept in the state folder.

Pick the mode from the menu bar item: Widget (the panel), Desktop (the office only) or both. The
button in the panel header and the `"office"` shortcut bring the office up. While it is open,
Dekhrekh shows in the Dock and Cmd-Tab; Esc or ctrl-cmd-F leaves full screen. It draws only what the panel already read, and its animation stops when it is hidden
or covered, or when Reduce Motion is on.

<img src="docs/office.png" alt="The office window: six sessions at desks, one waving with a permission prompt, one asking a question, a red test monitor, a rocket for a push; CI, usage, memory and server on the wall">

## Install

Requires macOS 14+, Xcode Command Line Tools (`xcode-select --install`) and
[Claude Code](https://docs.claude.com/en/docs/claude-code). The CI and PR sections also need the
[GitHub CLI](https://cli.github.com), signed in.

```sh
git clone https://github.com/Ditou007/dekhrekh.git
cd dekhrekh
./build.sh --install   # app to ~/Applications, CLI to ~/.local/bin, starts at login
dekhrekh setup         # connects Claude Code to Dekhrekh
```

Or build it with Homebrew: `brew install --HEAD ditou007/tap/dekhrekh`.

`dekhrekh setup` adds two things to each Claude Code `settings.json`, after writing a backup:

- a status line feed. If you already have a status line, yours keeps working and prints the same
  thing; Dekhrekh records a copy of its input first. It also refreshes every 30 seconds so idle
  sessions keep reporting usage.
- a Notification hook, which records what a session is waiting on.

Run `dekhrekh setup --dry-run` to see the changes first. The first time you click a session, macOS
asks whether Dekhrekh may control your terminal; allow it.

Handoff, move, `tell` and restore type into a terminal tab, so they need [Ghostty](https://ghostty.org).
Built and used on Apple Silicon; Intel should build but is untested.

## Configuration

Without a config file, Dekhrekh watches one Claude profile in `~/.claude` and hides the CI, PR and
server sections. To change that, create `~/.config/dekhrekh/config.json`. Every key is optional:

```json
{
  "profiles": [
    { "name": "work", "title": "Work", "claudeDir": "~/.claude" },
    { "name": "personal", "title": "Personal", "tag": "ME", "claudeDir": "~/.claude-personal",
      "launch": "CLAUDE_CONFIG_DIR=~/.claude-personal claude" }
  ],
  "repos": [
    { "repo": "your-org/api" },
    { "label": "web", "repo": "your-org/web", "branches": ["main"] }
  ],
  "server": { "title": "Home server", "url": "http://homeserver.local:8080/status" }
}
```

| Key | Meaning |
|-----|---------|
| `profiles` | One per Claude Code config folder. `launch` starts Claude Code with that profile (used by handoff, restore and move); `tag` labels its sessions. `title` names the profile's usage line only when its signed-in account can't be read; otherwise the account's email is shown (see [Accounts](#accounts)). `group`: profiles in the same group can take over each other's sessions when one nears its usage limit (two work accounts, not work and personal). Moving needs the profiles to share `projects/` (a symlink), where the conversations live. |
| `repos` | GitHub repos to watch. `ghUser` picks a `gh` account if you have several. With `actors` or `branches`, only those runs count. |
| `server` | Turns on the server card. `parked` lists machines stopped on purpose. |
| `stateDir` | Where Dekhrekh keeps its files (default `~/.claude/state/dekhrekh`). |
| `shortcuts` | Global shortcuts: `jump` brings the next session that needs you to the front (press again to move on), `panel` shows or hides the panel, `office` opens or closes the office window (no default). Defaults `{"jump": "ctrl+opt+j", "panel": "ctrl+opt+l"}`; the menu says if another app already holds one. |

`dekhrekh config` shows what was loaded. Restart the app after editing.

### Accounts

A profile's `.claude.json` names the account a *new* session there starts on. A session that is
already running keeps the account it started on, or the one it last ran `/login` with, even after
another session in the same profile signs in elsewhere. Claude Code's own `/status` reads the
shared file, so it can name an account the session is not using.

So Dekhrekh works out each session's account from when it started and from the `/login` records in
its transcript, against the history of its profile's `.claude.json` (kept in the state folder,
`accounts.json`), and counts its usage there. When that cannot be read it falls back to the
profile's current account, then to `title`.

It only sees switches while it runs (the panel, or any `dekhrekh` command). On its first run every
running session is taken to be on its profile's current account. A session it cannot place, one
that started while a switch went unobserved, keeps the profile's label but its limits are not
counted until it can be.

All of these work, with or without a config file:

- **One profile** (`~/.claude`, or `CLAUDE_CONFIG_DIR` set to anything): one usage line per account
  its sessions run on.
- **Several profiles on different accounts**: one line each; `move` can switch between them.
- **Several profiles on one account**: one shared line listing every profile. `move` skips them:
  switching would free no headroom.
- **Sessions of one profile on different accounts** (after a `/login` in one of them): each counts
  under its own account, and the usage section says "2 accounts in this profile". Handoff warns
  when the new session would start on a different account from the one it replaces.

Recommended, not required: keep one account per config folder, and switch account by starting
Claude Code with another folder rather than with `/login`. Then every session in a profile is on
the same account, and `/status` matches.

<details>
<summary>Server card JSON</summary>

The card polls `url` every 30 seconds. Only `node` is required.

```json
{
  "node": { "mem_used_gb": 11.2, "mem_total_gb": 32, "load1": 2.1, "disk_pct": 41, "uptime_h": 312 },
  "cores": 8,
  "temp_c": 61,
  "containers": { "down": [] },
  "guests": [
    { "id": 101, "name": "ci-runner", "type": "qemu", "status": "running", "mem_gb": 6.1, "maxmem_gb": 12, "host_cpu_pct": 18 }
  ]
}
```
</details>

## Command line

Everything in the panel is available from the terminal, in a form other Claude sessions can read:

```text
$ dekhrekh sessions usage
CLAUDE SESSIONS (4 LIVE)
  Checkout flow: payment retries       WAITING 2m   ctx 61%
    waiting on: Claude needs your permission to use Bash · Bash: npm publish --tag next
    stage: shipping (npm publish --tag next) · 3/6 Publishing the client package
    working on: shop-api: fix/payment-retry - retry and idempotency keys
  Release notes for v2.4               busy         ctx 17%
    2 subagent(s) running: Draft migration notes, Collect merged PRs since v2.3
    stage: editing (CHANGELOG.md)
  Search ranking experiment            busy         ctx 38%
    stage: testing (pytest tests/ranking -q) · 4/7 Adding retry tests
    working on: search: exp/bm25-tuning - ranking weights
  Flaky e2e on CI                      idle         ctx 72%
    asks you: Should I raise its retry count to 3, or quarantine it until the iframe wait is fixed?
    stage: testing (npx playwright test checkout.spec.ts)
    working on: web: ci/e2e-retries - Playwright retries
USAGE
  me@work.example   WORK, ALT   5h 46% (resets 2h 14m)   7d 58% (resets 2d 23h)
```

| Command | What it does |
|---------|--------------|
| `dekhrekh show <session>` | One session's folder, branch, stage, recent prompts, replies and tool calls |
| `dekhrekh claim "<repo>: <branch> - <what>"` / `claims` | Record what this session is changing / list every session's claim. A subagent claims with `--as <name>`: its claim is listed under its session and never replaces the session's. While a session has subagents running, a plain `claim` or `--clear` is refused (a subagent's shell can't be told apart from its session's); the session itself then adds `--session`. Unknown options are refused rather than ignored |
| `dekhrekh ci --wait` / `ci --stats` | Wait for CI on this branch and print the failing step / queue and run times per job |
| `dekhrekh handoff <session> [--force]` | The panel's handoff button; `--force` hands off with subagents running, keeping the old session open to relay their results |
| `dekhrekh move <session> [--to=<profile>]` | The panel's "Continue on ..." button: the session exits and the same conversation resumes on another account of its group. Profiles signed in to the session's own account are skipped: moving there frees no headroom |
| `dekhrekh progress <0-100> ["…"]` | Record how far this session is through the user's last request. Sessions without a report get a number from their task list, or from their helpers finished out of started |
| `dekhrekh tell <session> "…"` | Type a message into another session's tab (from your own terminal) |
| `dekhrekh restore` | Reopen the sessions that were open before a restart |

Add `--json` for scripts. Each session's `stage` there has `phase`, `detail`, `tasks_done`,
`tasks_total`, `current_task` and `tests_failed`, with nulls where there is nothing to show. To let your agents use it, add a few lines to `CLAUDE.md`:

```md
- Before starting work in a repo, run `dekhrekh claims`; record yours with `dekhrekh claim "<repo>: <branch> - <what>"`.
  A subagent adds `--as <its-name>` (and uses the same with `--clear`). While a session has subagents
  running, it claims for itself with `--session`.
- After pushing, run `dekhrekh ci --wait` and report the result.
- To see what another session is doing, run `dekhrekh show <name>`.
- For any request with three or more steps, keep a task list (TodoWrite or TaskCreate), and at each
  milestone run `dekhrekh progress <0-100> "<what is done or next>"`.
```

## Privacy

- Everything stays on your Mac. Dekhrekh reads what Claude Code already records (`claude agents`,
  session files, transcripts), talks to GitHub through your `gh` login for the repos you list, and
  polls your server card URL. Nothing else: no analytics, no account.
- The panel and the office are hidden from screenshots and screen sharing by default, since they
  show prompts and repo names. Turn that off from the menu bar item.
- `tools/demo.sh` runs the panel and the office on made-up sessions, which is how the screenshots
  above were taken.

## Building

`./build.sh` builds into `build/` without installing. Set `DEKHREKH_SIGN_ID` to a code-signing identity
to keep macOS permissions across rebuilds; otherwise it uses an Apple Development certificate if you
have one, else ad-hoc signing. It needs only the Command Line Tools; there is no Xcode project.

`./test.sh` runs the unit checks in `Tests/`. They need no test framework, so they also run without
Xcode. CI runs both on every pull request.

## License

MIT
