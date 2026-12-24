#!/bin/sh
set -eu

if [ "$(id -u)" -ne 0 ]; then
    echo "Запустите скрипт от root (например: sudo $0)" >&2
    exit 1
fi

wait_apt_lock() {
    while fuser /var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/lib/apt/lists/lock >/dev/null 2>&1; do
        echo "Ожидание освобождения блокировки APT/dpkg..."
        sleep 2
    done
}

export DEBIAN_FRONTEND=noninteractive

wait_apt_lock
apt-get update
wait_apt_lock
apt-get install -y dnscrypt-proxy dnsutils psmisc

if [ -f /etc/dnscrypt-proxy/dnscrypt-proxy.toml ] && [ ! -f /etc/dnscrypt-proxy/dnscrypt-proxy.toml.bak ]; then
    cp /etc/dnscrypt-proxy/dnscrypt-proxy.toml /etc/dnscrypt-proxy/dnscrypt-proxy.toml.bak
fi

cat > /etc/dnscrypt-proxy/dnscrypt-proxy.toml <<'EOF'
listen_addresses = []
server_names = ['cloudflare', 'google']

ipv4_servers = true
ipv6_servers = false
dnscrypt_servers = false
doh_servers = true
require_dnssec = false
require_nolog = true
require_nofilter = true

bootstrap_resolvers = ['1.1.1.1:53', '8.8.8.8:53']

[sources]
  [sources.'public-resolvers']
    url = 'https://dnscrypt.info'
    cache_file = '/var/cache/dnscrypt-proxy/public-resolvers.md'
    minisign_key = 'RWQf6LRCGA9i53mlYecO4IzT51TGPpvWucNSCh1CBM0QTaLn73Y7GFO3'
    refresh_delay = 72
    prefix = ''
EOF

if systemctl is-active --quiet systemd-resolved; then
    mkdir -p /etc/systemd/resolved.conf.d
    cat > /etc/systemd/resolved.conf.d/no-stub.conf <<'EOF'
[Resolve]
DNSStubListener=no
EOF
    systemctl restart systemd-resolved
fi

mkdir -p /etc/systemd/system/dnscrypt-proxy.socket.d
cat > /etc/systemd/system/dnscrypt-proxy.socket.d/override.conf <<'EOF'
[Socket]
ListenStream=
ListenDatagram=
ListenStream=127.0.0.1:53
ListenDatagram=127.0.0.1:53
EOF

systemctl daemon-reload
systemctl enable --now dnscrypt-proxy.socket
systemctl restart dnscrypt-proxy.socket dnscrypt-proxy.service

echo "Проверка DoH через 127.0.0.1:53..."
ok=0
for _ in 1 2 3 4 5 6 7 8 9 10; do
    if dig +time=3 +tries=1 +short @127.0.0.1 youtube.com | grep -Eq '^[0-9]+\.'; then
        ok=1
        break
    fi
    sleep 2
done

if [ "$ok" -ne 1 ]; then
    echo "Ошибка: dnscrypt-proxy не ответил на 127.0.0.1:53. /etc/resolv.conf не изменён." >&2
    echo "Проверьте логи: journalctl -u dnscrypt-proxy -n 40 --no-pager" >&2
    exit 1
fi

if [ -f /etc/resolv.conf ] && [ ! -L /etc/resolv.conf ] && command -v chattr >/dev/null 2>&1; then
    chattr -i /etc/resolv.conf 2>/dev/null || true
fi

rm -f /etc/resolv.conf
cat > /etc/resolv.conf <<'EOF'
nameserver 127.0.0.1
options edns0 trust-ad
EOF

if [ "${LOCK_RESOLV:-0}" = "1" ] && command -v chattr >/dev/null 2>&1; then
    chattr +i /etc/resolv.conf
fi

echo "Готово: DNS over HTTPS активен на 127.0.0.1:53."
