#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
    echo "Ошибка: этот скрипт нужно запускать только от root (например: sudo $0 или doas $0)." >&2
    exit 1
fi



# === НАСТРОЙКИ ===
HOST_IP="${1:-}"
HOST_USER="${2:-definitly}"
HOST_ALIAS="freebsd"

# Определяем целевого пользователя (если запущено через sudo — берём SUDO_USER)
TARGET_USER="${SUDO_USER:-$(id -un)}"
TARGET_HOME="$(getent passwd "$TARGET_USER" 2>/dev/null | cut -d: -f6 || true)"
if [ -z "$TARGET_HOME" ]; then
    TARGET_HOME="$HOME"
fi
TARGET_GROUP="$(id -gn "$TARGET_USER")"

SSH_DIR="$TARGET_HOME/.ssh"
KEY_FILE="$SSH_DIR/id_ed25519_host"
SSH_CONFIG="$SSH_DIR/config"

run_as_target() {
    if [ "$(id -u)" -eq 0 ] && [ "$TARGET_USER" != "root" ]; then
        if command -v sudo >/dev/null 2>&1; then
            sudo -u "$TARGET_USER" -H "$@"
        else
            su -s /bin/sh "$TARGET_USER" -c '"$@"' -- sh "$@"
        fi
    else
        "$@"
    fi
}

if ! command -v ssh >/dev/null 2>&1 || ! command -v ssh-keygen >/dev/null 2>&1; then
    echo "Ошибка: не найден клиент openssh (ssh / ssh-keygen)." >&2
    exit 1
fi

# Если IP не передан первым аргументом — ищем хост FreeBSD через arp-scan
if [ -z "$HOST_IP" ]; then
    ARP_SCAN="$(command -v arp-scan || echo /usr/sbin/arp-scan)"
    if [ ! -x "$ARP_SCAN" ]; then
        echo "Ошибка: IP не указан и утилита arp-scan не найдена." >&2
        exit 1
    fi
    echo "Поиск IP-адреса FreeBSD в локальной сети..."
    HOST_IP="$("$ARP_SCAN" --localnet 2>/dev/null | awk '/FreeBSD Foundation/ { print $1; exit }')"
    if [ -z "$HOST_IP" ]; then
        echo "Ошибка: не удалось найти FreeBSD Foundation через arp-scan." >&2
        exit 1
    fi
    echo "Найден хост FreeBSD: ${HOST_IP}"
fi

mkdir -p "$SSH_DIR"
chown "$TARGET_USER:$TARGET_GROUP" "$SSH_DIR"
chmod 700 "$SSH_DIR"

# 1. Создаём ключ, если его ещё нет
if [ ! -f "$KEY_FILE" ]; then
    echo "Создание ключа $KEY_FILE..."
    run_as_target ssh-keygen -t ed25519 -f "$KEY_FILE" -N "" -C "vm-to-host"
else
    echo "Ключ $KEY_FILE уже существует, используем его."
fi
chown "$TARGET_USER:$TARGET_GROUP" "$KEY_FILE" "${KEY_FILE}.pub"
chmod 600 "$KEY_FILE"
chmod 644 "${KEY_FILE}.pub"

# 2. Создаём или обновляем блок Host freebsd в ~/.ssh/config (на случай смены DHCP-адреса)
touch "$SSH_CONFIG"
TMP_CONFIG="$(mktemp)"
awk -v alias="$HOST_ALIAS" '
    $1 == "Host" && $2 == alias { skip = 1; next }
    skip && $1 == "Host" { skip = 0 }
    !skip { print }
' "$SSH_CONFIG" > "$TMP_CONFIG"

cat >> "$TMP_CONFIG" <<EOF
Host ${HOST_ALIAS}
    HostName ${HOST_IP}
    User ${HOST_USER}
    IdentityFile ${KEY_FILE}
    IdentitiesOnly yes
    StrictHostKeyChecking accept-new
EOF

mv "$TMP_CONFIG" "$SSH_CONFIG"
chown "$TARGET_USER:$TARGET_GROUP" "$SSH_CONFIG"
chmod 600 "$SSH_CONFIG"
echo "Алиас ${HOST_ALIAS} настроен на ${HOST_USER}@${HOST_IP} в $SSH_CONFIG."

# 3. Копируем публичный ключ на хост (при первом запуске спросит пароль хоста)
PUB_KEY="$(cat "${KEY_FILE}.pub")"
echo "Установка публичного ключа на ${HOST_USER}@${HOST_IP}..."

run_as_target ssh -o PreferredAuthentications=password,keyboard-interactive \
    -o StrictHostKeyChecking=accept-new \
    "${HOST_USER}@${HOST_IP}" \
    "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && (grep -qxF '${PUB_KEY}' ~/.ssh/authorized_keys || printf '%s\n' '${PUB_KEY}' >> ~/.ssh/authorized_keys)"

# 4. Проверяем вход без пароля от имени целевого пользователя
echo "Проверка подключения без пароля..."
run_as_target ssh -o BatchMode=yes "$HOST_ALIAS" "uname -srm"
echo "Готово: можно подключаться командой 'ssh ${HOST_ALIAS}'."
