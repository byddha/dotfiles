typeset -g _rex_pickers_dir="${${(%):-%x}:A:h}"

function rex-fzf-popup() { "$_rex_pickers_dir/fzf-popup" "$@" }

zstyle ':fzf-tab:*' fzf-command "$_rex_pickers_dir/fzf-popup"
zstyle ':fzf-tab:*' fzf-bindings 'ctrl-j:down' 'ctrl-k:up' 'ctrl-g:abort' 'ctrl-h:backward-kill-word' 'ctrl-bspace:backward-kill-word'

function _rex_report_popup_rc() {
  local rc=$1 err_file=$2 label=$3
  if (( rc == 0 )); then
    return 0
  fi
  if (( rc != 1 && rc != 130 )); then
    local err_msg=""
    [[ -f $err_file ]] && err_msg=$(<"$err_file")
    zle -M "${err_msg:-$label failed (exit $rc)}"
    zle reset-prompt
    return $rc
  fi
  zle reset-prompt
  return 1
}

function rex-history-widget() {
  emulate -L zsh
  setopt pipefail
  zmodload zsh/parameter || return 2
  (( ${#history} == 0 )) && return 0
  local err_file event rc query=$LBUFFER
  [[ $KEYMAP == vicmd ]] && query=$BUFFER
  err_file=$(mktemp "${XDG_RUNTIME_DIR:-/tmp}/rex-picker-err.XXXXXX") || return 2
  {
    event=$(printf '%s\t%s\0' "${(@kv)history}" | \
      REX_POPUP_LABEL=History "$_rex_pickers_dir/fzf-popup" \
        --read0 --scheme=history --no-multi \
        --ghost='Search history…' --query="$query" \
        --delimiter=$'\t' --with-nth=2.. --accept-nth=1 --no-hscroll \
        --prompt=' 󰋚  ' \
        --bind='tab:accept,ctrl-j:down,ctrl-k:up,ctrl-n:down,ctrl-p:up,ctrl-r:down,ctrl-g:abort,ctrl-z:ignore' \
      2>"$err_file")
    rc=$?
    _rex_report_popup_rc "$rc" "$err_file" "rex-history" || return $(( rc == 1 || rc == 130 ? 0 : rc ))
    if [[ -n $event ]]; then
      BUFFER=${history[$event]}
      CURSOR=${#BUFFER}
      zle -K viins
    fi
    zle reset-prompt
  } always {
    rm -f -- "$err_file"
  }
}

zle -N rex-history-widget
bindkey -M viins '^R' rex-history-widget
bindkey -M vicmd '^R' rex-history-widget
