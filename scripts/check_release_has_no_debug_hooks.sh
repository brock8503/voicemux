#!/usr/bin/env bash
set -euo pipefail

# Fails when a built app carries any of the DEBUG-only test and probe hooks, so a hook left outside
# `#if DEBUG` cannot ship in Release unnoticed.
#
#   scripts/check_release_has_no_debug_hooks.sh <path to VoiceMux.app>
#
# Searches the strings of every executable and dylib in the bundle (a Debug build keeps its code in
# VoiceMux.debug.dylib, a Release build in the main executable) for the hooks' names and switches.

markers=(
  AgentDebugProbeView
  RecordingVoiceMuxAppControl
  AgentDeveloperSection
  VOICEMUX_LIVE_AGENT_CONFIG
  VOICEMUX_UI_TEST_AGENT_SCRIPT
  GhosttyTestingProbeView
  GhosttyRedrawPositionProbe
  VoiceMuxLogTestTap
  terminal.pane.rows
  terminal.log.events
  VOICEMUX_UI_TESTING_FEEDBACK
  voicemux.debug.shake
)

[[ $# -eq 1 ]] || {
  printf 'usage: %s <path to .app>\n' "$0" >&2
  exit 2
}
app="$1"
[[ -d "${app}" ]] || {
  printf 'No app bundle at %s\n' "${app}" >&2
  exit 2
}

binaries=()
while IFS= read -r -d '' file; do
  binaries+=("${file}")
done < <(find "${app}" -type f \( -perm -u+x -o -name '*.dylib' \) -print0)
[[ ${#binaries[@]} -gt 0 ]] || {
  printf 'No binaries in %s\n' "${app}" >&2
  exit 2
}

found=0
for binary in "${binaries[@]}"; do
  text="$(strings -a "${binary}")"
  for marker in "${markers[@]}"; do
    if grep -qF -- "${marker}" <<< "${text}"; then
      printf 'Debug hook %s found in %s\n' "${marker}" "${binary#"${app}"/}" >&2
      found=1
    fi
  done
done

if [[ "${found}" -ne 0 ]]; then
  printf '%s carries DEBUG-only hooks; keep them inside #if DEBUG.\n' "${app}" >&2
  exit 1
fi
printf 'No DEBUG-only hooks in %s (%d binaries checked).\n' "${app}" "${#binaries[@]}"
