#!/bin/zsh
# fzf list of every kitty window; Enter focuses the chosen one.
# Usage: window_picker.sh <source-window-id> [--list | --check]
#   --list   print the window list and exit
#   --check  print the resolved paths of fzf, jq and kitten and exit (testing)
set -eu

die() {
  print -r -- "window_picker: $*" >&2
  print -n 'press any key'
  read -k1
  exit 1
}

if ! (( $+commands[fzf] )); then
  mise=${commands[mise]:-}
  for m in /opt/homebrew/bin/mise ~/.local/bin/mise; do
    [[ -n $mise ]] && break
    [[ -x $m ]] && mise=$m
  done
  [[ -n $mise ]] && eval "$(cd ~ && $mise env -s zsh)"
fi

if [[ ${*[(r)--check]:-} == --check ]]; then
  whence -p fzf jq kitten
  exit 0
fi

(( $+commands[fzf] )) || die "fzf not found on PATH"
(( $+commands[jq] )) || die "jq not found on PATH"

src=${1:-0}
[[ $src == --* ]] && src=0

ls_json=$(kitten @ ls) || die "kitten @ ls failed"
lines=$(print -r -- "$ls_json" | jq -r --arg home "$HOME" --argjson src "${src:-0}" '
  .[] | .tabs[] | .title as $tt | .windows[]
  | select(.is_self != true)
  | "\(.id)\t\(if .id == $src then "*" else " " end) \($tt) │ \(.title) │ \(.cwd | if startswith($home) then "~" + .[($home | length):] else . end)"') || die "jq failed on kitten @ ls output"

if [[ ${*[(r)--list]:-} == --list ]]; then
  print -r -- "$lines"
  exit 0
fi

[[ -n $lines ]] || exit 0
rc=0
sel=$(print -r -- "$lines" | fzf --delimiter '\t' --with-nth 2.. --prompt 'window> ' --layout reverse --no-multi) || rc=$?
case $rc in
  0) ;;
  1|130) exit 0 ;;
  *) die "fzf failed with exit code $rc" ;;
esac
[[ -n $sel ]] || exit 0
kitten @ focus-window --match "id:${sel%%$'\t'*}"
