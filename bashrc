# Interactive shell setup for the snitcher container. Read by ~/.bashrc on interactive bash.
# Nix env (if any) is sourced by the launcher before this shell starts.
[ -z "$PS1" ] && return

if [ -r /usr/share/bash-completion/bash_completion ]; then
  . /usr/share/bash-completion/bash_completion
fi

export HISTSIZE=10000 HISTFILESIZE=20000 HISTCONTROL=ignoreboth
shopt -s histappend checkwinsize

alias ls='ls --color=auto'
alias ll='ls -lah --color=auto'
alias grep='grep --color=auto'

PS1='\[\e[1;36m\]snitcher\[\e[0m\]:\[\e[1;34m\]\w\[\e[0m\]\$ '
