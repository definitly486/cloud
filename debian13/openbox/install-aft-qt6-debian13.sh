#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
    echo "Запустите скрипт от root (например: sudo $0)" >&2
    exit 1
fi

GH_HOST="github.com"
GH_OWNER="whoozle"
GH_REPO="android-file-transfer-linux"
REPO_URL="https://${GH_HOST}/${GH_OWNER}/${GH_REPO}.git"

AFT_REF="${AFT_REF:-v4.6}"
INSTALL_PREFIX="${INSTALL_PREFIX:-/usr/local}"
WORKDIR="$(mktemp -d /tmp/aft-qt6-build.XXXXXX)"

cleanup() {
    rm -rf "$WORKDIR"
}
trap cleanup EXIT INT TERM

wait_apt_lock() {
    while fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock >/dev/null 2>&1; do
        echo "Ожидание освобождения блокировки APT/dpkg..."
        sleep 2
    done
}

export DEBIAN_FRONTEND=noninteractive

echo "[1/4] Установка зависимостей Debian 13 (Trixie)..."
wait_apt_lock
apt-get update
wait_apt_lock
apt-get install -y \
    git cmake ninja-build build-essential pkg-config psmisc \
    qt6-base-dev qt6-tools-dev qt6-tools-dev-tools \
    libfuse3-dev libtag-dev libssl-dev libreadline-dev libmagic-dev \
    android-sdk-platform-tools-common

echo "[2/4] Клонирование ${GH_OWNER}/${GH_REPO} (${AFT_REF})..."
git clone --depth 1 --branch "$AFT_REF" "$REPO_URL" "$WORKDIR/src"

echo "[3/4] Конфигурация и сборка через CMake + Ninja (Qt 6)..."
cmake -S "$WORKDIR/src" -B "$WORKDIR/build" -G Ninja \
    -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_INSTALL_PREFIX="$INSTALL_PREFIX" \
    -DDESIRED_QT_VERSION=6
cmake --build "$WORKDIR/build"

echo "[4/4] Установка в ${INSTALL_PREFIX} и обновление udev..."
cmake --install "$WORKDIR/build"
ldconfig

if command -v udevadm >/dev/null 2>&1; then
    udevadm control --reload-rules || true
    udevadm trigger || true
fi

BIN_PATH="${INSTALL_PREFIX}/bin/android-file-transfer"
if command -v ldd >/dev/null 2>&1 && [ -x "$BIN_PATH" ]; then
    echo "Связанные библиотеки Qt:"
    ldd "$BIN_PATH" | grep -i 'libQt' || true
fi

echo "Готово: установлены android-file-transfer, aft-mtp-mount и aft-mtp-cli."
