#!/usr/bin/env bash
set -euo pipefail

# Runs scripts/select_test_shard.py on a throwaway test tree and timings: every class lands in exactly one shard,
# timed classes balance, untimed ones land by name, and an empty shard prints nothing.

script_dir="$(CDPATH='' cd -- "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
select="${script_dir}/select_test_shard.py"
test_root="$(mktemp -d)"

cleanup() {
  rm -rf "${test_root}"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

mkdir -p "${test_root}/tests/Agent"
cat > "${test_root}/tests/A.swift" <<'SWIFT'
final class BigTests: XCTestCase {}
final class MidTests: XCTestCase {}
@MainActor final class SmallTests: XCTestCase {}
class ControllerTests: TmuxControllerTestCase {}
private final class HelperThing: Sendable {}
SWIFT
cat > "${test_root}/tests/Agent/B.swift" <<'SWIFT'
@MainActor
final class NewTests: XCTestCase {}
final class TinyTests: XCTestCase {}
SWIFT
cat > "${test_root}/timings.json" <<'JSON'
{"BigTests": 100, "MidTests": 60, "SmallTests": 40, "ControllerTests": 30, "TinyTests": 10, "GoneTests": 500}
JSON

shard() {
  python3 -I "${select}" --timings "${test_root}/timings.json" --tests "${test_root}/tests" --target VoiceMuxTests \
    --shard "$1" --of "$2"
}

all=""
for k in 1 2 3 4; do
  out="$(shard "${k}" 4)"
  all+="${out}"$'\n'
  if [[ -n "${out}" ]] && grep -qv '^-only-testing:VoiceMuxTests/[A-Za-z]*Tests$' <<< "${out}"; then
    fail "shard ${k}: unexpected line in: ${out}"
  fi
done
got="$(grep -v '^$' <<< "${all}" | sort)"
want="$(printf -- '-only-testing:VoiceMuxTests/%s\n' BigTests ControllerTests MidTests NewTests SmallTests TinyTests | sort)"
[[ "${got}" == "${want}" ]] || fail "union of shards: got
${got}
want
${want}"
grep -q "GoneTests" <<< "${all}" && fail "a timed class that no longer exists was selected"

# Longest first into the least loaded: 100 | 60 | 40 | 30+10, so no other timed class shares BigTests's shard.
first="$(shard 1 4)"
grep -q "/BigTests$" <<< "${first}" || fail "shard 1 should hold BigTests: ${first}"
if grep -qE "/(MidTests|SmallTests|ControllerTests|TinyTests)$" <<< "${first}"; then
  fail "a timed class shares BigTests's shard: ${first}"
fi

# An untimed class lands the same way every time.
[[ "$(shard 2 4; shard 3 4; shard 4 4)" == "$(shard 2 4; shard 3 4; shard 4 4)" ]] || fail "selection isn't stable"

# More shards than classes: the extra shards are empty.
[[ -z "$(shard 9 9)" ]] || fail "shard 9 of 9 should be empty: $(shard 9 9)"

printf 'select_test_shard tests passed\n'
