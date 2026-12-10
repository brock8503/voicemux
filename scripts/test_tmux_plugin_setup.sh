#!/usr/bin/env bash
# Tests VoiceMuxApp/Resources/tmux_plugin_setup.sh, the script setup runs on a server to find and install the
# tmux plugin, against a temporary HOME with fake tmux, git and TPM.
set -euo pipefail

script="$(pwd)/VoiceMuxApp/Resources/tmux_plugin_setup.sh"
clone_url="https://github.com/brock8503/tmux-voicemux-plugin"
test_root="$(mktemp -d)"
failures=0
# Paths under HOME come back in this form.
home_mark='~'

cleanup() {
  rm -rf "${test_root}"
}
trap cleanup EXIT

fail() {
  printf 'FAIL: %s: %s\n' "${current_test}" "$1" >&2
  failures=$((failures + 1))
}

# A fresh HOME with fake tools on PATH. The fakes log their arguments to $log.
# tmux: show-environment prints TMUX_PLUGIN_MANAGER_PATH when $FAKE_TPM_PATH is set; show-options prints 1 once
# source-file has run; source-file touches the marker. git: clone fails when $FAKE_GIT_FAIL is set, hangs when
# $FAKE_GIT_HANG is set (logging its sleep's pid), asks for credentials like an https clone of a missing GitHub
# repo when $FAKE_GIT_PROMPT is set, else makes the target with a voicemux.tmux in it.
new_home() {
  test_home="${test_root}/${current_test}"
  bin="${test_home}.bin"
  log="${test_home}.log"
  mkdir -p "${test_home}" "${bin}"
  : > "${log}"
  cat > "${bin}/tmux" <<'EOF'
#!/bin/sh
printf 'tmux %s\n' "$*" >> "$FAKE_LOG"
case "$1" in
  show-environment) [ -n "${FAKE_TPM_PATH:-}" ] && printf 'TMUX_PLUGIN_MANAGER_PATH=%s\n' "$FAKE_TPM_PATH"; exit 0 ;;
  show-options) [ -e "$FAKE_LOG.loaded" ] && printf '1\n'; exit 0 ;;
  source-file) touch "$FAKE_LOG.loaded"; exit 0 ;;
esac
exit 0
EOF
  cat > "${bin}/git" <<'EOF'
#!/bin/sh
printf 'git %s\n' "$*" >> "$FAKE_LOG"
[ -n "${FAKE_GIT_LOCK:-}" ] && chmod 444 "$FAKE_GIT_LOCK"
printf 'gitenv %s %s %s=%s\n' "${GIT_TERMINAL_PROMPT:-}" "${GIT_ASKPASS:-}" "${GIT_CONFIG_KEY_0:-}" \
  "${GIT_CONFIG_VALUE_0-unset}" >> "$FAKE_LOG"
[ -n "${FAKE_GIT_FAIL:-}" ] && exit 128
if [ -n "${FAKE_GIT_HANG:-}" ]; then
  sleep 30 &
  printf 'sleeper %s\n' "$!" >> "$FAKE_LOG"
  wait
  exit 0
fi
if [ -n "${FAKE_GIT_PROMPT:-}" ]; then
  # A terminal prompt, or no askpass, would wait for an answer that never comes.
  if [ "${GIT_TERMINAL_PROMPT:-1}" != 0 ] || [ -z "${GIT_ASKPASS:-}" ]; then sleep 30; exit 0; fi
  [ -n "$("$GIT_ASKPASS" "Username for 'https://github.com': ")" ] || exit 128
fi
for target; do :; done
mkdir -p "$target" && touch "$target/voicemux.tmux"
EOF
  chmod +x "${bin}/tmux" "${bin}/git"
}

# TPM in $1 (a plugins dir). Its install_plugins fails when $FAKE_TPM_FAIL is set, else makes the plugin dir.
add_tpm() {
  local plugins="$1"
  mkdir -p "${plugins}/tpm/bin"
  printf '#!/bin/sh\n' > "${plugins}/tpm/tpm"
  cat > "${plugins}/tpm/bin/install_plugins" <<EOF
#!/bin/sh
printf 'install_plugins\n' >> "\$FAKE_LOG"
[ -n "\${FAKE_TPM_FAIL:-}" ] && exit 1
if [ -n "\${FAKE_TPM_HANG:-}" ]; then
  sleep 30 &
  printf 'sleeper %s\n' "\$!" >> "\$FAKE_LOG"
  wait
fi
mkdir -p "${plugins}/tmux-voicemux-plugin" && touch "${plugins}/tmux-voicemux-plugin/voicemux.tmux"
[ -n "\${FAKE_TPM_OTHER_FAIL:-}" ] && exit 1
exit 0
EOF
  chmod +x "${plugins}/tpm/tpm" "${plugins}/tpm/bin/install_plugins"
}

run_script() {
  HOME="${test_home}" PATH="${bin}:/usr/bin:/bin" FAKE_LOG="${log}" XDG_CONFIG_HOME='' ${TEST_SHELL:-/bin/sh} "${script}" "$@"
}

# The value of `key` in a detect report on stdin.
field() {
  sed -n "/^--config--\$/q; s/^$1=//p"
}

sum_of() {
  cksum < "$1" | awk '{print $1 " " $2}'
}

test_detect_reports_a_bare_home() {
  new_home
  local report
  report="$(run_script detect)"
  [ "$(field config <<< "${report}")" = "${home_mark}/.tmux.conf" ] || fail "config: $(field config <<< "${report}")"
  [ "$(field configLocation <<< "${report}")" = "none" ] || fail "configLocation"
  [ "$(field configSum <<< "${report}")" = "0 0" ] || fail "configSum"
  [ "$(field configBytes <<< "${report}")" = "0" ] || fail "configBytes"
  [ "$(field pluginsDir <<< "${report}")" = "${home_mark}/.tmux/plugins" ] || fail "pluginsDir"
  [ "$(field tpm <<< "${report}")" = "0" ] || fail "tpm"
  [ "$(field pluginDir <<< "${report}")" = "0" ] || fail "pluginDir"
  [ "$(field loaded <<< "${report}")" = "0" ] || fail "loaded"
  [ "$(field git <<< "${report}")" = "1" ] || fail "git"
  [ "$(field tmux <<< "${report}")" = "1" ] || fail "tmux"
  grep -qx -- '--config--' <<< "${report}" || fail "no --config-- line"
}

test_detect_reports_tpm_and_the_config_text() {
  new_home
  add_tpm "${test_home}/.tmux/plugins"
  printf 'set -g mouse on\nrun '\''~/.tmux/plugins/tpm/tpm'\''\n' > "${test_home}/.tmux.conf"
  local report
  report="$(run_script detect)"
  [ "$(field tpm <<< "${report}")" = "1" ] || fail "tpm"
  [ "$(field configLocation <<< "${report}")" = "home" ] || fail "configLocation"
  [ "$(field configSum <<< "${report}")" = "$(sum_of "${test_home}/.tmux.conf")" ] || fail "configSum"
  run_script detect | sed '1,/^--config--$/d' > "${test_home}.text"
  cmp -s "${test_home}.text" "${test_home}/.tmux.conf" || fail "config text differs"
}

test_detect_reports_the_xdg_layout() {
  new_home
  mkdir -p "${test_home}/.config/tmux"
  printf 'set -g mouse on\n' > "${test_home}/.config/tmux/tmux.conf"
  add_tpm "${test_home}/.config/tmux/plugins"
  local report
  report="$(run_script detect)"
  [ "$(field config <<< "${report}")" = "${home_mark}/.config/tmux/tmux.conf" ] || fail "config"
  [ "$(field configLocation <<< "${report}")" = "xdg" ] || fail "configLocation"
  [ "$(field pluginsDir <<< "${report}")" = "${home_mark}/.config/tmux/plugins" ] || fail "pluginsDir"
  [ "$(field tpm <<< "${report}")" = "1" ] || fail "tpm"
}

test_detect_follows_tpms_own_path() {
  new_home
  add_tpm "${test_home}/elsewhere"
  local report
  report="$(FAKE_TPM_PATH="${test_home}/elsewhere/" run_script detect)"
  [ "$(field pluginsDir <<< "${report}")" = "${home_mark}/elsewhere" ] || fail "pluginsDir: $(field pluginsDir <<< "${report}")"
  [ "$(field tpm <<< "${report}")" = "1" ] || fail "tpm"
}

test_detect_leaves_out_a_large_config() {
  new_home
  head -c 300000 /dev/zero | tr '\0' 'x' > "${test_home}/.tmux.conf"
  local report
  report="$(run_script detect)"
  [ "$(field configBytes <<< "${report}")" = "300000" ] || fail "configBytes"
  [ -z "$(sed '1,/^--config--$/d' <<< "${report}")" ] || fail "text was sent"
}

test_install_backs_up_then_writes_the_new_text() {
  new_home
  add_tpm "${test_home}/.tmux/plugins"
  printf 'old\n' > "${test_home}/.tmux.conf"
  local sum out backup
  sum="$(sum_of "${test_home}/.tmux.conf")"
  out="$(printf 'new\n' | run_script install "${sum}" tpm "${clone_url}")" || fail "exit $?"
  [ "$(cat "${test_home}/.tmux.conf")" = "new" ] || fail "config not written"
  backup="$(field backup <<< "${out}")"
  [ "$(cat "${test_home}/${backup#\~/}")" = "old" ] || fail "backup: ${backup}"
  grep -q '^install_plugins$' "${log}" || fail "install_plugins didn't run"
  grep -q "^tmux source-file ${test_home}/.tmux.conf\$" "${log}" || fail "source-file didn't run"
}

test_install_writes_through_a_symlink() {
  new_home
  add_tpm "${test_home}/.tmux/plugins"
  mkdir -p "${test_home}/dotfiles"
  printf 'old\n' > "${test_home}/dotfiles/tmux.conf"
  ln -s "${test_home}/dotfiles/tmux.conf" "${test_home}/.tmux.conf"
  local sum
  sum="$(sum_of "${test_home}/.tmux.conf")"
  printf 'new\n' | run_script install "${sum}" tpm "${clone_url}" > /dev/null || fail "exit $?"
  [ -L "${test_home}/.tmux.conf" ] || fail "the link was replaced"
  [ "$(cat "${test_home}/dotfiles/tmux.conf")" = "new" ] || fail "target not written"
}

test_install_refuses_a_config_that_changed() {
  new_home
  add_tpm "${test_home}/.tmux/plugins"
  printf 'old\n' > "${test_home}/.tmux.conf"
  local status=0
  printf 'new\n' | run_script install "1 2" tpm "${clone_url}" > /dev/null || status=$?
  [ "${status}" = 3 ] || fail "exit ${status}"
  [ "$(cat "${test_home}/.tmux.conf")" = "old" ] || fail "config written"
  [ -z "$(find "${test_home}" -maxdepth 1 -name '*.voicemux-backup-*')" ] || fail "backup made"
}

test_direct_install_clones_once() {
  new_home
  local out
  out="$(printf 'run-shell x\n' | run_script install "0 0" direct "${clone_url}")" || fail "exit $?"
  grep -q "^git clone --depth 1 ${clone_url} ${test_home}/.tmux/plugins/tmux-voicemux-plugin\$" "${log}" ||
    fail "clone: $(cat "${log}")"
  [ "$(field loaded <<< "${out}")" = "1" ] || fail "not loaded"
  [ -z "$(field backup <<< "${out}")" ] || fail "a missing config was backed up"
  : > "${log}"
  printf 'run-shell x\n' | run_script install "$(sum_of "${test_home}/.tmux.conf")" direct "${clone_url}" > /dev/null ||
    fail "second exit $?"
  ! grep -q '^git ' "${log}" || fail "cloned again"
}

test_direct_install_reports_a_failed_clone() {
  new_home
  mkdir -p "${test_home}/dotfiles"
  printf 'old\nno newline' > "${test_home}/dotfiles/tmux.conf"
  ln -s "${test_home}/dotfiles/tmux.conf" "${test_home}/.tmux.conf"
  cp "${test_home}/dotfiles/tmux.conf" "${test_home}.before"
  local sum status=0
  sum="$(sum_of "${test_home}/.tmux.conf")"
  printf 'new\n' | FAKE_GIT_FAIL=1 run_script install "${sum}" direct "${clone_url}" > /dev/null || status=$?
  [ "${status}" = 4 ] || fail "exit ${status}"
  cmp -s "${test_home}.before" "${test_home}/dotfiles/tmux.conf" || fail "config not restored"
  [ -L "${test_home}/.tmux.conf" ] || fail "the link was replaced"
  [ -n "$(find "${test_home}" -maxdepth 1 -name '.tmux.conf.voicemux-backup-*')" ] || fail "backup removed"
  ! grep -q 'source-file' "${log}" || fail "source-file ran"
}

test_tpm_install_failure_restores_the_config() {
  new_home
  add_tpm "${test_home}/.tmux/plugins"
  printf 'old\n' > "${test_home}/.tmux.conf"
  cp "${test_home}/.tmux.conf" "${test_home}.before"
  local sum status=0
  sum="$(sum_of "${test_home}/.tmux.conf")"
  printf 'new\n' | FAKE_TPM_FAIL=1 run_script install "${sum}" tpm "${clone_url}" > /dev/null || status=$?
  [ "${status}" = 5 ] || fail "exit ${status}"
  cmp -s "${test_home}.before" "${test_home}/.tmux.conf" || fail "config not restored"
  ! grep -q 'source-file' "${log}" || fail "source-file ran"
}

# TPM's install_plugins fails when any plugin in the config fails; ours is judged by its own file.
test_another_plugins_failure_doesnt_undo_ours() {
  new_home
  add_tpm "${test_home}/.tmux/plugins"
  printf 'old\n' > "${test_home}/.tmux.conf"
  local sum out
  sum="$(sum_of "${test_home}/.tmux.conf")"
  out="$(printf 'new\n' | FAKE_TPM_OTHER_FAIL=1 run_script install "${sum}" tpm "${clone_url}")" || fail "exit $?"
  [ "$(cat "${test_home}/.tmux.conf")" = "new" ] || fail "config restored"
  [ "$(field loaded <<< "${out}")" = "1" ] || fail "not loaded"
}

# A leftover directory without the plugin's entry point is not an install.
test_a_partial_plugin_dir_is_not_installed() {
  new_home
  mkdir -p "${test_home}/.tmux/plugins/tmux-voicemux-plugin"
  local status=0
  printf 'new\n' | run_script install "0 0" direct "${clone_url}" > /dev/null || status=$?
  [ "${status}" = 4 ] || fail "exit ${status}"
  [ ! -e "${test_home}/.tmux.conf" ] || fail "config left behind"
}

# When the original can't be put back, the app must not say the config is unchanged.
test_a_failed_restore_exits_7() {
  new_home
  printf 'old\n' > "${test_home}/.tmux.conf"
  local sum status=0
  sum="$(sum_of "${test_home}/.tmux.conf")"
  printf 'new\n' | FAKE_GIT_FAIL=1 FAKE_GIT_LOCK="${test_home}/.tmux.conf" \
    run_script install "${sum}" direct "${clone_url}" > /dev/null 2>&1 || status=$?
  chmod 644 "${test_home}/.tmux.conf"
  [ "${status}" = 7 ] || fail "exit ${status}"
  [ -n "$(find "${test_home}" -maxdepth 1 -name '.tmux.conf.voicemux-backup-*')" ] || fail "backup removed"
}

test_a_failed_fetch_with_no_config_leaves_none() {
  new_home
  local status=0
  printf 'new\n' | FAKE_GIT_FAIL=1 run_script install "0 0" direct "${clone_url}" > /dev/null || status=$?
  [ "${status}" = 4 ] || fail "exit ${status}"
  [ ! -e "${test_home}/.tmux.conf" ] || fail "config left behind"
}

test_install_reports_loaded() {
  new_home
  add_tpm "${test_home}/.tmux/plugins"
  local out
  out="$(printf 'new\n' | run_script install "0 0" tpm "${clone_url}")" || fail "exit $?"
  [ "$(field loaded <<< "${out}")" = "1" ] || fail "loaded: ${out}"
}

# The app passes the server's tmux path as tmux_program, ahead of the script, when it has one.
test_the_servers_tmux_program_is_used() {
  new_home
  mkdir -p "${test_home}.opt"
  mv "${bin}/tmux" "${test_home}.opt/tmux"
  local report out
  report="$(tmux_program="${test_home}.opt/tmux" run_script detect)"
  [ "$(field tmux <<< "${report}")" = "1" ] || fail "tmux not found at its path"
  report="$(run_script detect)"
  [ "$(field tmux <<< "${report}")" = "0" ] || fail "found a tmux that isn't on PATH"
  out="$(printf 'new\n' | FAKE_GIT_FAIL='' tmux_program="${test_home}.opt/tmux" run_script install "0 0" direct "${clone_url}")" ||
    fail "exit $?"
  grep -q "^tmux source-file ${test_home}/.tmux.conf\$" "${log}" || fail "source-file didn't use the path"
  [ "$(field loaded <<< "${out}")" = "1" ] || fail "loaded read the wrong tmux"
}

# Every process the fake left sleeping has been stopped.
assert_no_sleepers() {
  local pid
  while read -r pid; do
    ! kill -0 "${pid}" 2>/dev/null || { kill "${pid}"; fail "left ${pid} running"; }
  done < <(sed -n 's/^sleeper //p' "${log}")
}

test_a_hanging_clone_is_stopped_and_the_config_restored() {
  new_home
  printf 'old\n' > "${test_home}/.tmux.conf"
  local status=0 start=${SECONDS}
  printf 'new\n' | FAKE_GIT_HANG=1 fetch_limit=2 run_script install "$(sum_of "${test_home}/.tmux.conf")" direct \
    "${clone_url}" > /dev/null || status=$?
  [ "${status}" = 4 ] || fail "exit ${status}"
  [ $((SECONDS - start)) -lt 10 ] || fail "took $((SECONDS - start)) s"
  [ "$(cat "${test_home}/.tmux.conf")" = old ] || fail "config not restored"
  assert_no_sleepers
}

test_a_hanging_tpm_install_is_stopped_and_the_config_restored() {
  new_home
  add_tpm "${test_home}/.tmux/plugins"
  printf "run '~/.tmux/plugins/tpm/tpm'\n" > "${test_home}/.tmux.conf"
  cp "${test_home}/.tmux.conf" "${test_home}.before"
  local status=0 start=${SECONDS}
  printf 'new\n' | FAKE_TPM_HANG=1 fetch_limit=2 run_script install "$(sum_of "${test_home}/.tmux.conf")" tpm \
    "${clone_url}" > /dev/null || status=$?
  [ "${status}" = 5 ] || fail "exit ${status}"
  [ $((SECONDS - start)) -lt 10 ] || fail "took $((SECONDS - start)) s"
  cmp -s "${test_home}.before" "${test_home}/.tmux.conf" || fail "config not restored"
  assert_no_sleepers
}

test_git_never_asks_for_credentials() {
  new_home
  local status=0 start=${SECONDS}
  printf 'new\n' | FAKE_GIT_PROMPT=1 run_script install "0 0" direct "${clone_url}" > /dev/null || status=$?
  [ "${status}" = 4 ] || fail "exit ${status}"
  [ $((SECONDS - start)) -lt 10 ] || fail "waited for an answer: $((SECONDS - start)) s"
  grep -q '^gitenv 0 true credential.helper=$' "${log}" || fail "git env: $(grep gitenv "${log}")"
  [ ! -e "${test_home}/.tmux.conf" ] || fail "config left behind"
}

test_a_no_op_install_doesnt_touch_the_config() {
  new_home
  mkdir -p "${test_home}/.tmux/plugins/tmux-voicemux-plugin"
  touch "${test_home}/.tmux/plugins/tmux-voicemux-plugin/voicemux.tmux"
  printf 'run-shell x\n' > "${test_home}/.tmux.conf"
  touch -t 200001010000 "${test_home}/.tmux.conf"
  touch -t 200001010001 "${test_home}.mark"
  local out
  out="$(printf 'run-shell x\n' | run_script install "$(sum_of "${test_home}/.tmux.conf")" direct "${clone_url}")" ||
    fail "exit $?"
  [ -z "$(field backup <<< "${out}")" ] || fail "reported a backup"
  [ -z "$(find "${test_home}" -maxdepth 1 -name '.tmux.conf.voicemux-backup-*')" ] || fail "backed up"
  [ "${test_home}/.tmux.conf" -nt "${test_home}.mark" ] && fail "config rewritten"
  ! grep -q '^git ' "${log}" || fail "cloned"
  grep -q 'source-file' "${log}" || fail "didn't source the config"
}

test_a_failed_fetch_after_no_write_leaves_the_config() {
  new_home
  add_tpm "${test_home}/.tmux/plugins"
  printf "set -g @plugin 'brock8503/tmux-voicemux-plugin'\nrun '~/.tmux/plugins/tpm/tpm'\n" > "${test_home}/.tmux.conf"
  cp "${test_home}/.tmux.conf" "${test_home}.before"
  local status=0
  FAKE_TPM_FAIL=1 run_script install "$(sum_of "${test_home}/.tmux.conf")" tpm "${clone_url}" \
    < "${test_home}.before" > /dev/null || status=$?
  [ "${status}" = 5 ] || fail "exit ${status}"
  cmp -s "${test_home}.before" "${test_home}/.tmux.conf" || fail "config changed or removed"
  [ -z "$(find "${test_home}" -maxdepth 1 -name '.tmux.conf.voicemux-backup-*')" ] || fail "backed up"
}

test_a_bad_mode_exits_2() {
  new_home
  local status=0
  run_script frobnicate > /dev/null 2>&1 || status=$?
  [ "${status}" = 2 ] || fail "exit ${status}"
  status=0
  run_script install "0 0" sideways "${clone_url}" < /dev/null > /dev/null 2>&1 || status=$?
  [ "${status}" = 2 ] || fail "bad method exit ${status}"
}

tests="$(declare -F | awk '$3 ~ /^test_/ {print $3}')"
for current_test in ${tests}; do
  "${current_test}"
done

if [ "${failures}" -gt 0 ]; then
  printf '%s failure(s)\n' "${failures}" >&2
  exit 1
fi
printf 'PASS: tmux plugin setup script (%s tests)\n' "$(wc -w <<< "${tests}" | tr -d ' ')"
