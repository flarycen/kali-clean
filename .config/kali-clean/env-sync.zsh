# kali-clean — persistent exported variables for zsh/tmux.
# `export ip=10.0.20.10` (or any variable you export after the shell started)
# is shared with every existing and new zsh/tmux shell until changed or unset.
#
#   persistedenv              list what is shared
#   persistenv NAME [VALUE]   share a variable explicitly (--force for *TOKEN* etc.)
#   unpersistenv NAME         stop sharing a variable
#
# Python only runs when this shell's exported variables or the shared file
# actually changed, so the prompt stays instant.

[[ -o interactive ]] || return 0
[[ -O $HOME ]] || return 0        # sudo -E zsh: root must not take over your session.env

_KC_ENV_HELPER="$HOME/.config/kali-clean/env-sync.py"
_KC_ENV_FILE="${XDG_CONFIG_HOME:-$HOME/.config}/kali-clean/session.env"
[[ -r "$_KC_ENV_HELPER" ]] && (( $+commands[python3] )) || return 0
zmodload -F zsh/stat b:zstat 2>/dev/null || return 0

typeset -g _kc_env_sig='' _kc_env_stamp='' _kc_reply=''

# Fingerprint of this shell's exported variables, without a subshell. The odd names, here
# and below, are because any plain one could be a variable of yours.
_kc_env_signature() {
    local _kc_n
    _kc_reply=''
    for _kc_n in ${(ok)parameters[(R)*export*]}; do
        case $_kc_n in
            _|PWD|OLDPWD|SHLVL|COLUMNS|LINES|PS1) continue ;;
        esac
        _kc_reply+="${_kc_n}=${(P)_kc_n}"$'\0'
    done
}

# The shared file: inode + size + mtime (it is replaced atomically).
_kc_env_file_stamp() {
    local -A _kc_st
    _kc_reply=''
    zstat -H _kc_st -- "$_KC_ENV_FILE" 2>/dev/null && _kc_reply="$_kc_st[inode]:$_kc_st[size]:$_kc_st[mtime]"
    return 0
}

# Run the helper and apply what it prints. The stamp is from before the run, so a change
# that another shell makes meanwhile is picked up next time.
_kc_env_eval() {
    local _kc_out _kc_before
    _kc_env_file_stamp; _kc_before=$_kc_reply
    # Ctrl+C right after an export must not cut it in half.
    _kc_out="$(trap '' INT; python3 "$_KC_ENV_HELPER" --shell-pid "$$" "$@")" || return $?
    [[ -n "$_kc_out" ]] && eval "$_kc_out"
    _kc_env_signature; _kc_env_sig=$_kc_reply
    _kc_env_stamp=$_kc_before
}

_kc_env_sync() {
    _kc_env_file_stamp
    [[ $_kc_reply == "$_kc_env_stamp" ]] && _kc_env_signature && [[ $_kc_reply == "$_kc_env_sig" ]] \
        || _kc_env_eval sync
    return 0
}

persistenv() {
    local _kc_force=''
    if [[ ${1:-} == --force ]]; then
        _kc_force='--force'
        shift
    fi
    if [[ -z "${1:-}" ]]; then
        print -u2 'usage: persistenv [--force] NAME [VALUE]'
        return 2
    fi
    if (( $# < 2 && ! ${+parameters[$1]} )); then
        print -u2 "'$1' is not set; provide a value."
        return 2
    fi
    _kc_env_eval set ${_kc_force:+--force} "$1" "${2-${(P)1}}"
}

unpersistenv() {
    [[ -n "${1:-}" ]] || { print -u2 'usage: unpersistenv NAME'; return 2; }
    _kc_env_eval unpersist "$1"
}

persistedenv() {
    python3 "$_KC_ENV_HELPER" --shell-pid "$$" list
}

# Start at the first prompt: what the rest of ~/.zshrc exports is not "after the shell started".
_kc_env_start() {
    add-zsh-hook -d precmd _kc_env_start
    _kc_env_eval init
    add-zsh-hook precmd _kc_env_sync
    add-zle-hook-widget line-finish _kc_env_sync
}

# precmd publishes changes after each command; line-finish imports changes
# from other panes right before the next command runs (so $ip expands right).
autoload -Uz add-zsh-hook add-zle-hook-widget
add-zsh-hook precmd _kc_env_start
