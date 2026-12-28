# Repository Guidelines

This file is guidance for people and agents working on agent-read-aloud. It holds what the
code cannot say on its own: invariants, conventions, and deliberate oddities. If it stops matching
the code, decide which one is right and fix the other in the same change.

## Documentation Ownership

Keep the README user-oriented: what the hook does, installation, settings, limits, and
troubleshooting. Put contribution material here and link to it from the README instead of
duplicating it.

## Layout

- `read-aloud.sh` is the Claude Code Stop hook. It reads the hook JSON on stdin, cleans
  `last_assistant_message` for speech, and re-runs itself detached with `--speak` to run
  Piper, the only speech engine. All synthesis code lives in its `--speak` branch. The same script is the
  `UserPromptExpansion` hook for `/read-aloud` (`--command`), which reads the last response from the
  session transcript or changes the switch, and a small CLI (`--stop`, `--off`, `--status`).
- `skills/read-aloud/SKILL.md` defines `/read-aloud`. Its body is only a fallback: when the
  expansion hook is registered, the hook blocks the expansion and the model never sees it.
- `install.sh` installs Piper and a voice, installs the hook script and the
  `/read-aloud` skill (always: nothing is read unless the user asks, and the command is the only way
  to ask), and registers the hooks in `~/.claude/settings.json` (or `$CLAUDE_CONFIG_DIR/settings.json`).
  Every decision goes through the wizard helpers (`ask_yn`, `ask_choice`, `ask_text`), so `-y` can
  answer it. The helpers read the terminal inside `$(...)`, where `die` cannot stop the script, so
  the main code opens `/dev/tty` once before the first question; keep that check in front of any new
  question.
- `tests/install_test.sh` tests both scripts in a temporary `HOME`.

## Commands

There is no build step. From the repository root:

- `tests/install_test.sh` runs the suite. It needs `jq`, `setsid`, and `python3`, but no audio
  device, network, or `sudo`.
- `shellcheck install.sh read-aloud.sh tests/*.sh` lints the scripts.
- `pre-commit install` enables the local hygiene and ShellCheck hooks.

## Style

Bash with `#!/usr/bin/env bash`, two-space indentation, and `snake_case` functions. Uppercase is
for script-level settings and constants. Keep comments to one line unless they explain why the
code protects a contract. `install.sh` runs under `set -euo pipefail`: a pipeline that may match
nothing, such as `grep`, needs `|| true`, or the script exits silently. `read-aloud.sh` does not
use `set -e`, because a hook must stay quiet and fail soft.

## Testing

The suite installs a stub `piper` in the temporary `HOME` that records its arguments and stdin. Use the
stub to check what the hook would speak, not real audio. Run every `install.sh` call with
`</dev/null`, because a stub that reads stdin hangs on an open terminal. A fake `piper_tts` package
on `PYTHONPATH`, with a fake voice downloader, covers the Piper install path; real Piper and real
audio still need a test by hand, so say so in the PR. Stubs for `sudo`, `uv`, and `curl` fail, so
a failed install cannot reach the real system or the network. Helpers that read `settings.json` must
skip entries and handlers that are not objects, as the installer does.

A test must protect a contract: the hook JSON in and out, what the installer writes into
`settings.json` and keeps there, the Piper command line, what is spoken, the CLI modes and exit
codes, the per-session switch, or a security rule. Do not test the environment or a stub, something
obvious, incidental wording, internal files such as `reader.pid` or `reader.lock`, timing races, or
deliberate misconfiguration. A check that says an install keeps something must run after an install
that rewrites the file and succeeds (`STATUS` is 0), or it passes when the install fails. Prefer one
check for each contract, and compare the exact result instead of searching for parts of it.

## Invariants

**Hook contract.** The Stop hook reads only `session_id` and `last_assistant_message`, with one `jq`
call in `read_fields`, NUL-separated, so the text may hold newlines. It does not check
`stop_hook_active`: it never blocks, so it cannot loop, and when another Stop hook makes Claude
continue, the next Stop carries the final reply, which must be read. It returns at once: the reader
runs in a new session (`setsid`), so its PID is its process group ID, and stopping a reading kills
that whole group, which stops Piper and the player. The reader gets the text on stdin, never as
an argument (arguments are visible to other users and limited to 128 KiB), and each Piper reading
writes its own temporary WAV, which the reader removes when it exits or is stopped.

**Transcript.** The `/read-aloud` hook gets no `last_assistant_message`, so with no argument
`last_response` reads the last response from `transcript_path`. Do not use the transcript in the
Stop hook: Claude Code writes it asynchronously, so at Stop time it may not hold the final reply.
The transcript has one entry for each content block, and the blocks of a message share its ID. Text
before a tool call, subagent text, API errors, and synthetic messages are not responses, and the
last line can be incomplete. The format is internal to Claude Code, so keep every use of it in
`last_response`.

**Switch.** The switch controls only automatic reading, which is off unless the session turned it on
with `/read-aloud auto` (or `on`). `/read-aloud` with no argument reads the last response once: it
needs no switch and never changes one, so it calls `start_reading` without a switch file. A session
is on when the file `${XDG_STATE_HOME:-~/.local/state}/agent-read-aloud/sessions/<session_id>`
exists. The session ID becomes a path, so `session_file` accepts only `[A-Za-z0-9-]`; keep every
path through it. The Stop hook checks the file early to exit fast, and checks it again under the
reader lock just before it starts the reader. So `/read-aloud off` and `--off` can remove switches
first, without the lock, and then stop the current reading under the lock: no reading can start
after the removal. If that stop fails, automatic reading is still off, and the message says that the
reply being read could not be stopped. Speaking updates the file's time with `touch -c`, which never
creates it, so a late reply cannot bring back a switch that off removed. Turning a session on
deletes files older than 30 days. A switch can outlive its session, so `--status` reports switches,
not running sessions. `/read-aloud` changes the switch inside a hook, not inside the skill: hooks
run outside the Claude Code sandbox, but an injected skill command runs through the Bash tool, which
a sandbox can stop from writing the switch or killing the reader. The hook then blocks the
expansion, so the command costs no model turn. `command_args` arrive as JSON data, so never put them
in a shell string. Only a successful change to on speaks a confirmation; it stops a reading in
progress, as any new reading does.

**Readings.** One reading plays at a time, for all sessions: a new reply stops the current one.
Runtime files live in a private directory, `${XDG_RUNTIME_DIR:-~/.cache}/agent-read-aloud` (mode
700, refused if another user owns it or can write to it), never in a shared `/tmp` path.
`reader.pid` records the reader's PID, its start time from `/proc/<pid>/stat`, and the session that
started it. A stop signals the group only when the start time still matches, so a reused PID is
never signalled; `/read-aloud off` stops only a reading from its own session, while `--stop` and
`--off` stop any. `reader.lock` (`flock`) covers stop, launch, and record update together, and the
launcher keeps it until the new reader leads its own group, so two replies that end at the same time
cannot both play. Nothing that outlives the launch may hold the lock: start the reader with `9>&-`
and feed it with a here-string, not a pipeline, whose writer would inherit the lock and could
deadlock with a reader that takes the lock on exit.

**Settings.** Options reach the hook only as environment variables in the hook command
(`SPEAK_SPEED` and the `PIPER_*` variables). The installer writes every one of
them, defaults included, because Claude Code passes its own environment to hooks and an exported
variable would otherwise win. The `/read-aloud` hook command is the Stop hook command plus
`--command`, with the matcher `^read-aloud$`. `install.sh` changes only the Stop and
`UserPromptExpansion` entries that hold one of its own handlers: a command that runs the installed
hook path, written as the installer writes it or with `~/` (as in the README's manual setup),
optionally followed by `--command`. A basename match is not enough, because other tools can have a
`read-aloud.sh` too; any other entry, even one without a `hooks` array or with an empty one, stays
exactly as it is. The installer's default voice and speed come from the registered
read-aloud Stop command, never from another hook. It keeps every other setting and hook, reads `settings.json` again just before it
merges (a Piper install can take minutes), keeps one backup, `settings.json.bak`, replaced on
each run so old copies of tokens do not pile up, and replaces the file atomically: it follows a
symlink, writes a temporary file in the same directory with the same mode, and renames it over the
target.

**Speed.** `SPEAK_SPEED` is a multiplier. The hook converts it for Piper
(`--length-scale = 1 / speed`). The range is 0.5 to 3, checked
once at the top of the hook for every mode; `install.sh` runs the same check through `read-aloud.sh
--check`, so never copy the range into the installer. The default is 1.5,
because Piper speaks slowly at 1. Only the hook holds that default; `install.sh` asks for it with `read-aloud.sh
--default-speed`.

**Piper detection.** A `piper` command counts only if its Python can import `piper_tts`. This
rejects the unrelated Ubuntu `piper` package, a gaming mouse tool.

**Telemetry.** ONNX Runtime, which Piper uses, sends usage data to Microsoft by default. Both scripts
export `ORT_DISABLE_TELEMETRY=1` before they start anything from Piper, and override a value from the
user's environment. Keep it in both: the installer also runs Piper's Python code. The
README commands that run Piper directly set it too.

## Commits & Pull Requests

Use Conventional Commit subjects (`feat: add ...`, `fix: handle ...`, `docs: clarify ...`);
`feat!:` or a `BREAKING CHANGE:` footer for incompatible changes. Target `main` with a concise
problem/solution description and verification commands. Keep PRs scoped, with tests and
ShellCheck passing.

Release Please automates versioning: merging `feat:` or `fix:` to `main` opens a release PR that
bumps `version.txt` and the changelog; merging that PR tags and releases.
