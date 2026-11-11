#!/usr/bin/env bash
set -euo pipefail

mode=patch
if [[ ${1:-} == --check ]]; then
  mode=check
  shift
fi
state_file=${1:?"usage: $0 [--check] TMUX_RESURRECT_STATE_FILE"}
[[ -f $state_file ]] || { echo "missing tmux-resurrect state: $state_file" >&2; exit 1; }

tmp=$(mktemp "${state_file}.pi.XXXXXX")
panes=$(mktemp "${state_file}.panes.XXXXXX")
trap 'rm -f "$tmp" "$panes"' EXIT

tmux list-panes -a -F $'#{session_name}:#{window_index}.#{pane_index}\t#{@pi_session_id}' > "$panes"

awk -F '\t' -v OFS='\t' -v mode="$mode" '
NR == FNR {
  id = $2
  sub(/^[[:space:]]+/, "", id)
  sub(/[[:space:]]+$/, "", id)
  hyphens = id
  gsub(/[^-]/, "", hyphens)
  if (length(id) == 36 && id ~ /^[[:xdigit:]-]+$/ && length(hyphens) == 4) ids[$1] = id
  next
}
$1 == "pane" {
  key = $2 ":" $3 "." $6
  if (key in ids && ($11 ~ /^:pi([[:space:]]|$)/ || $11 == ":<defunct>")) {
    command = ":pi --session " ids[key]
  } else if ($11 ~ /\/pair-review\/bin\/pair-review\.js([[:space:]]|$)/ || $11 == ":devx pair-review") {
    command = ":devx pair-review"
  } else {
    next
  }

  expected++
  if (mode == "check") {
    if ($11 != command) {
      printf "wrong restore command for %s: %s\n", key, $11 > "/dev/stderr"
      failed = 1
    }
    checked++
  } else {
    $11 = command
  }
}
mode == "patch" { print }
END {
  if (mode == "check" && (failed || checked != expected)) {
    printf "expected %d restored Pi panes, found %d\n", expected, checked > "/dev/stderr"
    exit 1
  }
}
' "$panes" "$state_file" > "$tmp"

if [[ $mode == patch ]]; then
  mv "$tmp" "$state_file"
else
  rm "$tmp"
fi
rm "$panes"
trap - EXIT
