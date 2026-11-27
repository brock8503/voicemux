#!/usr/bin/env bash
set -euo pipefail

# Runs scripts/agent_coverage.sh on a saved xccov report: which files it counts, the threshold, and
# the five least covered files it prints.

script_dir="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
test_root="$(mktemp -d)"

cleanup() {
  rm -rf "${test_root}"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

agent="/src/remux/VoiceMuxApp/Sources/Agent"
cat > "${test_root}/report.json" <<JSON
{
  "targets": [
    {
      "name": "VoiceMux.app",
      "files": [
        {"path": "${agent}/AgentSession.swift", "name": "AgentSession.swift", "coveredLines": 90, "executableLines": 100, "lineCoverage": 0.9},
        {"path": "${agent}/Tools/VoiceMuxToolRouter.swift", "name": "VoiceMuxToolRouter.swift", "coveredLines": 80, "executableLines": 100, "lineCoverage": 0.8},
        {"path": "${agent}/UI/AgentOrb.swift", "name": "AgentOrb.swift", "coveredLines": 10, "executableLines": 20, "lineCoverage": 0.5},
        {"path": "${agent}/UI/A.swift", "name": "A.swift", "coveredLines": 19, "executableLines": 20, "lineCoverage": 0.95},
        {"path": "${agent}/UI/B.swift", "name": "B.swift", "coveredLines": 20, "executableLines": 20, "lineCoverage": 1.0},
        {"path": "${agent}/UI/C.swift", "name": "C.swift", "coveredLines": 0, "executableLines": 0, "lineCoverage": 0},
        {"path": "${agent}/ElevenLabsAgentTransport.swift", "name": "ElevenLabsAgentTransport.swift", "coveredLines": 0, "executableLines": 500, "lineCoverage": 0},
        {"path": "${agent}/Debug/AgentDebugProbeView.swift", "name": "AgentDebugProbeView.swift", "coveredLines": 0, "executableLines": 500, "lineCoverage": 0},
        {"path": "/src/remux/VoiceMuxApp/Sources/Tmux/TmuxSessionController.swift", "name": "TmuxSessionController.swift", "coveredLines": 0, "executableLines": 900, "lineCoverage": 0}
      ]
    },
    {
      "name": "VoiceMuxTests.xctest",
      "files": [
        {"path": "${agent}/AgentSession.swift", "name": "AgentSession.swift", "coveredLines": 0, "executableLines": 100, "lineCoverage": 0}
      ]
    }
  ]
}
JSON

run() {
  local status=0
  AGENT_COVERAGE_JSON="${test_root}/report.json" "${script_dir}/agent_coverage.sh" unused.xcresult "$1" \
    > "${test_root}/out" 2>&1 || status=$?
  printf '%s' "${status}"
}

# Counted: 90 + 80 + 10 + 19 + 20 of 100 + 100 + 20 + 20 + 20 lines, 219 of 260 (84.23%).
[[ "$(run 84)" == 0 ]] || fail "84% should pass: $(cat "${test_root}/out")"
grep -q 'Voice agent coverage: 84.23% of 260 lines in 5 files' "${test_root}/out" || fail "wrong total: $(cat "${test_root}/out")"

[[ "$(run 85)" == 1 ]] || fail "85% should fail: $(cat "${test_root}/out")"
grep -q 'is below 85%' "${test_root}/out" || fail "no failure message: $(cat "${test_root}/out")"
lowest="$(sed -n '/^Least covered:/,/^Voice agent coverage .* below/p' "${test_root}/out" | grep '^  ' | awk '{print $3}')"
expected="$(printf '%s\n' UI/AgentOrb.swift Tools/VoiceMuxToolRouter.swift AgentSession.swift UI/A.swift UI/B.swift)"
[[ "${lowest}" == "${expected}" ]] || fail "wrong lowest files: ${lowest}"
grep -q 'ElevenLabsAgentTransport\|Debug/\|TmuxSessionController' "${test_root}/out" && fail "excluded file listed"

[[ "$(run abc)" == 2 ]] || fail "a bad threshold should be a usage error"

printf '{"targets": [{"name": "VoiceMux.app", "files": []}]}' > "${test_root}/report.json"
[[ "$(run 85)" == 2 ]] || fail "a report without agent files should be an error"

printf 'agent_coverage.sh: all checks passed\n'
