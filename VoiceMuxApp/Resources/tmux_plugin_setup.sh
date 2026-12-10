#!/bin/sh
# Setup's tmux plugin step runs this on the server, as `sh -c '<script>' voicemux-setup <mode> ...`.
#
#   detect
#     Prints key=value lines about the tmux config, TPM and the plugin, then a line `--config--` and the
#     config's text (left out when larger than 262144 bytes). Paths are printed with ~ for $HOME.
#   install <configSum> <tpm|direct> <cloneURL>
#     Reads the new config text on stdin. Refuses (exit 3) when the config's cksum is no longer <configSum>.
#     Backs the config up to <config>.voicemux-backup-<time>, writes the new text through any symlink, then
#     installs the plugin: TPM's install_plugins, or a clone of <cloneURL>. When that can't fetch the plugin
#     (exit 4 for the clone, 5 for TPM), the original text is put back and the backup kept. Then it sources
#     the config and prints `loaded=` and `backup=`. A new text the same as the config is neither backed up
#     nor written, and a plugin already there isn't fetched again. git never asks for credentials, and a
#     fetch still running after fetch_limit seconds is stopped and counts as failed.
#
# tmux is the server's own when the app sets tmux_program ahead of the script (its Edit Server path); the app also
# extends PATH with the folders package managers install to, as it does to run tmux. fetch_limit (seconds) may
# be set the same way.
#
# Exit codes: 2 bad arguments, 3 the config changed, 4 the clone failed, 5 TPM's install failed, 6 the config
# couldn't be backed up or written, 7 the config couldn't be put back after 4, 5 or 6 (the backup is kept).
set -u

max_text_bytes=262144
fetch_limit=${fetch_limit:-90}
# How a path under $HOME is printed.
home_mark='~'

tilde() {
	case $1 in
	"$HOME") printf '%s' "$home_mark" ;;
	"$HOME"/*) printf '%s/%s' "$home_mark" "${1#"$HOME"/}" ;;
	*) printf '%s' "$1" ;;
	esac
}

has() {
	command -v "$1" >/dev/null 2>&1
}

tm() {
	"${tmux_program:-tmux}" "$@"
}

has_tmux() {
	has "${tmux_program:-tmux}"
}

# Sets config and location: ~/.tmux.conf, else the XDG config, else ~/.tmux.conf that doesn't exist yet.
find_config() {
	xdg_dir=${XDG_CONFIG_HOME:-$HOME/.config}/tmux
	if [ -e "$HOME/.tmux.conf" ]; then
		config=$HOME/.tmux.conf
		location=home
	elif [ -e "$xdg_dir/tmux.conf" ]; then
		config=$xdg_dir/tmux.conf
		location=xdg
	else
		config=$HOME/.tmux.conf
		location=none
	fi
}

# Sets plugins: TPM's own path when the tmux server has one, else where TPM would put plugins.
find_plugins() {
	plugins=
	if has_tmux; then
		plugins=$(tm show-environment -g TMUX_PLUGIN_MANAGER_PATH 2>/dev/null |
			sed -n 's/^TMUX_PLUGIN_MANAGER_PATH=//p')
	fi
	plugins=${plugins%/}
	if [ -z "$plugins" ]; then
		if [ "$location" = xdg ]; then
			plugins=$xdg_dir/plugins
		else
			plugins=$HOME/.tmux/plugins
		fi
	fi
}

config_sum() {
	if [ -f "$config" ]; then
		cksum <"$config" | awk '{ print $1 " " $2 }'
	else
		printf '0 0\n'
	fi
}

flag() {
	if "$@"; then printf 1; else printf 0; fi
}

is_loaded() {
	has_tmux && [ -n "$(tm show-options -gv @voicemux-schema 2>/dev/null)" ]
}

detect() {
	bytes=0
	if [ -f "$config" ]; then
		bytes=$(wc -c <"$config" | tr -d ' ')
	fi
	printf 'config=%s\n' "$(tilde "$config")"
	printf 'configLocation=%s\n' "$location"
	printf 'configSum=%s\n' "$(config_sum)"
	printf 'configBytes=%s\n' "$bytes"
	printf 'pluginsDir=%s\n' "$(tilde "$plugins")"
	printf 'tpm=%s\n' "$(flag test -x "$plugins/tpm/tpm")"
	printf 'pluginDir=%s\n' "$(flag test -e "$plugins/tmux-voicemux-plugin/voicemux.tmux")"
	printf 'loaded=%s\n' "$(flag is_loaded)"
	printf 'git=%s\n' "$(flag has git)"
	printf 'tmux=%s\n' "$(flag has_tmux)"
	printf -- '--config--\n'
	if [ "$bytes" -gt 0 ] && [ "$bytes" -le "$max_text_bytes" ]; then
		cat "$config"
	fi
}

# Stops process $1 and everything it started, children first so nothing is orphaned to run on.
stop_tree() {
	for child in $(pgrep -P "$1" 2>/dev/null); do
		stop_tree "$child"
	done
	kill "$1" 2>/dev/null
}

# Runs a command with no input or output, stopping it after fetch_limit seconds. Returns its status, or 124
# when it was stopped.
fetch() {
	"$@" </dev/null >/dev/null 2>&1 &
	job=$!
	waited=0
	while kill -0 "$job" 2>/dev/null; do
		if [ "$waited" -ge "$fetch_limit" ]; then
			stop_tree "$job"
			wait "$job" 2>/dev/null
			return 124
		fi
		sleep 1
		waited=$((waited + 1))
	done
	wait "$job"
}

# Puts the config back as it was before install wrote it, then exits with $1; exits 7 instead when it can't.
restore_and_exit() {
	if [ "$wrote" = 0 ]; then
		:
	elif [ -n "$backup" ]; then
		cat "$backup" >"$config" 2>/dev/null || exit 7
	else
		rm -f "$config" || exit 7
	fi
	exit "$1"
}

install() {
	expected_sum=$1
	method=$2
	clone_url=$3
	case $method in
	tpm | direct) ;;
	*) exit 2 ;;
	esac

	new_text=$(mktemp "${TMPDIR:-/tmp}/voicemux-setup.XXXXXX") || exit 6
	trap 'rm -f "$new_text"' EXIT
	cat >"$new_text" || exit 6

	[ "$(config_sum)" = "$expected_sum" ] || exit 3

	backup=
	wrote=0
	# Nothing to add (the line is there already): the config stays as it is, unbacked-up.
	if [ "$location" = none ] || ! cmp -s "$new_text" "$config"; then
		if [ "$location" != none ]; then
			backup=$config.voicemux-backup-$(date +%Y%m%d%H%M%S)
			cp -p "$config" "$backup" || exit 6
		fi
		mkdir -p "$(dirname "$config")" || exit 6
		wrote=1
		if ! cat "$new_text" >"$config"; then
			restore_and_exit 6
		fi
	fi

	# A plugin that can't be fetched (the repository missing, or private) must never stop to ask for a password:
	# no terminal prompt, an askpass that answers nothing, and no credential helper, which could open a dialog.
	GIT_TERMINAL_PROMPT=0
	GIT_ASKPASS=true
	GIT_CONFIG_COUNT=1
	GIT_CONFIG_KEY_0=credential.helper
	GIT_CONFIG_VALUE_0=
	export GIT_TERMINAL_PROMPT GIT_ASKPASS GIT_CONFIG_COUNT GIT_CONFIG_KEY_0 GIT_CONFIG_VALUE_0
	# The plugin is there when its entry point is; a directory alone may be a clone that stopped partway.
	plugin_dir=$plugins/tmux-voicemux-plugin
	entry=$plugin_dir/voicemux.tmux
	if [ "$method" = direct ]; then
		if [ ! -e "$entry" ]; then
			# git won't clone into a directory that exists, so a partial one is a failure to report.
			[ ! -e "$plugin_dir" ] && mkdir -p "$plugins" && fetch git clone --depth 1 "$clone_url" "$plugin_dir"
			[ -e "$entry" ] || restore_and_exit 4
		fi
	elif [ ! -e "$entry" ]; then
		# install_plugins fails when any plugin in the config fails, so only ours decides.
		fetch "$plugins/tpm/bin/install_plugins"
		[ -e "$entry" ] || restore_and_exit 5
	fi

	if has_tmux; then
		tm source-file "$config" >/dev/null 2>&1 || true
	fi
	printf 'loaded=%s\n' "$(flag is_loaded)"
	if [ -n "$backup" ]; then
		printf 'backup=%s\n' "$(tilde "$backup")"
	else
		printf 'backup=\n'
	fi
}

find_config
find_plugins
case ${1:-} in
detect)
	[ $# -eq 1 ] || exit 2
	detect
	;;
install)
	[ $# -eq 4 ] || exit 2
	install "$2" "$3" "$4"
	;;
*)
	exit 2
	;;
esac
