#!/bin/bash
# GitHub-style line comments on tmux scrollback (copy-mode-vi). One store per pane.
#   comment <client> <pane>           copy-mode c: comment box under the line/selection
#   prompt <pane> <start> <end>       runs inside that box
#   review <client> <pane>            copy-mode a / prefix a: scrollback + comments in nvim
#   send <pane>                       copy-mode C / prefix A: paste into the pane + clipboard
set -u
dir="$HOME/.cache/tmux-annotate"
sel="$dir/selection"
mkdir -p "$dir"

store() { echo "$dir/${1#%}.md"; }
count() { c=$(grep -c '^@@ ' "$(store "$1")" 2>/dev/null); echo "${c:-0}"; }

case "${1:-}" in
comment)
	client=$2 pane=$3
	read -r cy ph pw hist scroll has_sel sy ey < <(tmux display -p -t "$pane" \
		'#{copy_cursor_y} #{pane_height} #{pane_width} #{history_size} #{scroll_position} #{selection_present} #{selection_start_y} #{selection_end_y}')
	# Selection rows are absolute history lines; capture-pane rows are relative to the live screen.
	top=$((hist - scroll))
	s=$((top + cy)) e=$s
	if [ "$has_sel" = 1 ]; then
		s=$((sy < ey ? sy : ey)) e=$((sy < ey ? ey : sy))
	fi
	tmux capture-pane -p -t "$pane" -S $((s - hist)) -E $((e - hist)) | awk '{ sub(/[ \t]+$/, ""); print }' >"$sel"

	n=$(awk 'END { print NR }' "$sel")
	h=$(((n < 3 ? n : 3) + 3 + (n > 3)))
	# -y is the popup's bottom edge; popup_pane_top already includes +h.
	off=$((e - top + 1))
	[ $((off + h)) -le "$ph" ] || off=$((s - top - h))
	if [ "$off" -ge 0 ]; then ypos="#{e|+:#{popup_pane_top},$off}"; else ypos="#{e|-:#{popup_pane_top},$((-off))}"; fi

	tmux display-popup -c "$client" -t "$pane" -E -w "$pw" -h "$h" \
		-x '#{popup_pane_left}' -y "$ypos" -T " comment · $(count "$pane") pending " "'$0' prompt '$pane' $s $e"
	tmux send -t "$pane" -X clear-selection
	;;
prompt)
	pane=$2 s=$3 e=$4
	n=$(awk 'END { print NR }' "$sel")
	w=$(($(tput cols) - 4))
	# BSD cut counts UTF-8 characters; GNU cut (Homebrew coreutils) counts bytes.
	head -n 3 "$sel" | /usr/bin/cut -c "1-$w" | sed $'s/^/\033[2m│ /; s/$/\033[0m/'
	[ "$n" -le 3 ] || printf '\033[2m│ … +%d more lines\033[0m\n' $((n - 3))
	IFS= read -r -e -p "› " text || exit 0
	[ -n "$text" ] || exit 0
	{
		echo "@@ $s $e"
		sed 's/^/> /; s/^> $/>/' "$sel"
		printf '\n%s\n\n' "$text"
	} >>"$(store "$pane")"
	;;
review)
	client=$2 pane=$3
	read -r ph pw hist scroll cy < <(tmux display -p -t "$pane" \
		'#{pane_height} #{pane_width} #{history_size} #{?pane_in_mode,#{scroll_position},0} #{?pane_in_mode,#{copy_cursor_y},#{cursor_y}}')
	snap="$dir/snapshot-${pane#%}.txt"
	tmux capture-pane -p -t "$pane" -S - -E - >"$snap"
	# One row short: tmux 3.4 pushes a popup up when it touches the last row and the status bar is at the top.
	tmux display-popup -B -E -c "$client" -t "$pane" -w "$pw" -h $((ph - 1)) -x '#{popup_pane_left}' -y '#{popup_pane_top}' \
		-e ANNOTATE_STORE="$(store "$pane")" -e ANNOTATE_SCRIPT="$0" -e ANNOTATE_PANE="$pane" \
		-e ANNOTATE_TOP=$((hist - scroll)) -e ANNOTATE_CURSOR=$((hist - scroll + cy)) \
		"nvim -c 'luafile ${0%.sh}.lua' '$snap'"
	rm -f "$snap"
	;;
send)
	pane=$2 file=$(store "$2")
	if [ ! -s "$file" ]; then
		tmux display -t "$pane" "annotate: no pending comments"
		exit 0
	fi
	c=$(count "$pane")
	out=$(printf 'Comments on your previous response:\n\n'; sed '/^@@ /d' "$file")
	printf '%s' "$out" | pbcopy
	printf '%s' "$out" | tmux load-buffer -b annotate -
	tmux send -t "$pane" -X cancel 2>/dev/null
	tmux paste-buffer -p -d -b annotate -t "$pane"
	rm -f "$file"
	tmux display -t "$pane" "annotate: sent $c comment(s), also copied to clipboard"
	;;
*)
	echo "usage: $0 comment|prompt|review|send ..." >&2
	exit 1
	;;
esac
