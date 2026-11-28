#!/usr/bin/env bash
set -euo pipefail

# Runs scripts/merge_test_results.sh on saved `xcresulttool get test-results tests` summaries: a clean run, a
# failure, and a failure that passed on retry.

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

# One test case; $1 its name, $2 its final result, $3 an optional failure message.
test_case() {
  local message=""
  if [[ -n "${3:-}" ]]; then
    message=", \"children\": [{\"nodeType\": \"Failure Message\", \"name\": \"$3\", \"result\": \"Failed\"}]"
  fi
  printf '{"nodeType": "Test Case", "name": "%s", "result": "%s"%s}' "$1" "$2" "${message}"
}

# A summary with one suite holding the given test cases.
summary() {
  local cases
  cases="$(IFS=,; printf '%s' "$*")"
  printf '{"testNodes": [{"nodeType": "Test Plan", "name": "VoiceMux", "result": "Passed", "children": [{"nodeType": "Test Suite", "name": "AgentUITests", "children": [%s]}]}]}' "${cases}"
}

summary "$(test_case "testA()" Passed)" "$(test_case "testB()" Passed)" > "${test_root}/passed.json"
summary "$(test_case "testC()" Passed)" "$(test_case "testD()" Failed "XCTAssertTrue failed - drawer still open")" > "${test_root}/failed.json"
# Retried: the repetition that failed is under the case, whose final result is Passed.
retried="{\"nodeType\": \"Test Case\", \"name\": \"testE()\", \"result\": \"Passed\", \"children\": [{\"nodeType\": \"Repetition\", \"name\": \"First Run\", \"result\": \"Failed\", \"children\": [{\"nodeType\": \"Failure Message\", \"name\": \"flaked\", \"result\": \"Failed\"}]}, {\"nodeType\": \"Repetition\", \"name\": \"Retry 1\", \"result\": \"Passed\"}]}"
summary "${retried}" > "${test_root}/retried.json"
# Failed in every repetition: the messages are under the repetitions.
repeated="{\"nodeType\": \"Test Case\", \"name\": \"testF()\", \"result\": \"Failed\", \"children\": [{\"nodeType\": \"Repetition\", \"name\": \"Repetition 1\", \"result\": \"Failed\", \"children\": [{\"nodeType\": \"Failure Message\", \"name\": \"closed early\", \"result\": \"Failed\"}]}]}"
summary "${repeated}" > "${test_root}/repeated.json"

run() {
  local out="$1"
  shift
  mkdir -p "${out}"
  set +e
  "${script_dir}/merge_test_results.sh" "${out}" "$@" > "${out}/stdout" 2>&1
  local status=$?
  set -e
  printf '%s' "${status}"
}

status="$(run "${test_root}/a" "${test_root}/passed.json")"
[[ "${status}" == 0 ]] || fail "all passed: expected exit 0, got ${status}"
grep -q "No failures" "${test_root}/a/failures.md" || fail "all passed: failures.md should say No failures"

status="$(run "${test_root}/b" "${test_root}/passed.json" "${test_root}/failed.json")"
[[ "${status}" == 1 ]] || fail "one failure: expected exit 1, got ${status}"
grep -q "AgentUITests/testD()" "${test_root}/b/failures.md" || fail "one failure: failures.md should name testD"
grep -q "drawer still open" "${test_root}/b/failures.md" || fail "one failure: failures.md should carry the message"
if grep -q "testC()\|testA()" "${test_root}/b/failures.md"; then
  fail "one failure: failures.md should list only the failed test"
fi

status="$(run "${test_root}/c" "${test_root}/retried.json")"
[[ "${status}" == 0 ]] || fail "passed on retry: expected exit 0, got ${status}"
if sed -n '/^## Retried/q;p' "${test_root}/c/failures.md" | grep -q "testE()"; then
  fail "passed on retry: testE should not be listed as a failure"
fi
grep -A5 "^## Retried" "${test_root}/c/failures.md" | grep -q "AgentUITests/testE()" \
  || fail "passed on retry: testE should be listed under Retried"
grep -q "flaked" "${test_root}/c/failures.md" || fail "passed on retry: the first run's message should be kept"

status="$(run "${test_root}/e" "${test_root}/repeated.json")"
[[ "${status}" == 1 ]] || fail "failed repetitions: expected exit 1, got ${status}"
grep -q "closed early" "${test_root}/e/failures.md" || fail "failed repetitions: failures.md should carry the repetition's message"

status="$(run "${test_root}/d" "${test_root}/missing.json")"
[[ "${status}" == 2 ]] || fail "missing input: expected exit 2, got ${status}"

printf 'merge_test_results tests passed\n'
