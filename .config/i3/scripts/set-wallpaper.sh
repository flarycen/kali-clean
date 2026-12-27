#!/usr/bin/env bash
# Show ~/.wallpaper/current, a link that Mod+Shift+B changes.
dir="$HOME/.wallpaper"
[[ -f "$dir/current" ]] || ln -sfn -- contour.png "$dir/current"
feh --no-fehbg --bg-fill -- "$dir/current" 2>/dev/null || xsetroot -solid '#060606'
