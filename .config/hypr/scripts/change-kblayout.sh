#!/usr/bin/bash

KB_DEVICE="at-translated-set-2-keyboard"

get_current_layout() {
  hyprctl devices -j | jq -r --arg dev "$KB_DEVICE" '
    (first(.keyboards[] | select(.main == true)) // first(.keyboards[] | select(.name == $dev)))
    | .active_keymap // empty
  '
}

get_formatted_layouts() {
  hyprctl devices -j | jq -r --arg dev "$KB_DEVICE" '
    (first(.keyboards[] | select(.main == true)) // first(.keyboards[] | select(.name == $dev))) as $kb
    | select($kb != null and ($kb.layout // "") != "")
    | ($kb.layout | split(",")) as $layouts
    | ($kb.active_layout_index // 0) as $active
    | [
        range(0; $layouts | length) as $i
        | ($layouts[$i] | gsub("^\\s+|\\s+$"; "") | ascii_upcase) as $code
        | if $i == $active then "[\($code)]" else $code end
      ]
    | join("  ")
  '
}

notify_current_kb_layout() {
  local layouts
  layouts="$(get_formatted_layouts)"

  if command -v swayosd-client >/dev/null 2>&1 && [[ -n "$layouts" ]]; then
    swayosd-client --custom-icon input-keyboard-symbolic --custom-message "$layouts" && return 0
  fi

  notify-send -u low -t 500 "${layouts:-$(get_current_layout)}"
}

toggle_kb_layout() {
  hyprctl switchxkblayout "$KB_DEVICE" next
}

change_kb_layout() {
  local kb_index="$1"
  hyprctl switchxkblayout "$KB_DEVICE" "$kb_index"
}

case "$1" in
notify)
  notify_current_kb_layout
  ;;
toggle)
  toggle_kb_layout
  notify_current_kb_layout
  ;;
change-kb)
  change_kb_layout "$2"
  notify_current_kb_layout
  ;;
*)
  echo "Usage: $0 {notify|toggle|change-kb <kb_index>}"
  ;;
esac
