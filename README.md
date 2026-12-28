# Claude Code: read replies aloud on Ubuntu

Type `/read-aloud` in a Claude Code session, and your machine speaks the last response out loud.

To hear every new response automatically, type `/read-aloud auto`. You can then work in another tab and still hear the result. Automatic reading is off by default, and you turn it on for one session at a time.

> **Linux only.** This project currently works only on Linux. It does not support macOS or Windows. The installer uses `apt`, and the project is written for Ubuntu.

## How it works

The installer registers two [hooks](https://code.claude.com/docs/en/hooks) and one command. All of them use [`read-aloud.sh`](read-aloud.sh):

- **Stop hook.** Claude Code runs it each time Claude finishes a turn. If automatic reading is on for that session, the hook takes the final text of the turn (`last_assistant_message`), removes code blocks and markdown symbols, and sends the text to [Piper](https://github.com/OHF-Voice/piper1-gpl), a local text-to-speech engine, in the background. Claude Code does not wait for the speech to finish.
- **`/read-aloud` command.** The skill in [`skills/read-aloud/`](skills/read-aloud/SKILL.md) defines the command.
- **`UserPromptExpansion` hook.** When you type `/read-aloud`, this hook reads the last response from the session transcript and speaks it. With `auto` or `off`, it turns automatic reading on or off for the session. It shows you the result, then blocks the command, so nothing goes to Claude.

## Speech engine

Piper runs on your machine and has natural voices.[^telemetry] It needs about 100 MB with one voice. Speech starts about 1 to 2 seconds after a reply. Piper makes the full audio file before the script plays anything, so a longer reply has a longer delay. The delay was measured on a laptop with an Intel Core i7-1185G7 CPU and no GPU.

## Requirements

- Ubuntu with a working audio output and `aplay` (from `alsa-utils`). Use headphones if other people can hear your speakers.
- `jq` and `setsid` (from `util-linux`).
- [uv](https://docs.astral.sh/uv/getting-started/installation/), to install Piper.
- A Claude Code version that sends `last_assistant_message` to Stop hooks and supports `UserPromptExpansion` hooks.
- Your organization must not set `allowManagedHooksOnly` or `disableAllHooks` in managed settings. These settings block user hooks.

## Install

Run [`install.sh`](install.sh) from this directory with the voice:

```bash
./install.sh en_US-amy-medium
```

Options:

| Option | Use |
| --- | --- |
| `VOICE` | A Piper voice. See the [voice samples](https://rhasspy.github.io/piper-samples/). The default is `en_US-lessac-medium`. |
| `--speed N` | How fast the voice speaks, from `0.5` to `3`. `1` is normal, and `1.5` is 1.5 times faster. The default is `1.5`, because Piper speaks slowly at normal speed. |
| `-y` | Do not ask questions. Use the default answer for each one. The default answer to installing uv is no, so install uv first if you do not have it or Piper. |
| `-h` | Show the usage. |

Other examples:

```bash
./install.sh en_US-amy-medium --speed 1.7
./install.sh            # the wizard asks for the voice and the speed
```

The script does these steps:

1. Installs missing apt packages (`jq`, `alsa-utils`) with `sudo apt-get update` and `sudo apt-get install`. With `-y`, apt does not ask either.
2. Installs Piper with uv, if it is not installed.
3. Downloads the voice, if it is not downloaded yet.
4. Copies or symlinks `read-aloud.sh` to `~/.claude/hooks/`, and the `/read-aloud` skill to `~/.claude/skills/read-aloud/`.
5. Adds the Stop hook and the `UserPromptExpansion` hook to `~/.claude/settings.json`. It keeps your other settings and hooks, including hooks of other tools. It makes one backup, `settings.json.bak`, which each run replaces, so old copies of any tokens in `settings.json` do not pile up.
6. Plays a test sentence.

When the script needs a decision, it asks you. For example:

- Which voice and speed to use, if you did not give them.
- Whether to run `sudo apt install` for missing packages.
- Whether to install uv with its official installer, if uv is missing. The default answer is no.
- Whether to copy or symlink the files. A symlink follows changes in this directory.
- Whether to replace a file or a hook that is already installed and different.

You can run the script again to change the voice or the speed. It skips the steps that are already done. The defaults are the voice and speed of the read-aloud hook that is already registered, so you only need to give the setting that you want to change. Without `-y`, the script needs a terminal for its questions. If you set `CLAUDE_CONFIG_DIR`, the script uses that directory in place of `~/.claude`.

After the install, run `/hooks` in Claude Code to make sure that the `Stop` and `UserPromptExpansion` hooks are there. Claude Code usually loads hook changes automatically. If they are not there, restart Claude Code.

## Use the command

Automatic reading is off in every new session.

| Command | Result |
| --- | --- |
| `/read-aloud` | Reads the last response in this session once. It does not change automatic reading. |
| `/read-aloud auto` | Reads every new response in this session automatically, and says "Automatic reading is on for this session." `on` does the same. |
| `/read-aloud off` | Turns automatic reading off for this session, and stops a response from this session that is being read |
| `/read-aloud status` | Shows whether automatic reading is on or off for this session |

The arguments can be in any case, so `/read-aloud OFF` also works. The command does not send anything to Claude and does not change `settings.json`. The hook shows the result, such as "Automatic reading is off for this session.".

Each session with automatic reading on has a file in `~/.local/state/agent-read-aloud/sessions/` (or `$XDG_STATE_HOME/agent-read-aloud/sessions/`). The file name is the session ID. Each time you turn automatic reading on, the hook deletes the files of sessions that have not spoken for 30 days.

From a shell or a keyboard shortcut, use these commands:

| Command | Result |
| --- | --- |
| `~/.claude/hooks/read-aloud.sh --stop` | Stops the response that is being read. Automatic reading stays on. |
| `~/.claude/hooks/read-aloud.sh --off` | Turns automatic reading off for all sessions, and stops the response that is being read |
| `~/.claude/hooks/read-aloud.sh --status` | Shows how many session switches are on. A switch can belong to a session that has ended. |

For example, add `--stop` as a custom shortcut in GNOME Settings > Keyboard, to stop a long reply with one key. GNOME runs a shortcut without a shell, so `~` does not work there: give the full path, such as `/home/you/.claude/hooks/read-aloud.sh --stop`.

## Settings

The installer writes all these variables at the start of both hook commands in `settings.json`, even the ones at their default values. Claude Code passes its own environment to hooks, so this keeps a variable that is exported in your shell from changing the hook. To change them, run `install.sh` again, or edit both commands in the same way.

| Variable | Default | Use |
| --- | --- | --- |
| `SPEAK_SPEED` | `1.5` | Speed multiplier, from `0.5` to `3` |
| `PIPER_VOICE` | `en_US-lessac-medium` | Piper voice name. The voice must be downloaded. |
| `PIPER_DATA_DIR` | `~/.local/share/piper-voices` | Directory with the Piper voice files |
| `PIPER_BIN` | `~/.local/bin/piper` | Path to the `piper` command |

For example: `"command": "PIPER_VOICE=en_US-amy-medium SPEAK_SPEED=1.7 ~/.claude/hooks/read-aloud.sh"`. A new Piper voice must be downloaded first. `install.sh <voice>` does this.

The script sets Piper's `--length-scale` to 1 divided by the speed. This changes the length of spoken sounds but not the pauses. In testing, `1.5` made a sentence about 1.36 times shorter.

## Manual setup

Use these steps if you want to do the install yourself, or if `install.sh` fails.

### 1. Install the base dependencies

```bash
sudo apt install jq alsa-utils
```

### 2. Install Piper

> **Note:** do not use `sudo apt install piper`. The Ubuntu `piper` package is a different program that configures gaming mice.

1. Install the [Piper](https://github.com/OHF-Voice/piper1-gpl) command line tool:

   ```bash
   uv tool install piper-tts
   ```

   This puts `piper` in `~/.local/bin`.

2. Download a voice:

   ```bash
   ORT_DISABLE_TELEMETRY=1 uvx --from piper-tts python -m piper_tts.download_voices en_US-amy-medium --data-dir ~/.local/share/piper-voices
   ```

3. Make sure that Piper works:

   ```bash
   wav=$(mktemp --suffix=.wav)
   echo 'Piper works.' | ORT_DISABLE_TELEMETRY=1 piper --data-dir ~/.local/share/piper-voices -m ~/.local/share/piper-voices/en_US-amy-medium.onnx -f "$wav" && aplay "$wav"
   rm -f "$wav"
   ```

### 3. Install the files

```bash
mkdir -p ~/.claude/hooks ~/.claude/skills/read-aloud
install -m 755 read-aloud.sh ~/.claude/hooks/read-aloud.sh
install -m 644 skills/read-aloud/SKILL.md ~/.claude/skills/read-aloud/SKILL.md
```

To get updates from this directory automatically, use symlinks instead of `install`.

Test the speech part of the script. Set `PIPER_VOICE` to the voice from step 2:

```bash
echo 'The hook works.' | PIPER_VOICE=en_US-amy-medium ~/.claude/hooks/read-aloud.sh --speak
```

You should hear "The hook works." This mode runs in the foreground and shows errors.

### 4. Register the hooks

Add both hooks to `~/.claude/settings.json`. If the file does not exist, create it with this content. If it already has a `hooks` key, add the `Stop` and `UserPromptExpansion` entries to it.

Use the same variables at the start of both commands:

```json
{
  "hooks": {
    "Stop": [
      {
        "hooks": [
          {
            "type": "command",
            "command": "PIPER_VOICE=en_US-amy-medium ~/.claude/hooks/read-aloud.sh"
          }
        ]
      }
    ],
    "UserPromptExpansion": [
      {
        "matcher": "^read-aloud$",
        "hooks": [
          {
            "type": "command",
            "command": "PIPER_VOICE=en_US-amy-medium ~/.claude/hooks/read-aloud.sh --command"
          }
        ]
      }
    ]
  }
}
```

Run `/hooks` in Claude Code to make sure that both hooks are there. If they are not there, restart Claude Code.

### 5. Try it

Ask something short in Claude Code, such as "say hi". When Claude finishes, type `/read-aloud`. You should see "Reading the last response." and hear the reply. Then type `/read-aloud auto`. You should see and hear "Automatic reading is on for this session.".

## Uninstall

1. Delete the `Stop` and `UserPromptExpansion` entries whose command runs `~/.claude/hooks/read-aloud.sh` from `~/.claude/settings.json`.
2. Delete `~/.claude/hooks/read-aloud.sh`, `~/.claude/skills/read-aloud/`, and `~/.local/state/agent-read-aloud/`. If `XDG_RUNTIME_DIR` is not set in your session, also delete `~/.cache/agent-read-aloud/`. Otherwise, its runtime files are removed when you log out.
3. Optional: remove Piper. Run `uv tool uninstall piper-tts` and delete `~/.local/share/piper-voices/`.
4. Optional: delete `~/.claude/settings.json.bak` and `~/.claude/hooks/read-aloud.sh.bak`, if they exist. Older versions of the installer left timestamped backups, `settings.json.bak-<time>`, which can hold old tokens. Delete them too.

## Limits

- **Only the final text is spoken.** Text that Claude writes before a tool call in the same turn is not read.
- **`/read-aloud` reads the transcript.** Claude Code writes the transcript a little later than it shows the text. If you type `/read-aloud` immediately after a response, it can read the response before it. The transcript format is internal to Claude Code, so an update can break this command. Automatic reading does not use the transcript.
- **One reading at a time.** A new reply from any session stops the reply that is being read.
- **The setting may not survive `/clear` or `--resume`.** The setting belongs to a session ID. If Claude Code gives the session a new ID, type `/read-aloud auto` again. This has not been confirmed for each case.
- **Code is skipped.** The script says "code block omitted" in place of each fenced code block, with `` ``` `` or `~~~` fences. A line such as `` ```js``` `` is inline code, not a fence, so the rest of the reply is still read.
- **Some symbols change.** The script removes `*` and `` ` ``, and the `>` and `#` marks at the start of a line. It reads `_` and `|` as spaces, so `snake_case` is read as "snake case".
- **Hooks run with your user permissions.** Put only scripts that you trust in `~/.claude/hooks`.

## Troubleshooting

- **You hear nothing after a reply:** type `/read-aloud status`. Automatic reading is off until you turn it on with `/read-aloud auto` in each session.
- **`/read-aloud` says that there is no response to read:** the session has no finished response yet, or the hook cannot read the session transcript.
- **`/read-aloud` gets an answer from Claude instead of "Reading the last response.":** the `UserPromptExpansion` hook is not registered or not loaded. Run `/hooks` to check, and run `install.sh` again if it is missing.
- **Automatic reading is on, or the command says "Reading the last response.", but you hear nothing:** run the step 3 test (`--speak`) with the variables from your Stop hook command in `~/.claude/settings.json` to see errors from Piper. If that is silent too, run the Piper test from step 2.
- **`/read-aloud off`, `--off`, or `--stop` says that the reader lock is busy:** another read-aloud process held the lock for more than 5 seconds, so the reply that is being read did not stop. `/read-aloud off` and `--off` still turned automatic reading off. To stop the reply, run `--stop`. `--off` and `--stop` exit with code 1 in this case.
- **A command says that the runtime directory is not private:** `$XDG_RUNTIME_DIR/agent-read-aloud` (or `~/.cache/agent-read-aloud`) must be a directory that you own, with no group or other write permission. Run `chmod 700` on it, or delete it. Until then, no reply is read, but `/read-aloud off` and `--off` still turn automatic reading off.
- **`/read-aloud auto` says that the state directory is not writable:** `~/.local/state/agent-read-aloud/sessions` (or the same path under `$XDG_STATE_HOME`) must be writable by you.
- **`install.sh` says that `hooks` must be an object, or that `hooks.Stop` must be a list:** fix that part of `~/.claude/settings.json`, then run the script again. Claude Code expects the same shape.
- **`install.sh` says "no terminal for the wizard":** run it in a terminal, or add `-y` to use the default answers.
- **`install.sh` says that managed settings block user hooks:** ask your administrator. The hooks cannot run while `allowManagedHooksOnly` or `disableAllHooks` is set.
- **`install.sh` cannot download a Piper voice:** check the voice name and your network, then run the script again.

## Contributing

See [AGENTS.md](AGENTS.md) for the layout, tests, and conventions. Run `tests/install_test.sh` before you open a pull request.

## License

[Apache-2.0](LICENSE)

[^telemetry]: Piper uses Microsoft's ONNX Runtime library. Its official builds [send usage data to Microsoft by default](https://github.com/microsoft/onnxruntime/blob/main/docs/Privacy.md). `install.sh` and `read-aloud.sh` set `ORT_DISABLE_TELEMETRY=1` to turn this off for every Piper process that they start. If you run `piper` yourself, set this variable too, as the manual setup commands do.

---

Co-authored with Claude
