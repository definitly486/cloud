
#!/bin/sh

set -eu

SOCKS_HOST="127.0.0.1"
SOCKS_PORT="19050"

CONFIG_DIR="$HOME/.config/tor-snowflake"
STATE_DIR="$HOME/.local/share/tor-snowflake"
DATA_DIR="$STATE_DIR/data"
PT_DIR="$STATE_DIR/pluggable_transports"

TORRC="$CONFIG_DIR/torrc"
LOG_FILE="$STATE_DIR/tor.log"
PID_FILE="$STATE_DIR/tor.pid"

SOURCE_DIR="$STATE_DIR/source"
SNOWFLAKE_BIN="$PT_DIR/snowflake-client"

TOR_BIN="$(command -v tor || true)"

info() {
    printf '[INFO] %s\n' "$*"
}

error() {
    printf '[ERROR] %s\n' "$*" >&2
}

TOR_PID=""

cleanup() {
    if [ -n "$TOR_PID" ]; then
        kill "$TOR_PID" 2>/dev/null || true
        wait "$TOR_PID" 2>/dev/null || true
    fi

    rm -f "$PID_FILE"
}

trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Run as ordinary user
if [ "$(id -u)" -eq 0 ]; then
    error "Запускай скрипт от обычного пользователя."
    exit 1
fi

# Required programs
for cmd in tor git go; do
    if ! command -v "$cmd" >/dev/null 2>&1; then
        error "Не найдена команда: $cmd"
        exit 1
    fi
done

mkdir -p "$CONFIG_DIR" "$STATE_DIR" "$DATA_DIR" "$PT_DIR"
chmod 700 "$CONFIG_DIR" "$STATE_DIR" "$DATA_DIR"

# Build Snowflake client from GitHub
if [ ! -x "$SNOWFLAKE_BIN" ]; then

    info "Получение исходников Snowflake с GitHub..."

    rm -rf "$SOURCE_DIR"

    git clone --depth 1 \
        https://github.com/keroserene/snowflake.git \
        "$SOURCE_DIR"

    info "Сборка Snowflake Client..."

    cd "$SOURCE_DIR/client"

    GOPROXY="https://proxy.golang.org,direct" \
    GOSUMDB="sum.golang.org" \
    go build -trimpath \
        -ldflags="-s -w" \
        -o "$SNOWFLAKE_BIN" .

    chmod 700 "$SNOWFLAKE_BIN"

    info "Snowflake Client собран."
fi

# Create configuration only once
if [ ! -f "$TORRC" ]; then

    cat > "$TORRC" <<EOF
UseBridges 1

Bridge snowflake 192.0.2.3:80 2B280B23E1107BB62ABFC40DDCC8824814F80A72 fingerprint=2B280B23E1107BB62ABFC40DDCC8824814F80A72 url=https://1098762253.rsc.cdn77.org front=www.phpmyadmin.net,cdn.zk.mk ice=stun:stun.antisip.com:3478,stun:stun.epygi.com:3478,stun:stun.uls.co.za:3478,stun:stun.voipgate.com:3478,stun:stun.mixvoip.com:3478,stun:stun.nextcloud.com:3478,stun:stun.bethesda.net:3478 utls-imitate=hellorandomizedalpn

DataDirectory "$DATA_DIR"

SocksPort $SOCKS_HOST:$SOCKS_PORT

SafeLogging 1
RunAsDaemon 0

Log info stdout
EOF

fi

# Configure Snowflake client
PLUGIN_LINE="ClientTransportPlugin snowflake exec \"$SNOWFLAKE_BIN\""

TMP_CONFIG="$CONFIG_DIR/torrc.tmp"

awk -v plugin="$PLUGIN_LINE" '
    /^ClientTransportPlugin[[:space:]]/ {
        if (!done) print plugin
        done=1
        next
    }

    /^Log notice stdout$/ {
        print "Log info stdout"
        next
    }

    { print }

    END {
        if (!done) print plugin
    }
' "$TORRC" > "$TMP_CONFIG"

mv "$TMP_CONFIG" "$TORRC"
chmod 600 "$TORRC"

info "Конфигурация: $TORRC"
info "Snowflake: $SNOWFLAKE_BIN"
info "SOCKS5: $SOCKS_HOST:$SOCKS_PORT"

# Start Tor
: > "$LOG_FILE"

info "Запуск Tor через Snowflake..."

"$TOR_BIN" -f "$TORRC" >> "$LOG_FILE" 2>&1 &
TOR_PID=$!

echo "$TOR_PID" > "$PID_FILE"
chmod 600 "$PID_FILE"

echo
echo "======================================"
echo "         TOR SNOWFLAKE"
echo "======================================"
echo " SOCKS5: $SOCKS_HOST:$SOCKS_PORT"
echo " PID:    $TOR_PID"
echo " Log:    $LOG_FILE"
echo "======================================"
echo
echo "Остановка: Ctrl+C"
echo

wait "$TOR_PID"
