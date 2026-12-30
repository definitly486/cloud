#!/bin/sh
set -eu

FIREFOX_URL="https://ftp.mozilla.org/pub/firefox/nightly/latest-mozilla-central/firefox-164.0a1.en-US.linux-x86_64.deb"

UBO_ID="uBlock0@raymondhill.net"
UBO_URL="https://addons.mozilla.org/firefox/downloads/file/5456990/ublock_origin-1.78.2.xpi"

FOXY_ID="foxyproxy@eric.h.jung"
FOXY_URL="https://addons.mozilla.org/firefox/downloads/file/5384785/foxyproxy_standard-9.10.xpi"

TMP_DIR="$(mktemp -d /tmp/firefox-nightly.XXXXXX)"
DEB_FILE="${TMP_DIR}/firefox-164.0a1.en-US.linux-x86_64.deb"

cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT INT TERM

if [ "$(id -u)" -ne 0 ]; then
    echo "Запустите скрипт от root (например: sudo sh $0)" >&2
    exit 1
fi

wait_for_apt() {
    while fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock /var/cache/apt/archives/lock >/dev/null 2>&1; do
        echo "Ожидание освобождения блокировки APT/dpkg..."
        sleep 3
    done
}

download_file() {
    src="$1"
    dst="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fL --retry 3 --retry-delay 2 -o "$dst" "$src"
    else
        wget -O "$dst" "$src"
    fi
}

if ! command -v curl >/dev/null 2>&1 && ! command -v wget >/dev/null 2>&1; then
    wait_for_apt
    apt-get update
    apt-get install -y --no-install-recommends curl ca-certificates
fi

echo "[1/4] Скачивание Firefox Nightly (.deb)..."
download_file "$FIREFOX_URL" "$DEB_FILE"

echo "[2/4] Проверка целостности .deb-архива..."
dpkg-deb --info "$DEB_FILE" >/dev/null

echo "[3/4] Установка Firefox Nightly через apt install..."
cd "$TMP_DIR"
ar x firefox-164.0a1.en-US.linux-x86_64.deb
tar -xf data.tar.* -C /


echo "[4/4] Скачивание и системная установка расширений..."
EXT_DIR="/usr/share/mozilla/extensions/{ec8030f7-c20a-464f-9b0e-13a3a9e97384}"
mkdir -p "$EXT_DIR"

FF_BIN="$(command -v firefox-nightly || command -v firefox || true)"
FF_DIR=""
if [ -n "$FF_BIN" ]; then
    FF_REAL="$(readlink -f "$FF_BIN")"
    FF_DIR="$(dirname "$FF_REAL")"
fi
if [ -z "$FF_DIR" ] || [ ! -d "$FF_DIR" ]; then
    for d in /usr/lib/firefox-nightly /usr/lib/firefox; do
        if [ -d "$d" ]; then
            FF_DIR="$d"
            break
        fi
    done
fi

if [ -n "$FF_DIR" ]; then
    mkdir -p "${FF_DIR}/distribution/extensions"
fi

install_xpi() {
    ext_id="$1"
    ext_url="$2"
    xpi_path="${TMP_DIR}/${ext_id}.xpi"

    download_file "$ext_url" "$xpi_path"
    install -m 0644 "$xpi_path" "${EXT_DIR}/${ext_id}.xpi"
    if [ -n "$FF_DIR" ]; then
        install -m 0644 "$xpi_path" "${FF_DIR}/distribution/extensions/${ext_id}.xpi"
    fi
}

install_xpi "$UBO_ID" "$UBO_URL"
install_xpi "$FOXY_ID" "$FOXY_URL"

if [ -n "$FF_DIR" ]; then
    cat > "${FF_DIR}/distribution/policies.json" <<EOF
{
  "policies": {
    "ExtensionSettings": {
      "${UBO_ID}": {
        "installation_mode": "force_installed",
        "install_url": "file://${FF_DIR}/distribution/extensions/${UBO_ID}.xpi"
      },
      "${FOXY_ID}": {
        "installation_mode": "force_installed",
        "install_url": "file://${FF_DIR}/distribution/extensions/${FOXY_ID}.xpi"
      }
    }
  }
}
EOF
    chmod 0644 "${FF_DIR}/distribution/policies.json"
fi

echo "Готово: Firefox Nightly, uBlock Origin 1.78.2 и FoxyProxy Standard 9.10 установлены."
