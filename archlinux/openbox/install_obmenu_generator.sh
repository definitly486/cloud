#!/bin/bash

set -euo pipefail

echo "======================================"
echo " Установка obmenu-generator"
echo " Arch Linux"
echo "======================================"

if [ "$EUID" -ne 0 ]; then
    echo "Запусти скрипт от root:"
    echo "sudo $0"
    exit 1
fi

TEMP_DIR=$(mktemp -d)
trap 'rm -rf "$TEMP_DIR"' EXIT

echo "[1/4] Установка зависимостей..."

pacman -S --noconfirm --needed \
    git \
    perl \
    cpanminus \
    base-devel \
    perl-gtk3 \
    perl-file-desktopentry \
    perl-file-basedir \
    perl-list-moreutils \
    perl-data-dump \
    openbox \
    xorg-xdpyinfo \
    xorg-xprop

echo "Установка Perl-модуля Linux::DesktopFiles..."
/usr/bin/vendor_perl/cpanm --notest Linux::DesktopFiles

echo "[2/4] Загрузка obmenu-generator..."

git clone --depth 1 https://github.com/trizen/obmenu-generator.git "$TEMP_DIR/obmenu-generator"

echo "[3/4] Установка..."

install -m 755 \
    "$TEMP_DIR/obmenu-generator/obmenu-generator" \
    /usr/local/bin/obmenu-generator

mkdir -p /etc/xdg/obmenu-generator

install -m 644 \
    "$TEMP_DIR/obmenu-generator/schema.pl" \
    /etc/xdg/obmenu-generator/schema.pl

echo "[4/4] Очистка..."
# TEMP_DIR удаляется автоматически через trap

echo
echo "======================================"
echo " Установка завершена!"
echo "======================================"

echo "Для создания динамического меню (без иконок):"
echo "obmenu-generator -p"

echo "Для создания динамического меню с иконками:"
echo "obmenu-generator -p -i"

echo "Для создания статического меню с перечитанием Openbox:"
echo "obmenu-generator -s -c"
