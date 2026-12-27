#!/usr/bin/env bash
# Mod+Enter: Alacritty in the folder of the focused terminal (in tmux: of its active pane).
cwd=''
pid="$(xdotool getactivewindow getwindowpid 2>/dev/null)"
if [[ -n "$pid" && "$(cat "/proc/$pid/comm" 2>/dev/null)" == alacritty ]]; then
    shell="$(pgrep -o -P "$pid")"
    tty="$(readlink "/proc/$shell/fd/0")"
    cwd="$(tmux list-clients -F '#{client_tty} #{pane_current_path}' 2>/dev/null | sed -n "s|^$tty ||p")"
    cwd="${cwd:-$(readlink "/proc/$shell/cwd")}"
fi
[[ -d "$cwd" ]] || cwd="$HOME"
alacritty --working-directory "$cwd" && exit
# Alacritty could not start (no usable OpenGL): the system's terminal instead.
((SECONDS > 3)) || { cd -- "$cwd" && exec x-terminal-emulator; }
