
#!/bin/sh
set -eu

# Установка и настройка Tor + Snowflake для Alpine Linux.
# Запускать от root.

if [ "$(id -u)" -ne 0 ]; then
    echo "Ошибка: запусти скрипт от root:"
    echo "doas sh get-tor-bridges.sh"
#!/bin/sh
set -eu

# Tor + Snowflake для Alpine Linux
# Установка от root, автозапуск через OpenRC.

if [ "$(id -u)" -ne 0 ]; then
    echo "Запусти от root: doas sh get-tor-bridges.sh"
    exit 1
fi

# IP-адрес интерфейса torbox в локальной сети.
LAN_IP="192.168.8.109"
SOCKS_PORT="19050"

TOR_USER="tor"
BASE="/var/lib/tor-snowflake"
CONFIG_DIR="/etc/tor-snowflake"
LOG_DIR="/var/log/tor-snowflake"
SOURCE_DIR="/usr/local/src/tor-snowflake"
PLUGIN_DIR="/usr/local/libexec/tor-snowflake"
TORRC="$CONFIG_DIR/torrc"
SERVICE="/etc/init.d/tor-snowflake"

echo "=== Установка зависимостей ==="
apk update
apk add tor git go ca-certificates su-exec

update-ca-certificates

echo "=== Проверка LAN IP ==="
if ! ip -4 addr show | grep -q "$LAN_IP"; then
    echo "ОШИБКА: IP $LAN_IP не назначен ни одному интерфейсу."
    echo "Проверь LAN_IP в скрипте."
    exit 1
fi

echo "=== Создание пользователя ==="
if ! id "$TOR_USER" >/dev/null 2>&1; then
    adduser -S -D -H -h "$BASE" "$TOR_USER"
fi

echo "=== Создание каталогов ==="
mkdir -p "$BASE/data" "$CONFIG_DIR" "$LOG_DIR"
mkdir -p "$SOURCE_DIR" "$PLUGIN_DIR"

chown -R "$TOR_USER:$TOR_USER" "$BASE" "$LOG_DIR"
chmod 750 "$BASE" "$LOG_DIR"
chmod 755 "$PLUGIN_DIR"

echo "=== Получение Snowflake ==="
if [ ! -d "$SOURCE_DIR/.git" ]; then
    git clone --depth 1 \
        https://github.com/ssmirr/snowflake.git \
        "$SOURCE_DIR"
else
    git -C "$SOURCE_DIR" pull --ff-only
fi

echo "=== Сборка Snowflake ==="
(
    cd "$SOURCE_DIR"
    go build -o "$PLUGIN_DIR/snowflake-client" ./client
)

chmod 755 "$PLUGIN_DIR/snowflake-client"

echo "=== Создание torrc ==="
cat > "$TORRC" <<EOF
UseBridges 1

Bridge snowflake 192.0.2.3:80 2B280B23E1107BB62ABFC40DDCC8824814F80A72 fingerprint=2B280B23E1107BB62ABFC40DDCC8824814F80A72 url=https://1098762253.rsc.cdn77.org front=www.cdn77.com ice=stun:stun.antisip.com:3478,stun:stun.epygi.com:3478,stun:stun.uls.co.za:3478,stun:stun.voipgate.com:3478,stun:stun.mixvoip.com:3478,stun:stun.nextcloud.com:3478,stun:stun.bethesda.net:3478 utls-imitate=hellorandomizedalpn

ClientTransportPlugin snowflake exec $PLUGIN_DIR/snowflake-client

DataDirectory "$BASE/data"

SocksPort 127.0.0.1:$SOCKS_PORT
SocksPort $LAN_IP:$SOCKS_PORT

SafeLogging 1
RunAsDaemon 0

Log notice file $LOG_DIR/tor.log
EOF

chown root:root "$TORRC"
chmod 644 "$TORRC"

echo "=== Проверка конфигурации ==="
su-exec tor:tor /usr/bin/tor --verify-config -f "$TORRC"

echo "=== Создание службы OpenRC ==="
cat > "$SERVICE" <<'EOF'
#!/sbin/openrc-run

description="Tor with Snowflake transport"

command="/usr/bin/tor"
command_args="-f /etc/tor-snowflake/torrc"

command_user="tor:tor"
command_background="yes"
pidfile="/run/tor-snowflake.pid"

depend() {
    need net
    after firewall
}
EOF

chmod 755 "$SERVICE"

echo "=== Настройка автозапуска ==="
rc-update add tor-snowflake default

echo "=== Перезапуск службы ==="
if rc-service tor-snowflake restart; then
    echo "Tor успешно запущен."
else
    echo "Не удалось запустить Tor."
    echo "Журнал: $LOG_DIR/tor.log"
    exit 1
fi

echo
echo "======================================"
echo "Установка завершена"
echo "======================================"
echo "Локальный SOCKS5: 127.0.0.1:$SOCKS_PORT"
echo "Сетевой SOCKS5:   $LAN_IP:$SOCKS_PORT"
echo "Пользователь:     $TOR_USER"
echo "Автозапуск:       OpenRC"
echo
echo "Проверка службы:"
echo "rc-service tor-snowflake status"
echo
echo "Проверка Tor:"
echo "curl --socks5-hostname 127.0.0.1:$SOCKS_PORT https://check.torproject.org/api/ip"
echo
echo "Управление:"
echo "rc-service tor-snowflake start"
echo "rc-service tor-snowflake stop"
echo "rc-service tor-snowflake restart"

    exit 1
fi

TOR_USER="tor"
BASE="/var/lib/tor-snowflake"
CONFIG_DIR="/etc/tor-snowflake"
LOG_DIR="/var/log/tor-snowflake"
SOURCE_DIR="/usr/local/src/tor-snowflake"
PLUGIN_DIR="/usr/local/libexec/tor-snowflake"
TORRC="$CONFIG_DIR/torrc"
SERVICE="/etc/init.d/tor-snowflake"

echo "=== Установка зависимостей ==="
apk update
apk add tor git go ca-certificates su-exec

update-ca-certificates

echo "=== Создание системного пользователя ==="
if ! id "$TOR_USER" >/dev/null 2>&1; then
    adduser -S -D -H -h "$BASE" "$TOR_USER"
fi

echo "=== Создание каталогов ==="
mkdir -p "$BASE/data" "$CONFIG_DIR" "$LOG_DIR" \
    "$SOURCE_DIR" "$PLUGIN_DIR"

chown -R "$TOR_USER:$TOR_USER" "$BASE" "$LOG_DIR"
chmod 750 "$BASE" "$LOG_DIR"
chmod 755 "$PLUGIN_DIR"

echo "=== Получение исходников Snowflake ==="
if [ ! -d "$SOURCE_DIR/.git" ]; then
    git clone --depth 1 \
        https://github.com/ssmirr/snowflake.git \
        "$SOURCE_DIR"
else
    git -C "$SOURCE_DIR" pull --ff-only
fi

echo "=== Сборка Snowflake ==="
(
    cd "$SOURCE_DIR"
    go build -o "$PLUGIN_DIR/snowflake-client" ./client
)

chmod 755 "$PLUGIN_DIR/snowflake-client"

echo "=== Создание конфигурации Tor ==="
cat > "$TORRC" <<EOF
UseBridges 1

Bridge snowflake 192.0.2.3:80 2B280B23E1107BB62ABFC40DDCC8824814F80A72 fingerprint=2B280B23E1107BB62ABFC40DDCC8824814F80A72 url=https://1098762253.rsc.cdn77.org front=www.cdn77.com ice=stun:stun.antisip.com:3478,stun:stun.epygi.com:3478,stun:stun.uls.co.za:3478,stun:stun.voipgate.com:3478,stun:stun.mixvoip.com:3478,stun:stun.nextcloud.com:3478,stun:stun.bethesda.net:3478 utls-imitate=hellorandomizedalpn

ClientTransportPlugin snowflake exec $PLUGIN_DIR/snowflake-client

DataDirectory "$BASE/data"

SocksPort 127.0.0.1:19050
SocksPort 192.168.8.109:19050

SafeLogging 1
RunAsDaemon 0

Log notice file $LOG_DIR/tor.log
EOF

chown root:root "$TORRC"
chmod 644 "$TORRC"

echo "=== Проверка конфигурации Tor ==="
su-exec tor:tor /usr/bin/tor --verify-config -f "$TORRC"

echo "=== Создание службы OpenRC ==="
cat > "$SERVICE" <<'EOF'
#!/sbin/openrc-run

description="Tor client with Snowflake transport"

command="/usr/bin/tor"
command_args="-f /etc/tor-snowflake/torrc"

command_user="tor:tor"
command_background="yes"
pidfile="/run/tor-snowflake.pid"

depend() {
    need net
    after firewall
}
EOF

chmod 755 "$SERVICE"

echo "=== Добавление автозапуска ==="
rc-update add tor-snowflake default

echo "=== Запуск Tor + Snowflake ==="
if rc-service tor-snowflake start; then
    echo
    echo "Tor + Snowflake успешно запущен."
else
    echo
    echo "Не удалось запустить службу."
    echo "Проверь журнал: $LOG_DIR/tor.log"
    exit 1
fi

echo
echo "========================================"
echo "Установка завершена."
echo "========================================"
echo "Служба:       tor-snowflake"
echo "SOCKS5:       127.0.0.1:19050"
echo "Конфигурация: $TORRC"
echo "Журнал:       $LOG_DIR/tor.log"
echo
echo "Проверка:"
echo "curl --socks5-hostname 127.0.0.1:19050 https://check.torproject.org/api/ip"
echo
echo "Управление:"
echo "rc-service tor-snowflake start"
echo "rc-service tor-snowflake stop"
echo "rc-service tor-snowflake restart"
echo "rc-service tor-snowflake status"
