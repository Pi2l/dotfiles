#!/bin/bash

WAYBAR_DIR="$HOME/dotfiles/.config/waybar"
STYLE_DIR="$WAYBAR_DIR/style"
SYMLINK_PATH="$WAYBAR_DIR/style.css"

OPTIONS=$(find "$STYLE_DIR" -maxdepth 1 -type f -printf "%f\n" | sort)

SELECTED=$(echo "$OPTIONS" | rofi -dmenu -i -no-custom -p "Select Waybar Style" -theme-str 'window { width: 700px; } listview { lines: 15; }')

# Якщо користувач зробив вибір (не натиснув Esc)
if [ -n "$SELECTED" ]; then
    if [[ "$SELECTED" == */* ]]; then
        exit 1
    fi
    # Перевіряємо, чи дійсно існує вибраний файл
    if [ -f "$STYLE_DIR/$SELECTED" ]; then
        # Оновлюємо символічне посилання (-s - symlink, -f - force перезапис)
        ln -sf "$STYLE_DIR/$SELECTED" "$SYMLINK_PATH"

        # Перезапускаємо Waybar для застосування нової конфігурації
        # SIGUSR2 інколи достатньо лише для CSS, тому робимо повний перезапуск
        killall waybar
        waybar > /dev/null 2>&1 & disown

        # Опціонально: сповіщення про успішну зміну
        notify-send "Waybar" "Style changed to: $SELECTED"
    else
        notify-send "Waybar Error" "File $SELECTED not found!"
    fi
fi
