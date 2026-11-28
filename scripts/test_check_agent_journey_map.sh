#!/usr/bin/env bash
set -euo pipefail

# Runs scripts/check_agent_journey_map.sh on a throwaway tree: a full map passes; an original with no twin and no
# reason, a twin pointing at a missing original, and a reason for a test that has a twin each fail.

script_dir="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
check="${script_dir}/check_agent_journey_map.sh"
test_root="$(mktemp -d)"

cleanup() {
  rm -rf "${test_root}"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

make_tree() {
  local root="${test_root}/$1"
  mkdir -p "${root}/VoiceMuxUITests" "${root}/VoiceMuxTests/AgentJourneys"
  cat > "${root}/VoiceMuxUITests/AgentUITests.swift" <<'SWIFT'
final class AgentUITests: XCTestCase {
    func testOne() {
    }

    func testTwo() {
    }
}
SWIFT
  cat > "${root}/VoiceMuxUITests/AgentE2ETests.swift" <<'SWIFT'
final class AgentE2ETests: XCTestCase {
    func testJ1() {
    }
}
SWIFT
  cat > "${root}/VoiceMuxTests/AgentJourneys/DemoJourneyTests.swift" <<'SWIFT'
final class DemoJourneyTests: XCTestCase {
    /// AgentUITests.testOne: does one.
    func testOne() async throws {
    }

    /// AgentE2ETests.testJ1: the first journey.
    func testJ1() async throws {
    }
}
SWIFT
  cat > "${root}/VoiceMuxTests/AgentJourneys/README.md" <<'MD'
## XCUITest only

| Original | Why |
|----------|-----|
| `AgentUITests.testTwo` | a swipe |
MD
  printf '%s' "${root}"
}

run_check() {
  set +e
  "${check}" "$1" > "$1.out" 2>&1
  local status=$?
  set -e
  printf '%s' "${status}"
}

root="$(make_tree full)"
[[ "$(run_check "${root}")" == 0 ]] || fail "full map: expected pass: $(cat "${root}.out")"

root="$(make_tree unmapped)"
printf '\n    func testThree() {\n    }\n' >> "${root}/VoiceMuxUITests/AgentE2ETests.swift"
sed -i.bak 's/^}$//' "${root}/VoiceMuxUITests/AgentE2ETests.swift" && printf '}\n' >> "${root}/VoiceMuxUITests/AgentE2ETests.swift"
[[ "$(run_check "${root}")" == 1 ]] || fail "unmapped original: expected exit 1"
grep -q "AgentE2ETests.testThree" "${root}.out" || fail "unmapped original: should name it"

root="$(make_tree stale-twin)"
sed -i.bak 's/AgentUITests.testOne: does one./AgentUITests.testGone: was removed./' \
  "${root}/VoiceMuxTests/AgentJourneys/DemoJourneyTests.swift"
[[ "$(run_check "${root}")" == 1 ]] || fail "twin of a missing original: expected exit 1"
grep -q "AgentUITests.testGone" "${root}.out" || fail "twin of a missing original: should name it"

root="$(make_tree both)"
cat >> "${root}/VoiceMuxTests/AgentJourneys/README.md" <<'MD'
| `AgentUITests.testOne` | also a swipe |
MD
[[ "$(run_check "${root}")" == 1 ]] || fail "twinned and listed: expected exit 1"

printf 'check_agent_journey_map tests passed\n'
