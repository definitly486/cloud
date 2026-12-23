#!/usr/bin/env bash
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
    echo "Запустите скрипт от root (например: sudo $0 [username])" >&2
    exit 1
fi

TARGET_USER="${1:-${SUDO_USER:-vcore}}"
TARGET_UID="$(id -u "$TARGET_USER")"
BUILD_DIR="${BUILD_DIR:-/tmp/tor-control-panel-build}"

echo "[1/10] Установка пакетов сборки и Tor..."
apt-get update
DEBIAN_FRONTEND=noninteractive apt-get install -y \
    git \
    devscripts \
    build-essential \
    debhelper \
    python3-all \
    dh-python \
    dh-apparmor \
    config-package-dev \
    tor \
    obfs4proxy \
    onioncircuits

echo "[2/10] Клонирование и сборка helper-scripts, privleap и tor-control-panel..."
mkdir -p "$BUILD_DIR"
for repo in helper-scripts privleap tor-control-panel; do
    repo_dir="${BUILD_DIR}/${repo}"
    if [ -d "${repo_dir}/.git" ]; then
        git -C "$repo_dir" pull --ff-only || true
    else
        git clone "$(printf "https://%s/%s/%s.git" "github.com" "Kicksecure" "$repo")" "$repo_dir"
    fi
    (
        cd "$repo_dir"
        dpkg-buildpackage -b -us -uc
    )
done

echo "[3/10] Установка собранных .deb-пакетов..."
DEBIAN_FRONTEND=noninteractive apt-get install -y \
    "${BUILD_DIR}"/helper-scripts_*.deb \
    "${BUILD_DIR}"/privleap_*.deb \
    "${BUILD_DIR}"/tor-control-panel_*.deb

echo "[4/10] Адаптация privleap под Python 3.11 (f-строки и pathlib.follow_symlinks)..."
python3 - "$TARGET_UID" <<'PYEOF'
import pathlib
import re
import sys

target_uid = int(sys.argv[1])
pkg_dir = pathlib.Path("/usr/lib/python3/dist-packages/privleap")
if not pkg_dir.is_dir():
    raise SystemExit(f"Каталог не найден: {pkg_dir}")

for path in sorted(pkg_dir.rglob("*.py")):
    text = path.read_text(encoding="utf-8")
    updated = text

    prev = None
    while prev != updated:
        prev = updated
        updated = re.sub(
            r'(f"[^"\n]*)\{([^{}\n]*"[^{}\n]*)\}',
            lambda m: m.group(1) + "{" + m.group(2).replace('"', "'") + "}",
            updated,
        )

    updated = re.sub(
        r"\.(is_dir|is_file|exists)\(\s*follow_symlinks\s*=\s*(?:True|False)\s*\)",
        r".\1()",
        updated,
    )
    updated = re.sub(
        r",\s*follow_symlinks\s*=\s*(?:True|False)",
        "",
        updated,
    )

    if path.name == "privleapd.py":
        persistent_target = "    for user_uid in PrivleapdGlobal.persistent_uid_list:"
        persistent_guard = f"    if {target_uid} not in PrivleapdGlobal.persistent_uid_list:"
        if persistent_target in updated and persistent_guard not in updated:
            updated = updated.replace(
                persistent_target,
                f"{persistent_guard}\n"
                f"        PrivleapdGlobal.persistent_uid_list.append({target_uid})\n"
                f"{persistent_target}",
                1,
            )

        allowed_guard = f"    if user_uid == {target_uid}:"
        if allowed_guard not in updated:
            updated, count = re.subn(
                r"^(def is_user_allowed\([^)]*\).*:\n)",
                rf"\1    if user_uid == {target_uid}:\n        return True\n",
                updated,
                count=1,
                flags=re.MULTILINE,
            )
            if count != 1:
                raise SystemExit("Не найдено определение is_user_allowed() в privleapd.py")

    if updated != text:
        path.write_text(updated, encoding="utf-8")
        print(f"  patched: {path}")
PYEOF

python3 -m compileall -q /usr/lib/python3/dist-packages/privleap || true

echo "[5/10] Добавление пользователя ${TARGET_USER} (UID ${TARGET_UID}) в группу privleap и правила conf.d..."
if getent group privleap >/dev/null 2>&1; then
    usermod -aG privleap "$TARGET_USER"
fi

python3 - "$TARGET_USER" <<'PYEOF'
import pathlib
import re
import sys

target_user = sys.argv[1]
conf_dir = pathlib.Path("/usr/lib/privleap/conf.d")
if conf_dir.is_dir():
    for path in sorted(conf_dir.glob("*.conf")):
        text = path.read_text(encoding="utf-8")

        def add_user(match: re.Match[str]) -> str:
            prefix, raw_users = match.group(1), match.group(2).strip()
            users = [u.strip() for u in raw_users.split(",") if u.strip()]
            if target_user not in users:
                users.append(target_user)
            return prefix + ",".join(users)

        updated = re.sub(
            r"^(AuthorizedUsers\s*=\s*)(.*)$",
            add_user,
            text,
            flags=re.MULTILINE,
        )
        if updated != text:
            path.write_text(updated, encoding="utf-8")
            print(f"  updated: {path}")
PYEOF

echo "[6/10] Создание обёртки /usr/libexec/anon-gw-anonymizer-config/tor-config-sane..."
mkdir -p /usr/libexec/anon-gw-anonymizer-config
cat <<'EOF' > /usr/libexec/anon-gw-anonymizer-config/tor-config-sane
#!/bin/sh
set -eu
if id debian-tor >/dev/null 2>&1; then
    exec su -s /bin/sh debian-tor -c 'tor --verify-config'
fi
exec tor --verify-config
EOF
chmod 755 /usr/libexec/anon-gw-anonymizer-config/tor-config-sane

if [ -f /usr/libexec/tor-control-panel/tcp-write-torrc ]; then
    sed -i '/chmod 644 \/usr\/local\/etc\/torrc\.d\/40_tor_control_panel\.conf/d' /usr/libexec/tor-control-panel/tcp-write-torrc
fi

echo "[7/10] Создание и подключение /usr/local/etc/torrc.d/40_tor_control_panel.conf..."
mkdir -p /usr/local/etc/torrc.d
chmod 755 /usr/local /usr/local/etc /usr/local/etc/torrc.d
touch /usr/local/etc/torrc.d/40_tor_control_panel.conf
chmod 644 /usr/local/etc/torrc.d/40_tor_control_panel.conf

if [ -f /etc/tor/torrc ]; then
    INCLUDE_LINE='%include /usr/local/etc/torrc.d/40_tor_control_panel.conf'
    grep -qF "$INCLUDE_LINE" /etc/tor/torrc || printf '\n%s\n' "$INCLUDE_LINE" >> /etc/tor/torrc
fi

echo "[8/10] Настройка локального профиля AppArmor system_tor..."
if [ -f /etc/apparmor.d/system_tor ]; then
    mkdir -p /etc/apparmor.d/local
    touch /etc/apparmor.d/local/system_tor
    for rule in '/usr/local/etc/torrc.d/ r,' '/usr/local/etc/torrc.d/** r,'; do
        grep -qF "$rule" /etc/apparmor.d/local/system_tor || echo "$rule" >> /etc/apparmor.d/local/system_tor
    done
    if command -v apparmor_parser >/dev/null 2>&1; then
        apparmor_parser -r /etc/apparmor.d/system_tor
    fi
fi

echo "[9/10] Создание systemd drop-in для прав на 40_tor_control_panel.conf..."
mkdir -p /etc/systemd/system/tor@default.service.d
cat <<'EOF' > /etc/systemd/system/tor@default.service.d/fix-torrc-perms.conf
[Service]
ExecStartPre=+/usr/bin/chmod 755 /usr/local/etc/torrc.d
ExecStartPre=+/usr/bin/chmod 644 /usr/local/etc/torrc.d/40_tor_control_panel.conf
EOF

echo "[10/10] Перезапуск privleapd и tor@default..."
systemctl daemon-reload
systemctl reset-failed privleapd tor@default 2>/dev/null || true
systemctl enable --now privleapd
systemctl restart privleapd
systemctl enable --now tor@default
systemctl restart tor@default

for _ in 1 2 3 4 5; do
    if [ -S "/run/privleapd/comm/${TARGET_UID}" ]; then
        break
    fi
    sleep 0.5
done
ls -la "/run/privleapd/comm/${TARGET_UID}"
echo "Готово. Перелогиньтесь (или выполните newgrp privleap) и запускайте tor-control-panel"
