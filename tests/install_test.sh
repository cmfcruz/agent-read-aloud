#!/usr/bin/env bash
# Tests install.sh and read-aloud.sh in a temporary HOME.
# A stub Piper records what the hook would speak, so the test needs no audio device,
# no network, and no sudo. Requires jq, setsid, and python3.

set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd -P)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

export HOME=$WORK/home XDG_RUNTIME_DIR=$WORK/run XDG_STATE_HOME=$WORK/state
unset CLAUDE_CONFIG_DIR
mkdir -p "$HOME/.claude" "$HOME/.local/bin" "$XDG_RUNTIME_DIR" "$WORK/bin" "$WORK/py/piper_tts"
SETTINGS=$HOME/.claude/settings.json
HOOK=$HOME/.claude/hooks/read-aloud.sh
VOICES=$HOME/.local/share/piper-voices
SESSIONS_DIR=$XDG_STATE_HOME/agent-read-aloud/sessions
RUN_DIR=$XDG_RUNTIME_DIR/agent-read-aloud
SPOKEN=$WORK/spoken

# Fake piper-tts: a Python package that Piper's launcher can import, with a voice downloader.
# Every Piper process, real or stub, records whether ONNX Runtime telemetry is off.
TELEMETRY=$WORK/telemetry
export ORT_DISABLE_TELEMETRY=0
cat >"$WORK/py/piper_tts/__init__.py" <<EOF
import os
with open("$TELEMETRY", "a") as log:
    log.write(os.environ.get("ORT_DISABLE_TELEMETRY", "unset") + "\\n")
EOF
cat >"$WORK/py/piper_tts/download_voices.py" <<'EOF'
import argparse, json, os, pathlib
parser = argparse.ArgumentParser()
parser.add_argument("voice")
parser.add_argument("--data-dir", default=".")
args = parser.parse_args()
data = pathlib.Path(args.data_dir)
data.mkdir(parents=True, exist_ok=True)
for suffix in (".onnx", ".onnx.json"):
    (data / (args.voice + suffix)).write_text("fake")
# Simulates a settings change while a slow Piper install runs
edit = os.environ.get("EDIT_SETTINGS_DURING_INSTALL")
if edit:
    settings = json.loads(pathlib.Path(edit).read_text())
    settings["addedDuringInstall"] = True
    pathlib.Path(edit).write_text(json.dumps(settings))
EOF
export PYTHONPATH=$WORK/py

# Stub Piper: records its arguments and stdin in SPOKEN. STUB_SLEEP delays it, so that a test can
# stop a reading in progress.
cat >"$HOME/.local/bin/piper" <<EOF
#!/usr/bin/env python3
import os, sys, time
time.sleep(float(os.environ.get("STUB_SLEEP", "0")))
text = sys.stdin.read()
with open("$TELEMETRY", "a") as log:
    log.write(os.environ.get("ORT_DISABLE_TELEMETRY", "unset") + "\\n")
with open("$SPOKEN", "w") as spoken:
    spoken.write("ARGS: " + " ".join(sys.argv[1:]) + "\\n" + text)
EOF
chmod +x "$HOME/.local/bin/piper"
printf '#!/usr/bin/env bash\nexit 0\n' >"$WORK/bin/aplay"
chmod +x "$WORK/bin/aplay"
# A failed install must not reach the real system or the network
for cmd in sudo uv curl piper; do
  printf '#!/usr/bin/env bash\necho "test: %s is blocked" >&2\nexit 1\n' "$cmd" >"$WORK/bin/$cmd"
  chmod +x "$WORK/bin/$cmd"
done
export PATH=$WORK/bin:$PATH

FAILED=0
# Reports LABEL as passed if the command before it succeeded: some_test; result "LABEL"
result() {
  if [ $? -eq 0 ]; then
    echo "ok   - $1"
  else
    echo "FAIL - $1"
    FAILED=1
  fi
}

# The test environment sets ORT_DISABLE_TELEMETRY=0, so this also checks that the scripts override it
telemetry_off() { [ "$(sort -u "$TELEMETRY")" = 1 ]; }

# --- install.sh ---

# Runs the installer. STATUS holds its exit status, so that a failed install that left the settings
# as they were cannot pass a "keeps" check.
run_install() {
  "$ROOT/install.sh" "$@" </dev/null >"$WORK/install.log" 2>&1
  STATUS=$?
}
# Prints the read-aloud handlers in the settings: event, matcher, and command
registered() {
  jq -r --arg hook "$HOOK" '.hooks | {Stop, UserPromptExpansion} | to_entries[] | .key as $event
    | .value[] | objects | (.matcher // "-") as $matcher | .hooks[]? | objects | .command | strings
    | select(endswith(" " + $hook) or endswith(" " + $hook + " --command"))
    | "\($event) \($matcher) \(.)"' "$SETTINGS"
}
# Prints the handlers that the installer should write for VOICE and SPEED
expected() {
  local cmd="PIPER_VOICE=$1 PIPER_BIN=$HOME/.local/bin/piper PIPER_DATA_DIR=$VOICES SPEAK_SPEED=$2 $HOOK"
  printf 'Stop - %s\nUserPromptExpansion ^read-aloud$ %s --command\n' "$cmd" "$cmd"
}

cat >"$SETTINGS" <<'EOF'
{
  "permissions": { "allow": ["Bash(ls:*)"] },
  "hooks": { "Stop": [ { "hooks": [ { "type": "command", "command": "notify-send done" } ] } ] }
}
EOF
run_install -y
[ "$(registered)" = "$(expected en_US-lessac-medium 1.5)" ]
result "install registers both hooks with every setting, defaults included"

cp "$SETTINGS" "$WORK/before.json"
run_install -y en_US-test-medium --speed 2
[ "$(registered)" = "$(expected en_US-test-medium 2)" ]
result "a second install replaces both hooks with the new voice and speed"
[ "$STATUS" -eq 0 ] && [ "$(compgen -G "$SETTINGS.bak*")" = "$SETTINGS.bak" ] && cmp -s "$SETTINGS.bak" "$WORK/before.json"
result "install keeps one settings backup, from before the last run"

# The changed matcher makes this run rewrite the file. Our Stop handler uses the README's ~/ spelling
# and shares one entry with the plain hook, which must stay when ours is replaced.
# Another tool's Stop hook comes first with its own read-aloud.sh and SPEAK_SPEED, so a basename
# match would take that speed, and another tool's expansion hook must stay.
jq --arg hook "$HOOK" '(.hooks.Stop[].hooks[] | select(.command | endswith(" " + $hook)) | .command) |= (rtrimstr($hook) + "~/.claude/hooks/read-aloud.sh")
  | .hooks.Stop = [{"hooks": [.hooks.Stop[].hooks[]]}]
  | .hooks.UserPromptExpansion[0].matcher = "^other$"
  | .hooks.UserPromptExpansion = [{"matcher": "^deploy$", "hooks": [{"type": "command", "command": "deploy-check"}]}] + .hooks.UserPromptExpansion
  | .hooks.Stop = [{"hooks": [{"type": "command", "command": "SPEAK_SPEED=3 /opt/other/read-aloud.sh"}]}]
      + .hooks.Stop + [{"hooks": [{"type": "prompt", "prompt": "Check if done"}]}]' \
  "$SETTINGS" >"$WORK/s.json" && cat "$WORK/s.json" >"$SETTINGS"
run_install -y
[ "$STATUS" -eq 0 ] && [ "$(registered)" = "$(expected en_US-test-medium 2)" ]
result "install with no arguments keeps the registered voice and speed, and repairs a changed matcher"
[ "$STATUS" -eq 0 ] && jq -e '.permissions.allow == ["Bash(ls:*)"]
  and ([.hooks.Stop[].hooks[] | .command // .prompt] | contains(["notify-send done", "SPEAK_SPEED=3 /opt/other/read-aloud.sh", "Check if done"]))
  and ([.hooks.UserPromptExpansion[].hooks[].command] | contains(["deploy-check"]))' "$SETTINGS" >/dev/null
result "install keeps other settings and the hooks of other tools"

cp "$SETTINGS" "$WORK/before.json"
run_install -y --speed 5
[ "$STATUS" -ne 0 ] && cmp -s "$WORK/before.json" "$SETTINGS"
result "install rejects a speed above 3 and changes nothing"

# Without a terminal, the wizard must stop instead of taking every default
setsid -w "$ROOT/install.sh" --speed 3 </dev/null >"$WORK/install.log" 2>&1
STATUS=$?
[ "$STATUS" -ne 0 ] && cmp -s "$WORK/before.json" "$SETTINGS"
result "install without -y and without a terminal stops and changes nothing"

# A voice that is not downloaded yet, so the installer runs the downloader
EDIT_SETTINGS_DURING_INSTALL=$SETTINGS run_install -y en_US-new-medium
[ "$STATUS" -eq 0 ] && jq -e '.addedDuringInstall' "$SETTINGS" >/dev/null
result "install keeps a settings change made during the Piper install"

# Settings can hold tokens
CLAUDE_CONFIG_DIR=$WORK/config run_install -y
[ "$(stat -c %a "$WORK/config/settings.json")" = 600 ] \
  && [ "$(SETTINGS=$WORK/config/settings.json HOOK=$WORK/config/hooks/read-aloud.sh registered | wc -l)" -eq 2 ]
result "install creates a private settings file in CLAUDE_CONFIG_DIR"

# A piper whose Python cannot import piper_tts, such as Ubuntu's mouse tool, is not Piper
mv "$HOME/.local/bin/piper" "$WORK/piper-stub"
mkdir -p "$WORK/nopy" "$WORK/envbin" "$WORK/venv/bin"
printf '#!/usr/bin/env bash\nexec env -u PYTHONPATH python3 "$@"\n' >"$WORK/nopy/python3"
printf '#!%s\nprint("mouse tool")\n' "$WORK/nopy/python3" >"$HOME/.local/bin/piper"
cp "$WORK/piper-stub" "$WORK/envbin/piper"
chmod +x "$WORK/nopy/python3" "$HOME/.local/bin/piper"
PATH=$WORK/envbin:$PATH run_install -y
registered | grep -q "^Stop .*PIPER_BIN=$WORK/envbin/piper "
result "install skips a piper that is not piper-tts and uses the one on PATH"

# uv writes a #!/bin/sh launcher, with python next to it, when the path is too long for a shebang
rm "$HOME/.local/bin/piper"
ln -s "$(command -v python3)" "$WORK/venv/bin/python"
# shellcheck disable=SC2016 # the launcher expands $0 itself
printf '#!/bin/sh\nexec "$(dirname "$0")/python" -c "import sys; sys.stdin.read()"\n' >"$WORK/venv/bin/piper"
chmod +x "$WORK/venv/bin/piper"
PATH=$WORK/venv/bin:$PATH run_install -y
registered | grep -q "^Stop .*PIPER_BIN=$WORK/venv/bin/piper "
result "install finds a piper-tts launcher that starts with #!/bin/sh"
mv "$WORK/piper-stub" "$HOME/.local/bin/piper"

mv "$SETTINGS" "$WORK/real-settings.json"
ln -s "$WORK/real-settings.json" "$SETTINGS"
chmod 640 "$WORK/real-settings.json"
run_install -y en_US-test-medium --speed 2
[ "$STATUS" -eq 0 ] && [ -L "$SETTINGS" ] && [ "$(stat -c %a "$WORK/real-settings.json")" = 640 ] \
  && [ "$(registered)" = "$(expected en_US-test-medium 2)" ]
result "install writes through a symlinked settings file and keeps its mode"

telemetry_off
result "install.sh turns ONNX Runtime telemetry off for every Piper process"
rm -f "$TELEMETRY"

# --- read-aloud.sh ---

TRANSCRIPT=$WORK/transcript.jsonl
ON="Automatic reading is on for this session."
OFF="Automatic reading is off for this session."

# Runs the Stop hook for SESSION with TEXT, which can hold JSON escapes such as \n
reply_as() {
  rm -f "$SPOKEN"
  printf '{"session_id":"%s","last_assistant_message":"%s","stop_hook_active":true}' "$1" "$2" | "$HOOK"
}
reply() { reply_as session-a "$1"; }
# Runs the /read-aloud hook for SESSION with ARGS and prints the reason it shows the user
read_aloud_as() {
  rm -f "$SPOKEN"
  jq -n --arg s "$1" --arg args "$2" --arg transcript "$TRANSCRIPT" \
    '{hook_event_name: "UserPromptExpansion", session_id: $s, transcript_path: $transcript, command_name: "read-aloud", command_args: $args}' \
    | "$HOOK" --command | jq -r 'select(.decision == "block") | .reason'
}
read_aloud() { read_aloud_as session-a "$1"; }
# Waits for a file that matches PATTERN
wait_for() {
  local _
  for _ in $(seq 100); do
    compgen -G "$1" >/dev/null && return 0
    sleep 0.05
  done
  return 1
}
# Waits for the detached reader, then prints what it spoke
spoken() { wait_for "$SPOKEN" && sleep 0.1 && tail -n +2 "$SPOKEN"; }
# Succeeds if nothing is spoken
silent() { sleep "${1:-0.5}" && [ ! -e "$SPOKEN" ]; }
audio_files() { compgen -G "$RUN_DIR/*.wav" >/dev/null; }
# Starts a reading for session-a that takes 2 seconds, and returns while it is in progress
slow_reply() { STUB_SLEEP=2 reply "Slow reply." && wait_for "$RUN_DIR/*.wav"; }

# Claude Code writes one entry for each content block, and the blocks of a message share its ID.
# After the last response come entries that are not responses: text before a tool call, a
# subagent's text, an API error, a synthetic message, and a line that is still being written.
cat >"$TRANSCRIPT" <<'EOF'
{"type":"assistant","message":{"id":"m1","stop_reason":"end_turn","content":[{"type":"text","text":"Older response."}]}}
{"type":"user","message":{"content":"Next question."}}
{"type":"assistant","message":{"id":"m2","stop_reason":"end_turn","content":[{"type":"thinking","thinking":"Private thought."}]}}
{"type":"assistant","message":{"id":"m2","stop_reason":"end_turn","content":[{"type":"text","text":"First **part**."}]}}
{"type":"assistant","message":{"id":"m2","stop_reason":"end_turn","content":[{"type":"text","text":"Second part."}]}}
{"type":"user","message":{"content":"One more question."}}
{"type":"assistant","message":{"id":"m3","stop_reason":"tool_use","content":[{"type":"text","text":"Before a tool."}]}}
{"type":"assistant","message":{"id":"m4","stop_reason":null,"content":[{"type":"text","text":"Before another tool."}]}}
{"type":"assistant","message":{"id":"m4","stop_reason":null,"content":[{"type":"tool_use","name":"Bash","input":{}}]}}
{"type":"assistant","isSidechain":true,"message":{"id":"m5","stop_reason":"end_turn","content":[{"type":"text","text":"Subagent text."}]}}
{"type":"assistant","isApiErrorMessage":true,"message":{"id":"m6","stop_reason":"stop_sequence","content":[{"type":"text","text":"API error."}]}}
{"type":"assistant","message":{"id":"m7","model":"<synthetic>","stop_reason":"stop_sequence","content":[{"type":"text","text":"No response requested."}]}}
EOF
cp "$TRANSCRIPT" "$WORK/complete.jsonl"
printf '{"type":"user","message":{"con' >>"$TRANSCRIPT"
[ "$(read_aloud "")" = "Reading the last response." ] && [ "$(spoken)" = $'First part.\nSecond part.' ]
result "/read-aloud reads all the text of the last response and nothing else"
# An incomplete line directly after the last response must not hide it
head -n 5 "$WORK/complete.jsonl" >"$TRANSCRIPT"
printf '{"type":"user","message":{"con' >>"$TRANSCRIPT"
read_aloud "" >/dev/null
[ "$(spoken)" = $'First part.\nSecond part.' ]
result "/read-aloud reads the last response when an incomplete line follows it"

reply "Should stay silent."
silent
result "automatic reading is off by default, also after /read-aloud"

[ "$(read_aloud " ON ")" = "$ON" ] && [ "$(spoken)" = "$ON" ]
result "/read-aloud on turns automatic reading on and says so, in any case and with spaces"
[ "$(read_aloud auto)" = "$ON" ] && silent
result "/read-aloud auto speaks no confirmation when automatic reading is already on"
[ -n "$(read_aloud loud)" ] && [ "$(read_aloud status)" = "$ON" ]
result "/read-aloud blocks an unknown argument and keeps the switch"

# reply sends stop_hook_active, so this also covers a turn that another Stop hook continued
# shellcheck disable=SC2016 # literal markdown backticks
reply 'See [the docs](https://example.com) for **more**.\n## Next step\n> Use snake_case.\nRun `make` | then test.'
[ "$(spoken)" = $'See the docs for more.\nNext step\nUse snake case.\nRun make   then test.' ]
result "the hook reads a new reply without markdown symbols and URLs"
# A tilde fence, a shorter fence inside a longer one, and inline code that starts like a fence
# shellcheck disable=SC2016 # literal markdown backticks
reply 'Before.\n~~~\ntilde code\n~~~\n````md\n```bash\nrm -rf x\n```\n````\n```js```\nAfter.'
[ "$(spoken)" = $'Before.\ncode block omitted.\ncode block omitted.\njs\nAfter.' ]
result "the hook replaces each code block with a notice and reads the rest"

rm -f "$SPOKEN"
bash -c "$(registered | sed -n 's/^Stop - //p')" <<<'{"session_id":"session-a","last_assistant_message":"Registered."}'
[ "$(spoken)" = Registered. ] \
  && grep -qx "ARGS: --data-dir $VOICES -m $VOICES/en_US-test-medium.onnx -f $RUN_DIR/[^ ]*.wav --length-scale 0.500" "$SPOKEN"
result "the registered command gives Piper the full model path, the speed, a private audio file, and the text on stdin only"
sleep 0.3
! audio_files
result "a finished reading leaves no audio file"

reply_as session-b "Other session."
silent
result "automatic reading in one session does not turn it on in another"

slow_reply
read_aloud_as session-b off >/dev/null
[ "$(spoken)" = "Slow reply." ]
result "/read-aloud off in another session does not stop this reading"

read_aloud_as session-c auto >/dev/null
spoken >/dev/null
slow_reply
reply_as session-c "Second reply."
sleep 2.5
[ "$(spoken)" = "Second reply." ]
result "a new reply from another session stops the previous reading"

slow_reply && "$HOOK" --stop && silent 2.5 && ! audio_files && [ "$(read_aloud status)" = "$ON" ]
result "--stop stops the reading, removes its audio file, and keeps automatic reading on"

slow_reply && [ "$(read_aloud off)" = "$OFF" ] && silent 2.5
result "/read-aloud off stops the reading of the session"
reply "Should stay silent."
silent
result "the hook stays silent after /read-aloud off"

touch -d '40 days ago' "$SESSIONS_DIR/old-session"
read_aloud auto >/dev/null
spoken >/dev/null
[ ! -e "$SESSIONS_DIR/old-session" ] && [ -e "$SESSIONS_DIR/session-c" ]
result "turning automatic reading on forgets only sessions older than 30 days"

switches_on() { "$HOOK" --status | grep -o '[0-9]\+' | head -n1; }
slow_reply && [ "$(switches_on)" = 2 ] && "$HOOK" --off >/dev/null && silent 2.5 && [ "$(switches_on)" = 0 ]
result "--off stops the reading and turns automatic reading off for every session"

read_aloud_as '../../escape' "" >/dev/null
silent && read_aloud_as '../../escape' auto >/dev/null && silent && [ ! -e "$XDG_STATE_HOME/escape" ]
result "a session ID that is not safe in a path creates no file and reads nothing"

[ "$(stat -c %a "$RUN_DIR")" = 700 ] && chmod 770 "$RUN_DIR" && read_aloud "" >/dev/null && silent
result "the hook creates a private runtime directory and refuses one that others can write to"
chmod 700 "$RUN_DIR"

[ -z "$(jq -n '{command_name: "deploy", command_args: ""}' | "$HOOK" --command)" ]
result "the expansion hook ignores other commands"

# install.sh validates the speed with --check, so it must match the documented range
BAD=0
for speed in 0.5 3; do SPEAK_SPEED=$speed "$HOOK" --check 2>/dev/null || BAD=1; done
for speed in fast 0.4 3.1; do SPEAK_SPEED=$speed "$HOOK" --check 2>/dev/null && BAD=1; done
[ "$BAD" = 0 ]
result "--check accepts speeds from 0.5 to 3 and rejects others"

telemetry_off
result "read-aloud.sh turns ONNX Runtime telemetry off for every Piper process"

exit "$FAILED"
