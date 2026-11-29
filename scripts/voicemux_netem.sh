#!/usr/bin/env bash
# Slow down or drop TCP traffic to a local test sshd using dummynet and pf.
# Rules live in their own pf anchor (voicemux_netem); `off` removes them.
set -euo pipefail

# Nested under com.apple so the stock /etc/pf.conf (which already has
# `dummynet-anchor "com.apple/*"` and `anchor "com.apple/*"`) evaluates it
# without us reloading the main ruleset.
anchor="com.apple/voicemux_netem"
pipe_id=1
token_file="${TMPDIR:-/tmp}/voicemux_netem.token"

usage() {
  cat >&2 <<USAGE
usage: $(basename "$0") on --port <port> [--delay-ms N] [--loss PCT] [--bw KBIT]
       $(basename "$0") off
       $(basename "$0") status
USAGE
  exit 2
}

# Print the command in dry-run mode, otherwise run it with sudo.
run() {
  if [ -n "${VOICEMUX_NETEM_DRY_RUN:-}" ]; then
    printf '%s\n' "$*"
  else
    sudo "$@"
  fi
}

# Feed stdin to a command; in dry-run mode echo the command and its input.
run_with_stdin() {
  if [ -n "${VOICEMUX_NETEM_DRY_RUN:-}" ]; then
    printf '%s\n' "$*"
    sed 's/^/  /'
  else
    sudo "$@"
  fi
}

require_system_anchor() {
  [ -z "${VOICEMUX_NETEM_DRY_RUN:-}" ] || return 0
  if ! sudo pfctl -sr 2>/dev/null | grep -q 'com.apple/\*' ||
    ! grep -q 'dummynet-anchor "com.apple/\*"' /etc/pf.conf; then
    printf 'error: the main pf ruleset lacks the com.apple/* anchors; refusing to alter it\n' >&2
    exit 1
  fi
}

cmd_on() {
  local port="" delay="" loss="" bw=""
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --port) [ "$#" -ge 2 ] || usage; port="$2"; shift 2 ;;
      --delay-ms) [ "$#" -ge 2 ] || usage; delay="$2"; shift 2 ;;
      --loss) [ "$#" -ge 2 ] || usage; loss="$2"; shift 2 ;;
      --bw) [ "$#" -ge 2 ] || usage; bw="$2"; shift 2 ;;
      *) usage ;;
    esac
  done
  [ -n "${port}" ] || usage

  local pipe_args=()
  [ -z "${delay}" ] || pipe_args+=(delay "${delay}")
  [ -z "${loss}" ] || pipe_args+=(plr "$(awk -v p="${loss}" 'BEGIN { printf "%g", p / 100 }')")
  [ -z "${bw}" ] || pipe_args+=(bw "${bw}Kbit/s")

  # dnctl rejects an empty config, so fall back to a no-op delay.
  [ "${#pipe_args[@]}" -gt 0 ] || pipe_args=(delay 0)

  run dnctl pipe "${pipe_id}" config "${pipe_args[@]}"

  if [ -s "${token_file}" ]; then
    printf 'error: netem already on (token file %s exists); run off first\n' "${token_file}" >&2
    exit 1
  fi
  require_system_anchor

  printf '%s\n' \
    "dummynet in proto tcp from any to any port ${port} pipe ${pipe_id}" \
    "dummynet out proto tcp from any to any port ${port} pipe ${pipe_id}" |
    run_with_stdin pfctl -a "${anchor}" -f -

  if [ -n "${VOICEMUX_NETEM_DRY_RUN:-}" ]; then
    printf '%s\n' "pfctl -E (token saved to ${token_file})"
  else
    local token
    token="$(sudo pfctl -E 2>&1 | sed -n 's/^Token : //p')"
    if [ -z "${token}" ]; then
      printf 'warning: could not parse a pfctl -E token; run off to clean up\n' >&2
    fi
    printf '%s\n' "${token}" >"${token_file}"
  fi
}

# Best-effort: every step runs, and the token is always released.
cmd_off() {
  run pfctl -a "${anchor}" -F all || printf 'warning: anchor flush failed\n' >&2
  run dnctl -q flush || printf 'warning: dnctl flush failed\n' >&2
  if [ -n "${VOICEMUX_NETEM_DRY_RUN:-}" ]; then
    printf '%s\n' "pfctl -X <token from ${token_file}>"
  elif [ -s "${token_file}" ]; then
    sudo pfctl -X "$(cat "${token_file}")" || printf 'warning: pfctl -X failed\n' >&2
    rm -f "${token_file}"
  fi
}

cmd_status() {
  run dnctl list
  run pfctl -a "${anchor}" -s rules
}

[ "$#" -ge 1 ] || usage
subcommand="$1"
shift
case "${subcommand}" in
  on) cmd_on "$@" ;;
  off) cmd_off ;;
  status) cmd_status ;;
  *) usage ;;
esac
