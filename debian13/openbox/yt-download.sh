#!/usr/bin/env bash

set -e

DOWNLOAD_DIR="$HOME/Videos"

mkdir -p "$DOWNLOAD_DIR"

# Проверка зависимостей
for cmd in yt-dlp ffmpeg; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        echo "Ошибка: $cmd не установлен."
        exit 1
    fi
done

# Получение ссылки
if [ -n "${1:-}" ]; then
    URL="$1"
else
    read -r -p "Введите ссылку на видео: " URL
fi

if [ -z "$URL" ]; then
    echo "Ошибка: ссылка не указана."
    exit 1
fi

echo
echo "========================================"
echo " Получение списка доступных форматов"
echo "========================================"
echo

yt-dlp -F "$URL"

echo
echo "========================================"
echo " Выбор форматов"
echo "========================================"
echo
echo "Пример:"
echo "  137 — видео"
echo "  251 — звук"
echo

read -r -p "Введите ID видео: " VIDEO_ID
read -r -p "Введите ID звука: " AUDIO_ID

if [ -z "$VIDEO_ID" ] || [ -z "$AUDIO_ID" ]; then
    echo "Ошибка: необходимо выбрать видео и звук."
    exit 1
fi

echo
echo "Выбрано:"
echo "Видео: $VIDEO_ID"
echo "Звук:  $AUDIO_ID"
echo "Папка: $DOWNLOAD_DIR"
echo

yt-dlp \
    -f "${VIDEO_ID}+${AUDIO_ID}" \
    --merge-output-format mkv \
    --newline \
    --progress \
    -P "$DOWNLOAD_DIR" \
    -o "%(title)s [%(id)s].%(ext)s" \
    "$URL"

echo
echo "========================================"
echo " Скачивание завершено!"
echo "========================================"
echo "Файлы находятся в: $DOWNLOAD_DIR"