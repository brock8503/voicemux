#!/usr/bin/env bash
# Slow down or drop TCP traffic to a local test sshd using dummynet and pf.
# Rules live in their own pf anchor (voicemux_netem); `off` removes them.
set -euo pipefail

anchor="voicemux_netem"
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

  # The anchor only takes effect when the main ruleset references it, so load
  # the system ruleset plus a reference to our anchor. `off` restores it.
  { cat /etc/pf.conf
    printf 'dummynet-anchor "%s"\nanchor "%s"\n' "${anchor}" "${anchor}"
  } | run_with_stdin pfctl -f -

  printf '%s\n' \
    "dummynet in proto tcp from any to any port ${port} pipe ${pipe_id}" \
    "dummynet out proto tcp from any to any port ${port} pipe ${pipe_id}" |
    run_with_stdin pfctl -a "${anchor}" -f -

  if [ -n "${VOICEMUX_NETEM_DRY_RUN:-}" ]; then
    printf '%s\n' "pfctl -E (token saved to ${token_file})"
  else
    sudo pfctl -E 2>&1 | sed -n 's/^Token : //p' >"${token_file}"
  fi
}

cmd_off() {
  run pfctl -a "${anchor}" -F all
  run dnctl -q flush
  run pfctl -f /etc/pf.conf
  if [ -n "${VOICEMUX_NETEM_DRY_RUN:-}" ]; then
    printf '%s\n' "pfctl -X <token from ${token_file}>"
  elif [ -s "${token_file}" ]; then
    sudo pfctl -X "$(cat "${token_file}")"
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
