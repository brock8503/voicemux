#!/usr/bin/env bash
set -euo pipefail

script="scripts/voicemux_netem.sh"

fail() {
  printf 'FAIL: %s\n' "$1" >&2
  exit 1
}

assert_contains() {
  local haystack="$1"
  local needle="$2"

  case "${haystack}" in
    *"${needle}"*) ;;
    *) fail "expected output to contain: ${needle}
--- output ---
${haystack}" ;;
  esac
}

assert_not_contains() {
  case "$1" in
    *"$2"*) fail "expected output not to contain: $2" ;;
  esac
}

dry_run() {
  VOICEMUX_NETEM_DRY_RUN=1 TMPDIR="${test_tmp}" bash "${script}" "$@"
}

test_tmp="$(mktemp -d)"
trap 'rm -rf "${test_tmp}"' EXIT

on_output="$(dry_run on --port 2222 --delay-ms 150 --loss 5)"
assert_contains "${on_output}" "dnctl pipe 1 config delay 150 plr 0.05"
assert_contains "${on_output}" "pfctl -a com.apple/voicemux_netem -f -"
assert_contains "${on_output}" "pfctl -E"
assert_not_contains "${on_output}" "pf.conf"
assert_contains "${on_output}" "dummynet in proto tcp from any to any port 2222 pipe 1"
assert_contains "${on_output}" "dummynet out proto tcp from any to any port 2222 pipe 1"

bw_output="$(dry_run on --port 2222 --bw 256)"
assert_contains "${bw_output}" "dnctl pipe 1 config bw 256Kbit/s"

off_output="$(dry_run off)"
assert_contains "${off_output}" "pfctl -a com.apple/voicemux_netem -F all"
assert_contains "${off_output}" "dnctl -q flush"
assert_contains "${off_output}" "pfctl -X"
assert_not_contains "${off_output}" "pf.conf"

status_output="$(dry_run status)"
assert_contains "${status_output}" "dnctl list"
assert_contains "${status_output}" "pfctl -a com.apple/voicemux_netem -s rules"

stderr_file="${test_tmp}/stderr"
status=0
dry_run on --delay-ms 100 >/dev/null 2>"${stderr_file}" || status=$?
test "${status}" = "2" || fail "expected exit 2 without --port, got ${status}"
assert_contains "$(cat "${stderr_file}")" "usage:"

printf 'PASS: voicemux_netem\n'
