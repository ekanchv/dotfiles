#!/usr/bin/env bash
# Auto-restore the last tmux-resurrect save when a fresh tmux server starts,
# and make sure tmux-continuum's autosave hook is active.
#
# Replaces `@continuum-restore 'on'`. Continuum guards both its restore and its
# autosave with an "is another tmux server running?" check that counts every
# process whose command starts with `tmux` -- including the short-lived
# `tmux show-option ...` calls plugins make while the config loads. On a cold
# start that check can misfire, so continuum silently skips the restore (and
# sometimes never installs the autosave hook). Five minutes later the autosave
# then overwrites `last` with the empty new layout.
#
# Run from ~/.tmux.conf (after tpm) with: run-shell -b '~/.tmux/autorestore.sh'
# Log: ~/.local/share/tmux/autorestore.log. Create ~/tmux_no_auto_restore to disable.

LOG="${XDG_DATA_HOME:-$HOME/.local/share}/tmux/autorestore.log"
mkdir -p "$(dirname "$LOG")"
log() { echo "$(date '+%F %T') [server $(tmux display -p '#{pid}')] $*" >>"$LOG"; }

opt() { tmux show-option -gqv "$1"; }

# --- 1. Autosave: install continuum's save hook if continuum skipped it -------
save_script="$HOME/.tmux/plugins/tmux-continuum/scripts/continuum_save.sh"
status_right="$(opt status-right)"
if [ -x "$save_script" ] && [[ "$status_right" != *continuum_save.sh* ]]; then
	# Postpone the first save by one interval (what continuum does) so it can't
	# clobber `last` before the restore below has run.
	[ -z "$(opt @continuum-save-last-timestamp)" ] &&
		tmux set-option -gq @continuum-save-last-timestamp "$(date +%s)"
	tmux set-option -gq status-right "#($save_script)$status_right"
	log "continuum autosave hook was missing from status-right; added it"
fi

# --- 2. Restore, only on a freshly started server -----------------------------
start_time="$(tmux display -p '#{start_time}')"
if [ $(($(date +%s) - start_time)) -gt 20 ]; then
	exit 0 # config re-sourced on a running server: nothing to restore
fi
if [ -e "$HOME/tmux_no_auto_restore" ]; then
	log "skip restore: ~/tmux_no_auto_restore exists"
	exit 0
fi

sleep 1 # let the first client attach and the rest of the config finish

panes="$(tmux list-panes -a | wc -l)"
if [ "$panes" -gt 1 ]; then
	log "skip restore: server already has $panes panes"
	exit 0
fi

resurrect_dir="$(opt @resurrect-dir)"
resurrect_dir="${resurrect_dir:-${XDG_DATA_HOME:-$HOME/.local/share}/tmux/resurrect}"
resurrect_dir="${resurrect_dir/#\~/$HOME}"
if [ ! -e "$resurrect_dir/last" ]; then
	log "skip restore: no save found at $resurrect_dir/last"
	exit 0
fi

restore_script="$(opt @resurrect-restore-script-path)"
restore_script="${restore_script:-$HOME/.tmux/plugins/tmux-resurrect/scripts/restore.sh}"
log "restoring $(readlink "$resurrect_dir/last")"
if "$restore_script"; then
	log "restore finished"
else
	log "restore FAILED (exit $?)"
fi
