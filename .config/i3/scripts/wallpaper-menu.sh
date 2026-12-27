#!/usr/bin/env bash
# Mod+Shift+B: pick a wallpaper from ~/.wallpaper; your own images there are listed too.
dir="$HOME/.wallpaper"
mapfile -t files < <(find "$dir" -maxdepth 1 -type f -regextype egrep \
    -iregex '.*\.(png|jpe?g|webp)' -printf '%f\n' | sort)
current="$(readlink -- "$dir/current")"
current="${current##*/}"

row=0
menu=''
for i in "${!files[@]}"; do
    [[ "${files[i]}" == "$current" ]] && row=$i
    menu+="${files[i]%.*}"$'\n'
done
# rofi answers with the row number; it starts on the wallpaper you have.
pick="$(printf '%s' "$menu" | rofi -dmenu -i -no-custom -no-show-icons -p wallpaper -format i -selected-row "$row")"
[[ -n "$pick" ]] || exit 0
ln -sfn -- "${files[pick]}" "$dir/current"
exec bash "${BASH_SOURCE[0]%/*}/set-wallpaper.sh"
