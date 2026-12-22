if [[ -z $SSH_CONNECTION ]]; then
  export EDITOR="${0:A:h}/rex-nvim-code"
  export VISUAL=$EDITOR
fi

source "${0:A:h}/pickers/pickers.zsh"
