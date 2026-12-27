# Kill already running processes
_ps=(waybar rofi swaync)
for _prs in "${_ps[@]}"; do
  if pidof "${_prs}" >/dev/null; then
    pkill -x "${_prs}"
  fi
done

# Reload Hyprland so updated Lua color files (e.g., wallust borders) apply
hyprctl reload >/dev/null 2>&1 || true

# sleep 0.5
#Restart waybar
waybar &

# wait $!
# relaunch swaync
swaync >/dev/null 2>&1 &
