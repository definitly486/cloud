#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -eq 0 ]; then
    echo "Запускайте скрипт от обычного пользователя (например, vcore), без sudo." >&2
    exit 1
fi

URL="https://github.com/definitly486/cloud/releases/download/tor-browser-linux/tor-browser-linux-x86_64-17.0a2.tar.xz"
ARCHIVE_NAME="$(basename "$URL")"
DOWNLOAD_DIR="${XDG_DOWNLOAD_DIR:-$HOME/Downloads}"
ARCHIVE_PATH="${DOWNLOAD_DIR}/${ARCHIVE_NAME}"
INSTALL_BASE="${HOME}/.local/share"
INSTALL_DIR="${INSTALL_BASE}/tor-browser"

mkdir -p "$DOWNLOAD_DIR" "$INSTALL_BASE"

echo "[1/4] Скачивание ${ARCHIVE_NAME}..."
if command -v curl >/dev/null 2>&1; then
    curl -fL --retry 5 --retry-delay 2 -C - -o "$ARCHIVE_PATH" "$URL"
elif command -v wget >/dev/null 2>&1; then
    wget -c --tries=5 -O "$ARCHIVE_PATH" "$URL"
else
    echo "Не найден curl или wget. Установите один из них: sudo apt install curl" >&2
    exit 1
fi

echo "[2/4] Проверка целостности архива..."
tar -tJf "$ARCHIVE_PATH" >/dev/null

echo "[3/4] Распаковка в ${INSTALL_DIR}..."
rm -rf "$INSTALL_DIR"
tar -xJf "$ARCHIVE_PATH" -C "$INSTALL_BASE"

echo "[4/4] Регистрация ярлыка приложения..."
cd "$INSTALL_DIR"
chmod +x start-tor-browser.desktop
./start-tor-browser.desktop --register-app

echo "Готово. Tor Browser установлен в ${INSTALL_DIR}."
