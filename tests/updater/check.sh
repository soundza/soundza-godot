#!/usr/bin/env bash
# The updater tests, called by tests/run.sh for each Godot binary, after
# its own checks, in the same throwaway project copy and with the mock running:
#
#   tests/updater/check.sh <godot> <project copy> <log dir> <ignored-noise regex>
#
#   1. tests/updater/run.gd: good zip, bad sha256, zip-slip, interrupted
#      download and the other failures, against a fake plugin in user://.
#   2. A headless editor that updates the copy's real addons/soundza/ from
#      1.0.0 to 1.0.1 with the updater and checks it comes back on. This
#      changes the copy, so it runs last.
set -uo pipefail

godot="$1" project="$2" work="$3" noise="$4"
failed=0

# Stops the run, loudly, unless HOME and the XDG dirs are inside the throwaway
# SOUNDZA_TEST_HOME and HOME isn't your real home: the editor checks write
# Godot's editor settings, and must never write yours.
real_home="$(cd "$(eval echo "~$(id -un)")" && pwd -P)"
assert_isolated() {
  local test_home dir
  test_home="$(cd "${SOUNDZA_TEST_HOME:-/nonexistent}" 2> /dev/null && pwd -P)" || test_home=""
  for dir in "$HOME" "${XDG_CONFIG_HOME:-}" "${XDG_DATA_HOME:-}"; do
    dir="$(mkdir -p "$dir" 2> /dev/null && cd "$dir" && pwd -P)" || dir=""
    if [ -z "$test_home" ] || [ -z "$dir" ] || [ "$dir" = "$real_home" ] || [[ "$dir/" != "$test_home/"* ]]; then
      echo "FATAL: HOME ($HOME) or an XDG dir isn't a throwaway dir inside SOUNDZA_TEST_HOME (${SOUNDZA_TEST_HOME:-unset})." >&2
      echo "FATAL: the tests would write your own Godot editor settings, so nothing ran." >&2
      exit 1
    fi
  done
}
assert_isolated

# macOS has no `timeout`: use gtimeout (coreutils) or a perl alarm, as tests/run.sh does.
if ! command -v timeout > /dev/null; then
  if command -v gtimeout > /dev/null; then
    timeout() { gtimeout "$@"; }
  else
    timeout() { local secs="$1"; shift; perl -e 'alarm shift; exec @ARGV or die "exec: $!"' "$secs" "$@"; }
  fi
fi

echo "--- tests/updater/run.gd"
"$godot" --headless --path "$project" -s res://tests/updater/run.gd 2>&1 | tee "$work/updater.log" || failed=1
if grep -E "SCRIPT ERROR|Parse Error|^ERROR" "$work/updater.log" > /dev/null; then
  echo "FAIL: errors in the updater test output"
  failed=1
fi

echo "--- editor: update the plugin from 1.0.0 to 1.0.1"
# The mock's release is always 1.0.1, so the copy starts as 1.0.0 whatever
# version plugin.cfg is at.
cfg="$project/addons/soundza/plugin.cfg"
sed -E 's/^version="[^"]*"$/version="1.0.0"/' "$cfg" > "$work/plugin.cfg" && mv "$work/plugin.cfg" "$cfg"
sed -i.bak 's#res://tests/editor_check/plugin.cfg#res://tests/updater/editor_check/plugin.cfg#' "$project/project.godot"
timeout 300 "$godot" --headless --editor --path "$project" > "$work/update-editor.log" 2>&1 || failed=1
grep -vE '^\S*\[ *[0-9]+% \]|^\S*\[ DONE \]|^\s*$|^.\[0m$' "$work/update-editor.log" || true
if ! grep -q "UPDATE_CHECK OK" "$work/update-editor.log"; then
  echo "FAIL: update check didn't finish"
  failed=1
fi
if grep -E "SCRIPT ERROR|Parse Error|ERROR:|WARNING:" "$work/update-editor.log" | grep -vE "$noise" | grep -q .; then
  echo "FAIL: errors or warnings in the editor output"
  failed=1
fi

exit "$failed"
