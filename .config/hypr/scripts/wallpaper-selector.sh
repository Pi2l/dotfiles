#!/usr/bin/env bash
set -euo pipefail

# Configuration
WALLPAPER_DIR="${WALLPAPER_DIR:-$HOME/.local/share/walls}"
CACHE_DIR="${CACHE_DIR:-$HOME/.cache/wallpaper-selector/v2}"
SCRIPTS_DIR="${XDG_CONFIG_HOME:-$HOME/.config}/hypr/scripts"
THUMBNAIL_WIDTH=240
THUMBNAIL_HEIGHT=135

mkdir -p "$CACHE_DIR"

generate_thumbnail() {
  local src="$1"
  local dst="$2"
  local tmp="${dst}.tmp.$$.jpg"

  if ffmpeg -nostdin -loglevel error -i "$src" \
    -vf "scale=${THUMBNAIL_WIDTH}:${THUMBNAIL_HEIGHT}:force_original_aspect_ratio=increase,crop=${THUMBNAIL_WIDTH}:${THUMBNAIL_HEIGHT}" \
    -frames:v 1 -pix_fmt yuvj444p -q:v 2 "$tmp" -y 2>/dev/null && [[ -s "$tmp" ]]; then
    mv -f -- "$tmp" "$dst"
  else
    rm -f -- "$tmp"
    return 1
  fi
}

generate_menu() {
  shopt -s nullglob nocaseglob

  local -a candidates=()
  local path
  for path in "$WALLPAPER_DIR"/*.{jpg,jpeg,png,webp}; do
    [[ -L "$path" || ! -f "$path" ]] && continue
    candidates+=("$path")
  done

  if (( ${#candidates[@]} == 0 )); then
    return 0
  fi

  local -a sorted=()
  mapfile -d '' -t sorted < <(printf '%s\0' "${candidates[@]}" | LC_ALL=C sort -z)

  local wallpaper_path wallpaper_name thumbnail_path
  for wallpaper_path in "${sorted[@]}"; do
    wallpaper_name=$(basename -- "$wallpaper_path")
    thumbnail_path="$CACHE_DIR/${wallpaper_name}.jpg"

    if [[ ! -s "$thumbnail_path" || "$wallpaper_path" -nt "$thumbnail_path" ]]; then
      generate_thumbnail "$wallpaper_path" "$thumbnail_path" || continue
    fi

    if [[ -s "$thumbnail_path" ]]; then
      printf '%s\0icon\x1f%s\n' "$wallpaper_name" "$thumbnail_path"
    fi
  done
}

resolve_selection() {
  local sel="$1"
  if [[ -z "$sel" || "$sel" == */* ]]; then
    return 1
  fi
  local candidate="$WALLPAPER_DIR/$sel"
  if [[ -L "$candidate" || ! -f "$candidate" ]]; then
    return 1
  fi
  printf '%s\n' "$candidate"
}

if [[ "${1:-}" == "--generate-menu" ]]; then
  generate_menu
  exit 0
fi

if [[ "${1:-}" == "--validate-selection" ]]; then
  resolve_selection "${2:-}" >/dev/null
  exit $?
fi

selected=$(
  generate_menu | rofi -dmenu -i -no-custom -show-icons \
    -p "Wallpaper" \
    -theme "$HOME/.config/rofi/wallpaper.rasi" || true
)

if [[ -n "$selected" ]]; then
  original_path=$(resolve_selection "$selected") || exit 1

  "$SCRIPTS_DIR/change-wallpaper.sh" load "$original_path"
  "$SCRIPTS_DIR/change-wallpaper.sh" unload-unused >/dev/null 2>&1 || true

  wallust run "$HOME/.local/share/walls/default" -u
  "$SCRIPTS_DIR/refresh.sh"

  printf '%s\n' "$original_path" > "$HOME/.cache/current_wallpaper"
fi
