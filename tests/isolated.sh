#!/usr/bin/env bash
# Runs one command with a throwaway HOME and XDG dirs, so Godot's editor
# settings, the plugin's state file and user:// go there and not in your own
# Godot config. For running a test or an editor check by hand (say, a headed
# check for screenshots); tests/run.sh does the same for its own runs.
#
#   tests/isolated.sh godot --headless --path clients/godot -s res://tests/run.gd
#
# The editor checks refuse to run without it (tests/isolation.gd). Point the
# plugin at a server with SOUNDZA_BASE_URL, never with the soundza/base_url
# setting. The throwaway dir is deleted afterwards.
set -euo pipefail

if [ $# -eq 0 ]; then
  echo "usage: $0 command [args ...]" >&2
  exit 2
fi

dir="$(mktemp -d)"
trap 'rm -rf "$dir"' EXIT
mkdir -p "$dir/home"
export HOME="$dir/home" XDG_CONFIG_HOME="$dir/config" XDG_DATA_HOME="$dir/data" XDG_CACHE_HOME="$dir/cache"
export SOUNDZA_TEST_HOME="$dir"
"$@"
