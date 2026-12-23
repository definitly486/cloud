#!/bin/sh
set -eu

# === НАСТРОЙКИ ===
HOST_IP="${1:-}"
HOST_USER="${2:-definitly}"
HOST_ALIAS="freebsd"
KEY_FILE="$HOME/.ssh/id_ed25519_host"
SSH_CONFIG="$HOME/.ssh/config"

if ! command -v ssh >/dev/null 2>&1 || ! command -v ssh-keygen >/dev/null 2>&1; then
    echo "Ошибка: не найден клиент openssh (ssh / ssh-keygen)." >&2
    exit 1
fi

# Если IP не передан первым аргументом — ищем хост FreeBSD через arp-scan
if [ -z "$HOST_IP" ]; then
    if ! command -v /usr/sbin/arp-scan >/dev/null 2>&1; then
        echo "Ошибка: IP не указан и утилита arp-scan не найдена." >&2
        exit 1
    fi
    echo "Поиск IP-адреса FreeBSD в локальной сети..."
    HOST_IP="$(/usr/sbin/arp-scan --localnet 2>/dev/null | awk '/FreeBSD Foundation/ { print $1; exit }')"
    if [ -z "$HOST_IP" ]; then
        echo "Ошибка: не удалось найти FreeBSD Foundation через arp-scan." >&2
        exit 1
    fi
    echo "Найден хост FreeBSD: ${HOST_IP}"
fi

mkdir -p "$HOME/.ssh"
chmod 700 "$HOME/.ssh"

# 1. Создаём ключ, если его ещё нет
if [ ! -f "$KEY_FILE" ]; then
    echo "Создание ключа $KEY_FILE..."
    ssh-keygen -t ed25519 -f "$KEY_FILE" -N "" -C "vm-to-host"
else
    echo "Ключ $KEY_FILE уже существует, используем его."
fi

# 2. Создаём или обновляем блок Host freebsd в ~/.ssh/config (на случай смены DHCP-адреса)
touch "$SSH_CONFIG"
chmod 600 "$SSH_CONFIG"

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
chmod 600 "$SSH_CONFIG"
echo "Алиас ${HOST_ALIAS} настроен на ${HOST_USER}@${HOST_IP} в $SSH_CONFIG."

# 3. Копируем публичный ключ на хост (при первом запуске спросит пароль хоста)
PUB_KEY="$(cat "${KEY_FILE}.pub")"
echo "Установка публичного ключа на ${HOST_USER}@${HOST_IP}..."

ssh -o PreferredAuthentications=password,keyboard-interactive \
    -o StrictHostKeyChecking=accept-new \
    "${HOST_USER}@${HOST_IP}" \
    "mkdir -p ~/.ssh && chmod 700 ~/.ssh && touch ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys && (grep -qxF '${PUB_KEY}' ~/.ssh/authorized_keys || printf '%s\n' '${PUB_KEY}' >> ~/.ssh/authorized_keys)"

# 4. Проверяем вход без пароля
echo "Проверка подключения без пароля..."
ssh -o BatchMode=yes "$HOST_ALIAS" "uname -srm"
echo "Готово: можно подключаться командой 'ssh ${HOST_ALIAS}'."

