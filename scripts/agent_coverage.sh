#!/usr/bin/env bash
set -euo pipefail

# Fails when the unit tests cover less than a threshold of the voice agent's executable lines.
#
#   scripts/agent_coverage.sh <xcresult> <threshold percent>
#
# Counts every file under VoiceMuxApp/Sources/Agent/ except the ElevenLabs SDK adapter
# (ElevenLabsAgentTransport.swift, which needs a live connection) and Debug/ (debug-only probes),
# sums their covered and executable lines from `xcrun xccov view --report --json`, and prints the
# total and the five least covered files. AGENT_COVERAGE_JSON names a saved report to read instead
# of the result bundle, for scripts/test_agent_coverage.sh.

usage() {
  printf 'usage: %s <xcresult> <threshold percent>\n' "$0" >&2
  exit 2
}

[[ $# -eq 2 ]] || usage
xcresult="$1"
threshold="$2"
[[ "${threshold}" =~ ^[0-9]+([.][0-9]+)?$ ]] || usage

if [[ -n "${AGENT_COVERAGE_JSON:-}" ]]; then
  report="$(cat "${AGENT_COVERAGE_JSON}")"
else
  [[ -d "${xcresult}" ]] || {
    printf 'No result bundle at %s\n' "${xcresult}" >&2
    exit 2
  }
  report="$(xcrun xccov view --report --json "${xcresult}")"
fi

# One entry per source file: a file compiled into more than one target keeps its best coverage.
summary="$(jq --argjson threshold "${threshold}" '
  [ .targets[].files[]
    | select(.path | test("/VoiceMuxApp/Sources/Agent/"))
    | select(.path | test("/VoiceMuxApp/Sources/Agent/Debug/") | not)
    | select(.name != "ElevenLabsAgentTransport.swift")
    | select(.executableLines > 0) ]
  | group_by(.path)
  | map(max_by(.coveredLines))
  | {
      files: length,
      covered: (map(.coveredLines) | add // 0),
      executable: (map(.executableLines) | add // 0),
      lowest: (sort_by(.lineCoverage, -.executableLines) | .[:5]
        | map("  \(.lineCoverage * 1000 | round / 10)%  \(.coveredLines)/\(.executableLines)  \(.path | sub(".*/VoiceMuxApp/Sources/Agent/"; ""))"))
    }
  | .percent = (if .executable > 0 then .covered * 100 / .executable else 0 end)
  | .passed = (.percent >= $threshold)
' <<< "${report}")"

files="$(jq -r '.files' <<< "${summary}")"
if [[ "${files}" -eq 0 ]]; then
  printf 'No voice agent source files in the coverage report; was coverage enabled?\n' >&2
  exit 2
fi

percent="$(jq -r '.percent * 100 | round / 100' <<< "${summary}")"
printf 'Voice agent coverage: %s%% of %s lines in %s files (threshold %s%%)\n' \
  "${percent}" "$(jq -r '.executable' <<< "${summary}")" "${files}" "${threshold}"
printf 'Least covered:\n'
jq -r '.lowest[]' <<< "${summary}"

if [[ "$(jq -r '.passed' <<< "${summary}")" != "true" ]]; then
  printf 'Voice agent coverage %s%% is below %s%%.\n' "${percent}" "${threshold}" >&2
  exit 1
fi
