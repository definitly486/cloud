#!/bin/sh
set -eu

SHARE_TAG="sharename"
SUBDIR="ntfs-2TB"
TARGET="/home/vcore/2TB"
PROTO_VERSION="9p2000.L"
TMP_MNT=""

if [ "$(id -u)" -ne 0 ]; then
    echo "Ошибка: запустите скрипт от root (например, sudo $0)" >&2
    exit 1
fi

if mountpoint -q "$TARGET"; then
    echo "$TARGET уже смонтирован."
    exit 0
fi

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
