#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat >&2 <<'USAGE'
Usage:
  scripts/voicemux_live_agent_test.sh [options]

Runs the opt-in live agent tests (VoiceMuxUITests/AgentLiveE2ETests) against a real
ElevenLabs agent and a real SSH host, through
scripts/voicemux_live_ui_test_with_cleanup.sh, which removes the
voicemux-agent-live-* tmux sessions the tests create.

Options:
  --agent-config <path>        Live agent JSON (default $VOICEMUX_LIVE_AGENT_CONFIG, else
                               /tmp/voicemux-live-agent.json). Must be mode 0600:
                               {"agent_id": "...", "token_endpoint": "...", "app_secret": "..."}
                               (token_endpoint and app_secret are optional; leave them out for a public agent)
  --config <path>              Live SSH configuration (default /tmp/voicemux-live-ssh.json)
  --destination <spec>         iOS simulator destination
  --configuration Debug|Release
                               Build configuration (default Debug)
  --derived-data-path <path>   xcodebuild derived data path
  --only-testing <test-id>     Run this test instead of the whole class; repeatable
  --dry-run-cleanup <file>     Print the sessions a manifest would remove, then exit
  -h, --help                   Show this help

The agent file holds credentials, so it is refused unless only its owner can
read it, and it is never printed. The app reads it itself and keeps the
credentials in memory.
USAGE
}

# Prints the file's permission bits in octal, such as 600.
file_mode() {
  case "$(uname -s)" in
    Darwin|FreeBSD) stat -f %Lp "$1" ;;
    *) stat -c %a "$1" ;;
  esac
}

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
agent_config="${VOICEMUX_LIVE_AGENT_CONFIG:-/tmp/voicemux-live-agent.json}"
only_testing_given=0
dry_run=0
declare -a pass_through=()

while [[ $# -gt 0 ]]; do
  case "$1" in
    -h|--help)
      usage
      exit 0
      ;;
    --agent-config)
      agent_config="${2:-}"
      [[ -n "$agent_config" ]] || { usage; exit 2; }
      shift 2
      ;;
    --only-testing)
      [[ -n "${2:-}" ]] || { usage; exit 2; }
      only_testing_given=1
      pass_through+=("$1" "$2")
      shift 2
      ;;
    --dry-run-cleanup)
      [[ -n "${2:-}" ]] || { usage; exit 2; }
      dry_run=1
      pass_through+=("$1" "$2")
      shift 2
      ;;
    --config|--destination|--configuration|--derived-data-path)
      [[ -n "${2:-}" ]] || { usage; exit 2; }
      pass_through+=("$1" "$2")
      shift 2
      ;;
    *)
      usage
      exit 2
      ;;
  esac
done

if [[ "$dry_run" -eq 0 ]]; then
  if [[ ! -f "$agent_config" ]]; then
    printf 'Refusing to run: the live agent config %s does not exist.\n' "$agent_config" >&2
    exit 1
  fi
  mode="$(file_mode "$agent_config")"
  if [[ "$mode" != "600" ]]; then
    printf 'Refusing to run: %s has mode %s; it holds credentials, so run chmod 600 on it.\n' "$agent_config" "$mode" >&2
    exit 1
  fi
  if [[ "$agent_config" != /* ]]; then
    agent_config="$PWD/$agent_config"
  fi
  # The app and the tests read the file themselves; only its path is passed on.
  export VOICEMUX_LIVE_AGENT_CONFIG="$agent_config"
  export TEST_RUNNER_VOICEMUX_LIVE_AGENT_CONFIG="$agent_config"
fi

if [[ "$only_testing_given" -eq 0 && "$dry_run" -eq 0 ]]; then
  pass_through+=(--only-testing VoiceMuxUITests/AgentLiveE2ETests)
fi

exec "$script_dir/voicemux_live_ui_test_with_cleanup.sh" ${pass_through[@]+"${pass_through[@]}"}
