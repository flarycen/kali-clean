# kali-clean — zsh
# Prompt: the current folder and a dot, then your command, highlighted as you type.
# No framework required.

# ------------------------------------------------------------------ PATH / env
export PIPX_HOME="${PIPX_HOME:-$HOME/.local/share/pipx}"
export PIPX_BIN_DIR="${PIPX_BIN_DIR:-$HOME/.local/bin}"

typeset -U path PATH
path=(
    "$HOME/.local/bin"
    "$HOME/.local/share/kali-clean/bin"
    "$HOME/go/bin"
    "$HOME/.cargo/bin"
    /usr/local/sbin /usr/local/bin /usr/sbin /usr/bin /sbin /bin
    $path
)
export PATH

export EDITOR="${EDITOR:-$(command -v nvim 2>/dev/null || command -v vim 2>/dev/null || printf vi)}"
export VISUAL="$EDITOR"
export BROWSER="${BROWSER:-firefox-esr}"
export TERMINAL="${TERMINAL:-alacritty}"
export PAGER="${PAGER:-less}"
export LESS='-R -F -X -i'
# Readable, monochrome man pages.
export GROFF_NO_SGR=1
export LESS_TERMCAP_md=$'\e[1;97m' LESS_TERMCAP_me=$'\e[0m'
export LESS_TERMCAP_us=$'\e[4;37m' LESS_TERMCAP_ue=$'\e[0m'
export LESS_TERMCAP_so=$'\e[30;47m' LESS_TERMCAP_se=$'\e[0m'
export LESS_TERMCAP_mb=$'\e[1;31m'

# Docker-compatible clients (bloodhound-cli etc.) can use a rootless Podman socket.
if [[ -z "${DOCKER_HOST:-}" && -n "${XDG_RUNTIME_DIR:-}" && -S "$XDG_RUNTIME_DIR/podman/podman.sock" ]]; then
    export DOCKER_HOST="unix://$XDG_RUNTIME_DIR/podman/podman.sock"
fi

# hashcat in a VM cracks on the CPU. PoCL needs nothing; Mesa's rusticl (what the
# installer falls back to when Kali has no PoCL) shows its CPU device only when asked.
if [[ -z "${RUSTICL_ENABLE:-}" && -e /etc/OpenCL/vendors/rusticl.icd && ! -e /etc/OpenCL/vendors/pocl.icd ]]; then
    export RUSTICL_ENABLE=llvmpipe
fi

[[ -o interactive ]] || return 0

# ------------------------------------------------------------------ history
zmodload zsh/datetime 2>/dev/null
HISTFILE="$HOME/.zsh_history"
HISTSIZE=100000
SAVEHIST=100000
setopt EXTENDED_HISTORY SHARE_HISTORY HIST_IGNORE_DUPS HIST_IGNORE_SPACE
setopt HIST_REDUCE_BLANKS HIST_VERIFY HIST_EXPIRE_DUPS_FIRST

# ------------------------------------------------------------------ options
setopt AUTO_CD AUTO_PUSHD PUSHD_IGNORE_DUPS PUSHD_SILENT INTERACTIVE_COMMENTS
setopt PROMPT_SUBST NO_BEEP
# URLs and arguments often contain ? [ ] *; never abort on an unmatched glob.
unsetopt NOMATCH
WORDCHARS=${WORDCHARS//\/}

# ------------------------------------------------------------------ completion
_kc_cache="${XDG_CACHE_HOME:-$HOME/.cache}/zsh"
[[ -d "$_kc_cache" ]] || mkdir -p -- "$_kc_cache"
(( $+commands[dircolors] )) && eval "$(dircolors -b)"
autoload -Uz compinit
compinit -i -d "$_kc_cache/zcompdump-$ZSH_VERSION"
zstyle ':completion:*' menu select
zstyle ':completion:*' matcher-list 'm:{a-zA-Z}={A-Za-z}' 'r:|[._-]=* r:|=*'
zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"
zstyle ':completion:*' group-name ''
zstyle ':completion:*:descriptions' format '%F{8}-- %d --%f'
zstyle ':completion:*' use-cache on
zstyle ':completion:*' cache-path "$_kc_cache/completion"

# ------------------------------------------------------------------ keys
bindkey -e
autoload -Uz up-line-or-beginning-search down-line-or-beginning-search
zle -N up-line-or-beginning-search
zle -N down-line-or-beginning-search
bindkey '^[[A' up-line-or-beginning-search
bindkey '^[OA' up-line-or-beginning-search
bindkey '^[[B' down-line-or-beginning-search
bindkey '^[OB' down-line-or-beginning-search
bindkey '^[[1;5C' forward-word
bindkey '^[[1;5D' backward-word
bindkey '^[[H' beginning-of-line
bindkey '^[OH' beginning-of-line
bindkey '^[[1~' beginning-of-line
bindkey '^[[F' end-of-line
bindkey '^[OF' end-of-line
bindkey '^[[4~' end-of-line
bindkey '^[[3~' delete-char
bindkey '^[[3;5~' kill-word
bindkey '^H' backward-kill-word
bindkey '^[[Z' reverse-menu-complete

# Esc Esc: toggle "sudo " at the start of the line (or of the last command).
_kc_sudo_toggle() {
    [[ -z $BUFFER ]] && BUFFER="$(fc -ln -1)"
    if [[ $BUFFER == sudo\ * ]]; then
        BUFFER="${BUFFER#sudo }"
    else
        BUFFER="sudo $BUFFER"
    fi
    CURSOR=${#BUFFER}
}
zle -N _kc_sudo_toggle
bindkey '\e\e' _kc_sudo_toggle

# ------------------------------------------------------------------ plugins
export FZF_DEFAULT_OPTS="--height=40% --layout=reverse \
--color=bg:#060606,bg+:#1f1f1f,fg:#a1a1aa,fg+:#ffffff,hl:#ffffff,hl+:#ffffff \
--color=info:#71717a,prompt:#ffffff,pointer:#ffffff,marker:#ffffff,spinner:#71717a,header:#71717a,border:#1f1f1f"
if (( $+commands[fzf] )); then
    if fzf --zsh >/dev/null 2>&1; then
        source <(fzf --zsh)
    else
        [[ -r /usr/share/doc/fzf/examples/key-bindings.zsh ]] && source /usr/share/doc/fzf/examples/key-bindings.zsh
        [[ -r /usr/share/doc/fzf/examples/completion.zsh ]] && source /usr/share/doc/fzf/examples/completion.zsh
    fi
fi

(( $+commands[zoxide] )) && eval "$(zoxide init zsh)"

# Typed text is white and bold. A command that exists, and a file or folder that
# exists, is underlined: no underline means a typo. Pasted text is not marked.
zle_highlight=(default:bold paste:none region:standout isearch:underline special:standout suffix:bold)

# The underlining comes from zsh-syntax-highlighting, without its colours. Loaded after
# every widget above so it sees them all; autosuggestions come last, as on Kali.
if [[ -r /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh ]]; then
    source /usr/share/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh
    ZSH_HIGHLIGHT_HIGHLIGHTERS=(main)
    typeset -gA ZSH_HIGHLIGHT_STYLES
    for _kc_style in default unknown-token reserved-word suffix-alias global-alias \
            commandseparator path_prefix globbing history-expansion command-substitution \
            command-substitution-delimiter process-substitution process-substitution-delimiter \
            back-quoted-argument back-quoted-argument-delimiter single-hyphen-option \
            double-hyphen-option single-quoted-argument double-quoted-argument \
            dollar-quoted-argument rc-quote dollar-double-quoted-argument \
            back-double-quoted-argument back-dollar-quoted-argument assign redirection \
            named-fd numeric-fd arithmetic-expansion; do
        ZSH_HIGHLIGHT_STYLES[$_kc_style]=bold
    done
    for _kc_style in command hashed-command builtin function alias precommand arg0 \
            autodirectory path; do
        ZSH_HIGHLIGHT_STYLES[$_kc_style]=bold,underline
    done
    ZSH_HIGHLIGHT_STYLES[comment]=fg=8
    unset _kc_style
fi

if [[ -r /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh ]]; then
    source /usr/share/zsh-autosuggestions/zsh-autosuggestions.zsh
    ZSH_AUTOSUGGEST_HIGHLIGHT_STYLE='fg=8'
fi

# ------------------------------------------------------------------ prompt
# recon ● sudo nmap 10.0.20.10 -p- -sVC
# Just the folder you are in and a dot; the dot turns red when the last command failed.
_kc_prompt_precmd() {
    local ec=$? dot='%F{15}●%f'
    (( ec )) && dot='%F{9}●%f'
    PROMPT="%B%F{15}%1~%f%b %(!.%F{9}#%f.${dot}) "
    RPROMPT=''
}

autoload -Uz add-zsh-hook

# ------------------------------------------------------------------ Mod+Enter cwd
# i3's Mod+Enter reads this per-window cache to open a terminal in the same dir.
_KC_CWD_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/kali-clean/cwd"
[[ -d "$_KC_CWD_DIR" ]] || mkdir -p -- "$_KC_CWD_DIR"
_kc_track_terminal_cwd() {
    [[ -n "${DISPLAY:-}" ]] && (( $+commands[xdotool] )) || return 0
    local wid
    wid="$(xdotool getactivewindow 2>/dev/null)" || return 0
    [[ $wid == <-> ]] || return 0
    ln -sfn -- "$PWD" "$_KC_CWD_DIR/$wid" 2>/dev/null
    return 0
}
add-zsh-hook chpwd _kc_track_terminal_cwd
add-zsh-hook precmd _kc_track_terminal_cwd

# ------------------------------------------------------------------ clear reverse history
# `clear reverse history` wipes the history Ctrl+R searches (the arrow keys and fzf use
# it too): the history file, this shell, and every other open shell at its next
# prompt. Plain `clear` still clears the screen.
_KC_HIST_MARK="${XDG_CACHE_HOME:-$HOME/.cache}/kali-clean/history-cleared"
_kc_hist_token=''
[[ -r $_KC_HIST_MARK ]] && _kc_hist_token="$(<$_KC_HIST_MARK)"

_kc_forget_history() {
    local size=$HISTSIZE
    HISTSIZE=0          # empties the list this shell holds in memory
    HISTSIZE=$size
}

# Another shell cleared the history since this one last looked: forget it here too.
_kc_hist_sync() {
    local token=''
    [[ -r $_KC_HIST_MARK ]] && token="$(<$_KC_HIST_MARK)"
    [[ $token == "$_kc_hist_token" ]] && return 0
    _kc_hist_token=$token
    _kc_forget_history
}
add-zsh-hook precmd _kc_hist_sync

clear() {
    if [[ $# -eq 2 && $1 == reverse && $2 == history ]]; then
        [[ -n $HISTFILE ]] && : >| "$HISTFILE"
        _kc_forget_history
        mkdir -p -- "${_KC_HIST_MARK:h}"
        _kc_hist_token="$EPOCHSECONDS.$$.$RANDOM"
        print -r -- "$_kc_hist_token" >| "$_KC_HIST_MARK"
        print -r -- 'history cleared: Ctrl+R, the arrow keys and every open shell start empty'
        return 0
    fi
    command clear "$@"
}

# ------------------------------------------------------------------ persistent vars
# `export ip=10.0.20.10` is shared with every zsh/tmux shell until unset.
# Helpers: persistedenv, persistenv NAME [VALUE], unpersistenv NAME.
[[ -r "$HOME/.config/kali-clean/env-sync.zsh" ]] && source "$HOME/.config/kali-clean/env-sync.zsh"

# ------------------------------------------------------------------ aliases
alias ls='ls --color=auto --group-directories-first'
alias ll='ls -lah'
alias la='ls -A'
alias l='ls -CF'
alias grep='grep --color=auto'
alias diff='diff --color=auto'
alias ip='ip --color=auto'
alias ports='ss -tulpn'
alias py='python3'
alias venv='python3 -m venv .venv && source .venv/bin/activate'
(( $+commands[batcat] && ! $+commands[bat] )) && alias bat='batcat'
(( $+commands[fdfind] && ! $+commands[fd] )) && alias fd='fdfind'
(( $+commands[eza] )) && alias lt='eza --tree --level=2 --group-directories-first'

# ------------------------------------------------------------------ helpers
_kc_info() { python3 "$HOME/.config/kali-clean/kcinfo.py" "$@" }

vpnip()   { _kc_info vpn }
copyvpn() { _kc_info copy vpn && print -r -- "copied $(_kc_info vpn)" }

# target [IP]  set or show the target ($ip), shared with every shell and the bars.
target() {
    if (( $# )); then
        export ip="$1"
        print -r -- "ip=$ip"
    else
        print -r -- "${ip:-no target set (target 10.0.20.10)}"
    fi
}

# hashcat takes the hashes first, then the wordlist. Swapped, it reads rockyou.txt as
# 14 million broken hashes, so stop and print the fixed command instead.
# `command hashcat ...` runs it exactly as typed.
hashcat() {
    # hashcat 8.0.0's options that take a value (-m 5600, --session NAME, ...)
    local -a valued=(attack-mode backend-devices backend-devices-virtmulti backend-devices-virthost
        backend-vector-width bypass-delay bypass-threshold benchmark-max benchmark-min bitmap-max
        bitmap-min bridge-parameter{1..4} cache-path cpu-affinity custom-charset{1..8} debug-file
        debug-mode encoding-from encoding-to generate-rules generate-rules-func-max
        generate-rules-func-min generate-rules-func-sel generate-rules-seed hwmon-temp-abort
        hash-recipe hash-type hook-threads increment-max increment-min induction-dir kernel-accel
        kernel-loops kernel-threads limit lookup markov-hcstat2 markov-threshold
        metal-compiler-runtime opencl-device-types outfile outfile-check-dir outfile-check-timer
        outfile-format potfile-path remove-timer restore-file-path rule-left rule-right rules-file
        runtime separator seperator session skip spin-damp status-timer stdin-count
        stdin-timeout-abort workload-profile brain-client-features brain-server-timer brain-host
        brain-port brain-password brain-session brain-session-whitelist encrypt-with-pubkey)
    local -i i value=0 ended=0 first=0 second=0
    local arg opt
    # Find the first two arguments that are not options or option values.
    for (( i = 1; i <= $#; i++ )); do
        arg=$argv[i]
        if (( value )); then value=0; continue; fi
        if (( ! ended )) && [[ $arg == -?* ]]; then
            case $arg in
                --) ended=1 ;;
                --*=*) ;;
                --*) (( ${valued[(Ie)${arg#--}]} )) && value=1 ;;
                *)  opt=${arg#-}    # -m 5600, -m5600, -Ow 3, -Ow3
                    while [[ -n $opt ]]; do
                        if [[ $opt[1] == [1-8DRTYadgjklmnoprstuw] ]]; then
                            [[ -n $opt[2,-1] ]] || value=1
                            break
                        fi
                        opt=$opt[2,-1]
                    done ;;
            esac
            continue
        fi
        if (( ! first )); then first=i; else second=i; break; fi
    done
    # --stdout has no hashes: there the wordlist does come first.
    if (( first && ! ${argv[(Ie)--stdout]} )) && [[ -f $argv[first] &&
            ${argv[first]:A} == (*/wordlists/*|*/seclists/*|*/SecLists/*|*rockyou*) ]]; then
        print -u2 -r -- "hashcat: $argv[first] is a wordlist, but the hashes come first. Did you mean:"
        if (( second )); then
            local -a fixed=("$@")
            fixed[first]=$argv[second] fixed[second]=$argv[first]
            print -u2 -r -- "  hashcat ${(j: :)${(q-)fixed[@]}}"
        else
            print -u2 -r -- '  hashcat -m MODE HASHFILE WORDLIST'
        fi
        print -u2 -r -- '(command hashcat ... runs it exactly as typed)'
        return 2
    fi
    command hashcat "$@"
}

# sudo: also find kali-clean's ~/.local/bin commands (sudo ntlmrelayx.py, sudo smbserver.py).
sudo() {
    local resolved
    # sudo nmap ... gets nmap's colours too (see "coloured output").
    if [[ ${1-} == nmap ]] && (( $+functions[nmap] )); then
        _kc_paint "$_KC_PAINT/nmap" command sudo stdbuf -oL nmap "${@:2}"
        return
    fi
    if (( $# )) && [[ $1 != -* ]]; then
        resolved="$(whence -p -- "$1" 2>/dev/null)"
        if [[ -n $resolved && $resolved == "$HOME"/* ]]; then
            command sudo -- "$resolved" "${@:2}"
            return
        fi
    fi
    command sudo "$@"
}

# ------------------------------------------------------------------ coloured output
# nmap, dig and Impacket's one-shot tools get colour on the parts that matter: hosts,
# open/filtered/closed ports, findings, hashes, cleartext passwords, [+] [-] [*]. The
# rules are in ~/.config/kali-clean/paint. Only when the output goes to the terminal:
# piped or redirected output is untouched, the exit code is the tool's own, and
# interactive tools (psexec, wmiexec, smbclient, mssqlclient, ntlmrelayx) are never
# wrapped. `command nmap ...` runs a tool without the colours.
_KC_PAINT="$HOME/.config/kali-clean/paint"
_kc_paint() {   # _kc_paint RULES COMMAND [ARGS...]
    local rules=$1
    shift
    if [[ ! -t 1 || ! -r $rules ]] || (( ! $+commands[grcat] )); then
        "$@"
        return
    fi
    # The colouriser ignores Ctrl+C, so the tool decides how to stop and nothing is lost.
    PYTHONUNBUFFERED=1 "$@" | ( trap '' INT; PYTHONIOENCODING=utf-8:surrogateescape exec grcat "$rules" )
    return $pipestatus[1]
}
if (( $+commands[grcat] )); then
    (( $+commands[nmap] )) && nmap() { _kc_paint "$_KC_PAINT/nmap" command stdbuf -oL nmap "$@" }
    (( $+commands[dig] )) && dig() { _kc_paint "$_KC_PAINT/dig" command dig "$@" }
    () {
        local tool name
        for tool in GetUserSPNs GetNPUsers secretsdump lookupsid getTGT getST findDelegation \
                    GetADUsers GetADComputers dacledit owneredit rbcd addcomputer changepasswd \
                    ticketer samrdump; do
            for name in $tool $tool.py ${tool:l} impacket-$tool; do
                (( $+commands[$name] )) || continue
                functions[$name]="_kc_paint \"\$_KC_PAINT/impacket\" command $name \"\$@\""
            done
        done
    }
fi

# serve [DIR] [PORT]  HTTP server + ready-to-paste download commands for the VPN IP.
serve() {
    local dir="${1:-.}" port="${2:-8000}" host f n=0
    [[ -d $dir ]] || { print -u2 "serve: not a directory: $dir"; return 1; }
    host="$(_kc_info vpn)"; host="${host:-127.0.0.1}"
    print -P "%F{8}serving%f %B$dir%b %F{8}on%f %Bhttp://$host:$port/%b"
    for f in "$dir"/*(N.); do
        (( n++ < 12 )) || break
        f="${f:t}"
        print -r -- "  wget http://$host:$port/$f"
        print -r -- "  iwr http://$host:$port/$f -OutFile $f"
    done
    (cd -- "$dir" && python3 -m http.server "$port")
}

# addhost IP NAME...  append to /etc/hosts (asks for sudo), skips duplicates.
addhost() {
    (( $# >= 2 )) || { print -u2 'usage: addhost 10.0.20.10 dc01.corp.local corp.local'; return 2; }
    local line="$*"
    if grep -qxF -- "$line" /etc/hosts; then
        print -r -- "already present: $line"
    else
        print -r -- "$line" | command sudo tee -a /etc/hosts >/dev/null && print -r -- "added: $line"
    fi
}

mkcd() { mkdir -p -- "$1" && cd -- "$1" }

extract() {
    local f
    for f in "$@"; do
        [[ -f $f ]] || { print -u2 "extract: no such file: $f"; continue; }
        case ${f:l} in
            *.tar.gz|*.tgz)   tar -xzf "$f" ;;
            *.tar.bz2|*.tbz2) tar -xjf "$f" ;;
            *.tar.xz|*.txz)   tar -xJf "$f" ;;
            *.tar.zst)        tar --zstd -xf "$f" ;;
            *.tar)            tar -xf "$f" ;;
            *.zip|*.jar)      unzip -o "$f" ;;
            *.7z)             7z x "$f" ;;
            *.rar)            7z x "$f" ;;
            *.gz)             gunzip -k "$f" ;;
            *.bz2)            bunzip2 -k "$f" ;;
            *.xz)             unxz -k "$f" ;;
            *)                print -u2 "extract: unknown archive: $f" ;;
        esac
    done
}

# ------------------------------------------------------------------ last
# The prompt hook must run first so it sees the real exit status.
precmd_functions=(_kc_prompt_precmd ${precmd_functions:#_kc_prompt_precmd})
