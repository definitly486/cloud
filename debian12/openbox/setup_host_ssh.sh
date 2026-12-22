#!/bin/sh
set -eu

# === НАСТРОЙКИ ===
HOST_IP="${1:-192.168.8.104}"
HOST_USER="${2:-definitly}"
HOST_ALIAS="freebsd"
KEY_FILE="$HOME/.ssh/id_ed25519_host"
SSH_CONFIG="$HOME/.ssh/config"

if ! command -v ssh >/dev/null 2>&1 || ! command -v ssh-keygen >/dev/null 2>&1; then
    echo "Ошибка: не найден клиент openssh (ssh / ssh-keygen)." >&2
    exit 1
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

# 2. Добавляем алиас в ~/.ssh/config, если его ещё нет
touch "$SSH_CONFIG"
chmod 600 "$SSH_CONFIG"

if ! grep -q "^Host ${HOST_ALIAS}\$" "$SSH_CONFIG"; then
    cat >> "$SSH_CONFIG" <<EOF

Host ${HOST_ALIAS}
    HostName ${HOST_IP}
    User ${HOST_USER}
    IdentityFile ${KEY_FILE}
    IdentitiesOnly yes
    StrictHostKeyChecking accept-new
EOF
    echo "Алиас ${HOST_ALIAS} добавлен в $SSH_CONFIG."
fi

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
