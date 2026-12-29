#!/bin/bash
set -e

APP_DIR="$HOME/.local/share/applications"
ICON_DIR="$HOME/.local/share/icons"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

echo "Установка ярлыков NTFS 2TB..."

# Проверка файлов
if [[ ! -f "$SCRIPT_DIR/applications/mount-ntfs-2tb.desktop" ]] ||
   [[ ! -f "$SCRIPT_DIR/applications/unmount-ntfs-2tb.desktop" ]]; then
    echo "Ошибка: файлы desktop не найдены!"
    exit 1
fi

# Создание каталогов
mkdir -p "$APP_DIR" "$ICON_DIR"

# Установка иконок
install -m 644 "$SCRIPT_DIR/icons/ntfs-2tb-mount.png" \
    "$ICON_DIR/ntfs-2tb-mount.png"

install -m 644 "$SCRIPT_DIR/icons/ntfs-2tb-unmount.png" \
    "$ICON_DIR/ntfs-2tb-unmount.png"

# Установка desktop-файлов
sed "s|/home/vcore|$HOME|g" \
    "$SCRIPT_DIR/applications/mount-ntfs-2tb.desktop" \
    > "$APP_DIR/mount-ntfs-2tb.desktop"

sed "s|/home/vcore|$HOME|g" \
    "$SCRIPT_DIR/applications/unmount-ntfs-2tb.desktop" \
    > "$APP_DIR/unmount-ntfs-2tb.desktop"

chmod +x "$APP_DIR/mount-ntfs-2tb.desktop"
chmod +x "$APP_DIR/unmount-ntfs-2tb.desktop"

# Обновление базы приложений
if command -v update-desktop-database >/dev/null 2>&1; then
    update-desktop-database "$APP_DIR"
fi

echo
echo "Установка завершена!"
echo "Добавлены ярлыки:"
echo "  Mount NTFS 2TB"
echo "  Unmount 2TB"
echo
echo "Иконки установлены в: $ICON_DIR"
echo "Ярлыки установлены в: $APP_DIR"