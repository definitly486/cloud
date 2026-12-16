
#!/bin/bash

set -e

echo "======================================"
echo " Установка obmenu-generator"
echo " Debian 13"
echo "======================================"

if [ "$EUID" -ne 0 ]; then
    echo "Запусти скрипт от root:"
    echo "sudo $0"
    exit 1
fi

echo "[1/4] Установка зависимостей..."

apt-get update
apt-get install -y \
    git \
    perl \
    cpanminus \
    build-essential \
    libgtk3-perl \
    libfile-desktopentry-perl \
    libfile-basedir-perl \
    liblist-moreutils-perl \
    openbox \
    x11-utils

echo "Установка Perl-модулей, отсутствующих в Debian 13..."
cpanm --notest Linux::DesktopFiles Data::Dump

echo "[2/4] Загрузка obmenu-generator..."

TEMP_DIR=$(mktemp -d)

git clone https://github.com/trizen/obmenu-generator.git "$TEMP_DIR/obmenu-generator"

echo "[3/4] Установка..."

install -m 755 \
    "$TEMP_DIR/obmenu-generator/obmenu-generator" \
    /usr/local/bin/obmenu-generator

mkdir -p /etc/xdg/obmenu-generator

cp -r "$TEMP_DIR/obmenu-generator/schema.pl" \
    /etc/xdg/obmenu-generator/

echo "[4/4] Очистка..."

rm -rf "$TEMP_DIR"

echo
echo "======================================"
echo " Установка завершена!"
echo "======================================"

echo "Для создания меню выполни:"
echo "obmenu-generator -p"

echo "Для создания динамического меню:"
echo "obmenu-generator -i"
