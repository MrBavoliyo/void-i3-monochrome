# ---- Berserk Monochrome zsh ----
export EDITOR=nvim
export BROWSER=librewolf

ZSH_THEME=""

autoload -Uz compinit && compinit 2>/dev/null || autoload -Uz compinit && compinit -u

# Prompt: minimal monochrome
PROMPT='%F{white}[%F{grey}%n@%m%F{white}]%F{grey}:%F{white}%~%F{grey}$%F{white} '
RPROMPT='%F{grey}[%D{%H:%M}]%F{white}'

alias ls='ls --color=auto'
alias ll='ls -lah'
alias cat='bat'
alias grep='grep --color=auto'
alias neofetch='fastfetch'

alias zreload='exec zsh'
alias nv='nvim'

# Keybinds
bindkey -e
