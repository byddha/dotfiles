# Initialization code that may require console input (password prompts, [y/n]
# confirmations, etc.) must go above this block; everything else may go below.
if [[ -r "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh" ]]; then
  source "${XDG_CACHE_HOME:-$HOME/.cache}/p10k-instant-prompt-${(%):-%n}.zsh"
fi

# Environment variables
typeset -U PATH path
[[ -n $SSH_CONNECTION ]] && export EDITOR='vim' || export EDITOR='nvim'
export SYSTEMD_EDITOR=vim
export ROCM_PATH=/opt/rocm
export HIP_VISIBLE_DEVICES=0
export BUN_INSTALL="$HOME/.bun"
. "$HOME/.local/bin/env"
path=("$BUN_INSTALL/bin" $path "$HOME/dotfiles/scripts")

# Plugin manager
ZINIT_HOME="${XDG_DATA_HOME:-${HOME}/.local/share}/zinit/zinit.git"
[ ! -d $ZINIT_HOME ] && mkdir -p "$(dirname $ZINIT_HOME)"
[ ! -d $ZINIT_HOME/.git ] && git clone https://github.com/zdharma-continuum/zinit.git "$ZINIT_HOME"
source "${ZINIT_HOME}/zinit.zsh"

# Powerlevel10k theme
zinit ice depth=1; zinit light romkatv/powerlevel10k
[[ ! -f ~/.p10k.zsh ]] || source ~/.p10k.zsh

# Vi mode (native, no visual mode)
bindkey -v
export KEYTIMEOUT=1

# Completions + fzf-tab (fzf-tab after compinit, before widget-wrapping plugins)
zinit light zsh-users/zsh-completions
autoload -Uz compinit && compinit
zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}'
zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"
zstyle ':completion:*' menu no
zinit light Aloxaf/fzf-tab

# Autosuggestions (ignore vi operators so cs/ds/ys work with KEYTIMEOUT=1)
zinit light zsh-users/zsh-autosuggestions
typeset -U ZSH_AUTOSUGGEST_IGNORE_WIDGETS
ZSH_AUTOSUGGEST_IGNORE_WIDGETS+=(vi-change vi-delete vi-yank)

# Vi text objects, surround, editing bindings & cursor shape
autoload -Uz add-zle-hook-widget select-quoted select-bracketed surround edit-command-line
zle -N select-quoted
zle -N select-bracketed
zle -N delete-surround surround
zle -N add-surround surround
zle -N change-surround surround
zle -N edit-command-line

() {
  local c
  for c in {a,i}{\',\",\`}; do bindkey -M viopp $c select-quoted; done
  for c in {a,i}${(s..)^:-'()[]{}<>bB'}; do bindkey -M viopp $c select-bracketed; done
}
bindkey -M vicmd cs change-surround
bindkey -M vicmd ds delete-surround
bindkey -M vicmd ys add-surround
bindkey -M vicmd -r v V

bindkey -M viins '^?' backward-delete-char
bindkey -M viins '^H' backward-kill-word
bindkey -M viins '^W' backward-kill-word
bindkey -M viins '^U' backward-kill-line
bindkey -M viins '^A' beginning-of-line
bindkey -M viins '^E' end-of-line
bindkey -M viins '^K' kill-line
bindkey -M viins '^P' up-line-or-history
bindkey -M viins '^N' down-line-or-history
bindkey -M viins '^[[3~' delete-char
bindkey -M vicmd '^[[3~' delete-char
bindkey -M viins '^[[H' beginning-of-line
bindkey -M vicmd '^[[H' beginning-of-line
bindkey -M viins '^[[F' end-of-line
bindkey -M vicmd '^[[F' end-of-line
bindkey -M vicmd 'u' undo
bindkey -M viins '^X^E' edit-command-line
bindkey -M vicmd '^X^E' edit-command-line

typeset -g _vi_cursor_state=""
function _vi_cursor_shape() {
  local seq
  if [[ $KEYMAP == vicmd ]]; then
    seq='\e[2 q'
  elif [[ $ZLE_STATE == *overwrite* ]]; then
    seq='\e[4 q'
  else
    seq='\e[6 q'
  fi
  [[ $seq == $_vi_cursor_state ]] && return
  _vi_cursor_state=$seq
  print -n -- "$seq"
}
function _vi_cursor_reset() {
  _vi_cursor_state=""
  print -n '\e[0 q'
}
add-zle-hook-widget zle-keymap-select _vi_cursor_shape
add-zle-hook-widget zle-line-init _vi_cursor_shape
add-zle-hook-widget zle-line-pre-redraw _vi_cursor_shape
add-zle-hook-widget zle-line-finish _vi_cursor_reset

# Aliases & functions
alias ls='eza --color=always --group-directories-first --icons=auto'
alias lst='eza --color=always --group-directories-first --icons=auto --tree'
alias lst2='eza --color=always --group-directories-first --icons=auto --tree --level=2'
alias lg='lazygit'
function y() {
  local tmp="$(mktemp -t "yazi-cwd.XXXXXX")" cwd
  yazi "$@" --cwd-file="$tmp"
  if cwd="$(command cat -- "$tmp")" && [ -n "$cwd" ] && [ "$cwd" != "$PWD" ]; then
    builtin cd -- "$cwd"
  fi
  rm -f -- "$tmp"
}
function mpvhdr() {
  ENABLE_HDR_WSI=1 mpv --vo=gpu-next --target-colorspace-hint --gpu-api=vulkan --gpu-context=waylandvk "$@"
}
function ludusavi() {
  flatpak run --command=ludusavi com.github.mtkennerly.ludusavi "$@"
}

# Integrations
eval "$(zoxide init zsh)"
if [[ -n $REX_BLOCK ]]; then
  source "$HOME/.config/rex/pickers/pickers.zsh"
else
  eval "$(fzf --zsh)"
fi
[ -s "$BUN_INSTALL/_bun" ] && source "$BUN_INSTALL/_bun"

# History
HISTFILE=~/.zsh_history
HISTSIZE=20000
SAVEHIST=10000
setopt share_history
setopt hist_ignore_space
setopt hist_ignore_all_dups
setopt hist_save_no_dups
setopt hist_find_no_dups

zinit cdreplay -q

# Must be loaded last so all widgets are highlighted
zinit light zsh-users/zsh-syntax-highlighting
