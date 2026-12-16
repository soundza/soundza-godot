#!/usr/bin/env bash
# Runs the plugin tests against one or more Godot binaries:
#
#   tests/run.sh /path/to/godot [/path/to/another/godot ...]
#
# For each binary, in a throwaway copy of this project with its own editor
# settings dir:
#   1. tests/run.gd: unit tests against the mock API (tests/mock_api.py).
#   2. A headless editor with tests/editor_check enabled, once per mock
#      scenario: the Soundza plugin is enabled and disabled twice, the Sounds
#      tab state is checked, and any error in the output fails the run.
#      "teardown" turns it off with requests still in flight instead.
#   3. Import (G3): tests/import_test.gd, then a headless editor with
#      tests/import_check enabled, which imports sounds into the project.
#      Generate (G6): a headless editor with tests/generate_check enabled,
#      which generates against the mock and adds the takes.
#   4. Editor hooks (G4): a headless editor with tests/editor_hooks_check
#      enabled: the Inspector button, command palette and right-click items.
#   5. Credits and removals (G7): tests/credits_test.gd, then a headless
#      editor with tests/credits_check enabled.
#   6. Dock (G10): a headless editor with tests/dock_check enabled: the side
#      dock, Add to <node>, and where the editor hooks search.
#   7. tests/updater/check.sh: the updater tests.
set -euo pipefail

if [ $# -eq 0 ]; then
  echo "usage: $0 /path/to/godot [/path/to/godot ...]" >&2
  exit 2
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
port="${SOUNDZA_MOCK_PORT:-8787}"
work="$(mktemp -d)"
# The checks point the plugin at the mock with SOUNDZA_BASE_URL (never saved);
# one left in your shell would send the unit tests elsewhere.
unset SOUNDZA_BASE_URL
export SOUNDZA_TEST_HOME="$work"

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
python3 "$root/tests/mock_api.py" --port "$port" > "$work/mock.log" 2>&1 &
mock_pid=$!
trap 'kill "$mock_pid" 2>/dev/null || true; rm -rf "$work"' EXIT

export SOUNDZA_MOCK_URL="http://127.0.0.1:$port"
for _ in $(seq 50); do
  curl -sf "$SOUNDZA_MOCK_URL/_mock/hits" > /dev/null && break
  sleep 0.1
done

# Newer Godot (seen on 4.8) leaks the editor's own dock wrapper when any
# main-screen plugin is disabled, and reports it at exit. A plugin that only
# adds an empty Control does the same, so those lines are ignored there.
# 4.3 doesn't have that bug, so its run allows no leak at all and still
# catches one of ours.
LEAK_NOISE='leaked at exit|were leaked\.|was leaked\.'

# macOS has no `timeout`: use gtimeout (coreutils) or a perl alarm.
if ! command -v timeout > /dev/null; then
  if command -v gtimeout > /dev/null; then
    timeout() { gtimeout "$@"; }
  else
    timeout() { local secs="$1"; shift; perl -e 'alarm shift; exec @ARGV or die "exec: $!"' "$secs" "$@"; }
  fi
fi

failed=0
# Each headless editor saves its layout in the project, including which main
# screen was open, and the next one restores it. A check could then start on
# whatever screen the last one quit on (seen as a flaky "doesn't open the
# Sounds tab"), so each editor check starts from Godot's default layout.
fresh_layout() { rm -f "$project/.godot/editor/editor_layout.cfg"; }
for godot in "$@"; do
  version="$("$godot" --headless --version)"
  echo "=== Godot $version"
  noise="$LEAK_NOISE"
  [[ "$version" == 4.3.* ]] && noise='^$'
  # Editor settings, the plugin's state file and user:// all go here, not
  # in the developer's own Godot config. Linux reads the XDG dirs; macOS
  # ignores them and uses $HOME/Library/Application Support, so HOME moves too.
  export XDG_CONFIG_HOME="$work/$version/config" XDG_DATA_HOME="$work/$version/data" XDG_CACHE_HOME="$work/$version/cache"
  export HOME="$work/$version/home"
  mkdir -p "$HOME"
  assert_isolated
  project="$work/$version/project"
  mkdir -p "$project"
  (cd "$root" && tar --exclude=.godot -cf - .) | tar -xf - -C "$project"
  "$godot" --headless --path "$project" --import > "$work/import.log" 2>&1 || { cat "$work/import.log"; failed=1; continue; }

  echo "--- tests/run.gd"
  "$godot" --headless --path "$project" -s res://tests/run.gd 2>&1 | tee "$work/unit.log" || failed=1
  if grep -E "SCRIPT ERROR|Parse Error|^ERROR" "$work/unit.log" > /dev/null; then
    echo "FAIL: errors in the test output"
    failed=1
  fi

  echo "--- tests/import_test.gd"
  "$godot" --headless --path "$project" -s res://tests/import_test.gd 2>&1 | tee "$work/import_unit.log" || failed=1
  if grep -E "SCRIPT ERROR|Parse Error|^ERROR" "$work/import_unit.log" > /dev/null; then
    echo "FAIL: errors in the import test output"
    failed=1
  fi

  echo "--- tests/credits_test.gd"
  "$godot" --headless --path "$project" -s res://tests/credits_test.gd 2>&1 | tee "$work/credits_unit.log" || failed=1
  if grep -E "SCRIPT ERROR|Parse Error|^ERROR" "$work/credits_unit.log" > /dev/null; then
    echo "FAIL: errors in the credits test output"
    failed=1
  fi

  printf '\n[editor_plugins]\n\nenabled=PackedStringArray("res://tests/editor_check/plugin.cfg")\n' >> "$project/project.godot"
  for scenario in current newer blocked guest teardown; do
    echo "--- editor: enable and disable the plugin ($scenario config)"
    fresh_layout
    SOUNDZA_SCENARIO="$scenario" timeout 300 "$godot" --headless --editor --path "$project" > "$work/editor.log" 2>&1 || failed=1
    grep -vE '^\S*\[ *[0-9]+% \]|^\S*\[ DONE \]|^\s*$|^.\[0m$' "$work/editor.log" || true
    if ! grep -q "EDITOR_CHECK OK" "$work/editor.log"; then
      echo "FAIL: editor check didn't finish"
      failed=1
    fi
    if grep -E "SCRIPT ERROR|Parse Error|ERROR:|WARNING:" "$work/editor.log" | grep -vE "$noise" | grep -q .; then
      echo "FAIL: errors or warnings in the editor output"
      failed=1
    fi
  done

  echo "--- editor: import sounds into a project (guest config)"
  cp "$project/project.godot" "$work/project.godot"
  sed 's#res://tests/editor_check/plugin.cfg#res://tests/import_check/plugin.cfg#' "$work/project.godot" > "$project/project.godot"
  fresh_layout
  SOUNDZA_SCENARIO=guest timeout 300 "$godot" --headless --editor --path "$project" > "$work/editor.log" 2>&1 || failed=1
  grep -vE '^\S*\[ *[0-9]+% \]|^\S*\[ DONE \]|^\s*$|^.\[0m$' "$work/editor.log" || true
  if ! grep -q "IMPORT_CHECK OK" "$work/editor.log"; then
    echo "FAIL: import check didn't finish"
    failed=1
  fi
  if grep -E "SCRIPT ERROR|Parse Error|ERROR:|WARNING:" "$work/editor.log" | grep -vE "$noise" | grep -q .; then
    echo "FAIL: errors or warnings in the import check output"
    failed=1
  fi
  echo "--- editor: generate sounds and music, and add the takes (guest config)"
  sed 's#res://tests/editor_check/plugin.cfg#res://tests/generate_check/plugin.cfg#' "$work/project.godot" > "$project/project.godot"
  fresh_layout
  SOUNDZA_SCENARIO=guest timeout 300 "$godot" --headless --editor --path "$project" > "$work/editor.log" 2>&1 || failed=1
  grep -vE '^\S*\[ *[0-9]+% \]|^\S*\[ DONE \]|^\s*$|^.\[0m$' "$work/editor.log" || true
  if ! grep -q "GENERATE_CHECK OK" "$work/editor.log"; then
    echo "FAIL: generate check didn't finish"
    failed=1
  fi
  if grep -E "SCRIPT ERROR|Parse Error|ERROR:|WARNING:" "$work/editor.log" | grep -vE "$noise" | grep -q .; then
    echo "FAIL: errors or warnings in the generate check output"
    failed=1
  fi
  echo "--- editor: Inspector button, command palette, right-click (guest config)"
  sed 's#res://tests/editor_check/plugin.cfg#res://tests/editor_hooks_check/plugin.cfg#' "$work/project.godot" > "$project/project.godot"
  fresh_layout
  SOUNDZA_SCENARIO=guest timeout 300 "$godot" --headless --editor --path "$project" > "$work/editor.log" 2>&1 || failed=1
  grep -vE '^\S*\[ *[0-9]+% \]|^\S*\[ DONE \]|^\s*$|^.\[0m$' "$work/editor.log" || true
  if ! grep -q "EDITOR_HOOKS_CHECK OK" "$work/editor.log"; then
    echo "FAIL: editor hooks check didn't finish"
    failed=1
  fi
  if grep -E "SCRIPT ERROR|Parse Error|ERROR:|WARNING:" "$work/editor.log" | grep -vE "$noise" | grep -q .; then
    echo "FAIL: errors or warnings in the editor hooks check output"
    failed=1
  fi

  echo "--- editor: credits and removals (guest config)"
  sed 's#res://tests/editor_check/plugin.cfg#res://tests/credits_check/plugin.cfg#' "$work/project.godot" > "$project/project.godot"
  fresh_layout
  SOUNDZA_SCENARIO=guest timeout 300 "$godot" --headless --editor --path "$project" > "$work/editor.log" 2>&1 || failed=1
  grep -vE '^\S*\[ *[0-9]+% \]|^\S*\[ DONE \]|^\s*$|^.\[0m$' "$work/editor.log" || true
  if ! grep -q "CREDITS_CHECK OK" "$work/editor.log"; then
    echo "FAIL: credits check didn't finish"
    failed=1
  fi
  if grep -E "SCRIPT ERROR|Parse Error|ERROR:|WARNING:" "$work/editor.log" | grep -vE "$noise" | grep -q .; then
    echo "FAIL: errors or warnings in the credits check output"
    failed=1
  fi
  echo "--- editor: the dock and Add to <node> (guest config)"
  sed 's#res://tests/editor_check/plugin.cfg#res://tests/dock_check/plugin.cfg#' "$work/project.godot" > "$project/project.godot"
  fresh_layout
  SOUNDZA_SCENARIO=guest timeout 300 "$godot" --headless --editor --path "$project" > "$work/editor.log" 2>&1 || failed=1
  grep -vE '^\S*\[ *[0-9]+% \]|^\S*\[ DONE \]|^\s*$|^.\[0m$' "$work/editor.log" || true
  if ! grep -q "DOCK_CHECK OK" "$work/editor.log"; then
    echo "FAIL: dock check didn't finish"
    failed=1
  fi
  if grep -E "SCRIPT ERROR|Parse Error|ERROR:|WARNING:" "$work/editor.log" | grep -vE "$noise" | grep -q .; then
    echo "FAIL: errors or warnings in the dock check output"
    failed=1
  fi
  # Back to editor_check, which the updater tests swap for their own.
  cp "$work/project.godot" "$project/project.godot"

  # G8: the updater tests. They update the copy's plugin, so they go last.
  "$root/tests/updater/check.sh" "$godot" "$project" "$work" "$noise" || failed=1
done

if [ "$failed" -ne 0 ]; then
  echo "SOME TESTS FAILED"
  exit 1
fi
echo "ALL TESTS PASSED"
