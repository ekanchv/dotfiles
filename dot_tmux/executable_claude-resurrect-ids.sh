#!/usr/bin/env bash
# tmux-resurrect post-save-layout hook: pin every Claude Code pane to its own
# conversation so a restore resumes each one, instead of `claude --continue`
# resuming the newest conversation in the directory into every pane.
#
# For each running Claude Code (registered in ~/.claude/sessions/<pid>.json with
# its sessionId), walk up its process tree to the tmux pane it runs in and
# rewrite that pane's saved command to `claude <flags> --resume <sessionId>`
# (only replay-safe flags are kept; see the awk below). Panes whose command is
# claude but have no registered session get
# `--continue` (best effort). Any claude launched by path is normalized to
# `claude ...` so ~/.tmux.conf can restore it with the exact (non-~) match
# `"claude->claude *"`.
#
# Wired up in ~/.tmux.conf:
#   set -g @resurrect-hook-post-save-layout '~/.tmux/claude-resurrect-ids.sh'
# resurrect calls it with the path of the save file it just wrote.

file="$1"
[ -f "$file" ] || exit 0
command -v jq >/dev/null || exit 0
t=$'\t'

# pane pid -> "<session>\t<window index>\t<pane index>" (the key in the save file)
declare -A key_of_pane_pid
while IFS="$t" read -r s w p pid; do
	key_of_pane_pid[$pid]="$s$t$w$t$p"
done < <(tmux list-panes -a -F "#{session_name}$t#{window_index}$t#{pane_index}$t#{pane_pid}")

declare -A ppid_of
while read -r pid ppid; do
	ppid_of[$pid]=$ppid
done < <(ps -eo pid=,ppid=)

map="$(mktemp)"
trap 'rm -f "$map"' EXIT

for f in "$HOME"/.claude/sessions/*.json; do
	[ -e "$f" ] || continue
	read -r pid sid < <(jq -r '"\(.pid // "") \(.sessionId // "")"' "$f" 2>/dev/null)
	[ -n "$pid" ] && [ -n "$sid" ] || continue
	[ -n "${ppid_of[$pid]}" ] || continue # not running (stale registry file)
	p=$pid
	for _ in 1 2 3 4 5 6 7 8; do
		if [ -n "${key_of_pane_pid[$p]}" ]; then
			printf '%s\t%s\n' "${key_of_pane_pid[$p]}" "$sid" >>"$map"
			break
		fi
		p="${ppid_of[$p]}"
		if [ -z "$p" ] || [ "$p" -le 1 ]; then break; fi
	done
done

# Save-file pane line fields (tab separated):
#  1 "pane" 2 session 3 window 4 window_active 5 window_flags 6 pane_index
#  7 title 8 dir 9 pane_active 10 pane_command 11 ":<full command>"
tmp="$(mktemp "$file.XXXXXX")"
awk -F"$t" -v OFS="$t" -v mapfile="$map" '
	BEGIN {
		nk = split("--dangerously-skip-permissions --allow-dangerously-skip-permissions --verbose --ide --chrome --no-chrome", kk, " ")
		for (i = 1; i <= nk; i++) keep[kk[i]] = 1
		while ((getline line < mapfile) > 0) {
			split(line, m, "\t")
			sid[m[1] FS m[2] FS m[3]] = m[4]
		}
	}
	$1 == "pane" {
		cmd = substr($11, 2)
		split(cmd, w, " ")
		n = split(w[1], parts, "/")
		if (parts[n] == "claude") {
			# Replay only flags that are safe to repeat: `--flag=value` and
			# known boolean flags. Positional args are an initial prompt (which
			# would be re-sent on every restore), ps drops quoting, and a
			# space-separated flag value cannot be told apart from a prompt, so
			# all other args are dropped. Old resume/continue flags are replaced.
			nw = split(cmd, tok, " ")
			a = ""
			for (i = 2; i <= nw; i++) {
				x = tok[i]
				if (x ~ /^--(resume|session-id)=/) continue
				if (x ~ /^--[A-Za-z][A-Za-z-]*=/ || x in keep) a = a (a == "" ? "" : " ") x
			}
			k = $2 FS $3 FS $6
			resume = (k in sid) ? "--resume " sid[k] : "--continue"
			$11 = ":claude " (a != "" ? a " " : "") resume
		}
	}
	{ print }
' "$file" >"$tmp" && mv "$tmp" "$file" || rm -f "$tmp"
