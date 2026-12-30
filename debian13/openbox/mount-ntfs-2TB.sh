#!/bin/sh
set -eu

SHARE_TAG="sharename"
SUBDIR="ntfs-2TB"
TARGET="/home/vcore/2TB"
PROTO_VERSION="9p2000.L"
TMP_MNT=""

# Проверка прав root
if [ "$(id -u)" -ne 0 ]; then
    echo "Ошибка: запустите скрипт от root." >&2
    exit 1
fi

# Проверка уже смонтированного каталога
if mountpoint -q "$TARGET"; then
    USER_NAME="${SUDO_USER:-vcore}"

    if [ -n "${SUDO_USER:-}" ]; then
        sudo -u "$USER_NAME" env \
            DISPLAY="${DISPLAY:-:0}" \
            XAUTHORITY="${XAUTHORITY:-/home/$USER_NAME/.Xauthority}" \
            DBUS_SESSION_BUS_ADDRESS="${DBUS_SESSION_BUS_ADDRESS:-}" \
            zenity --warning \
            --title="Диск уже смонтирован" \
            --width=400 \
            --text="⚠ Каталог /home/vcore/2TB уже смонтирован.\n\nПовторное монтирование не требуется."
    else
        zenity --warning \
            --title="Диск уже смонтирован" \
            --width=400 \
            --text="Каталог /home/vcore/2TB уже смонтирован."
    fi

    exit 0
fi

# Далее оставь существующий код монтирования

# Подгружаем модули 9p, если они собраны не в ядре, а модулями
modprobe 9pnet_virtio 2>/dev/null || true
modprobe 9p 2>/dev/null || true

TMP_MNT="$(mktemp -d /tmp/host-root.XXXXXX)"

cleanup() {
    if [ -n "$TMP_MNT" ] && [ -d "$TMP_MNT" ]; then
        if mountpoint -q "$TMP_MNT"; then
            umount -l "$TMP_MNT" 2>/dev/null || true
        fi
        rmdir "$TMP_MNT" 2>/dev/null || true
    fi
}
trap cleanup EXIT HUP INT TERM

mkdir -p "$TARGET"
mount -t 9p -o "trans=virtio,version=${PROTO_VERSION}",access=user,cache=none  "$SHARE_TAG" "$TMP_MNT"

if [ ! -d "${TMP_MNT}/${SUBDIR}" ]; then
    echo "Ошибка: каталог '${SUBDIR}' не найден внутри ресурса '${SHARE_TAG}'." >&2
    exit 1
fi

mount --bind "${TMP_MNT}/${SUBDIR}" "$TARGET"
echo "Готово: ${SHARE_TAG}/${SUBDIR} смонтирован в ${TARGET}."
