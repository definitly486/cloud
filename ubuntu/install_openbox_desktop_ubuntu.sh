#!/usr/bin/env bash
#
# Install an Openbox + JWM lightweight desktop on Ubuntu.
# Run: sudo bash install_openbox_desktop_ubuntu.sh
#
# Installs Xorg, Openbox/JWM, panel, launcher, file manager and utilities.
# Existing user configuration is backed up rather than overwritten.
#

set -Eeuo pipefail

LOGIN_USER="${SUDO_USER:-${USER:-}}"
[[ -n "$LOGIN_USER" && "$LOGIN_USER" != root ]] || {
    echo "Run this script with sudo from the target user's login: sudo bash $0" >&2
    exit 1
}
id "$LOGIN_USER" >/dev/null 2>&1 || {
    echo "User '$LOGIN_USER' does not exist." >&2
    exit 1
}
HOME_DIR="$(getent passwd "$LOGIN_USER" | cut -d: -f6)"
LOG_FILE="/var/log/openbox-desktop-install.log"
TMP_LOG="$(mktemp /tmp/openbox-desktop-install.XXXXXX.log)"
FAILED=()

exec 3>&1 4>&2
exec > >(tee "$TMP_LOG") 2>&1

finish() {
    local rc=$?
    cp "$TMP_LOG" "$LOG_FILE" 2>/dev/null || true
    chmod 0644 "$LOG_FILE" 2>/dev/null || true
    echo
    echo "Installer log: $LOG_FILE"
    rm -f "$TMP_LOG"
    exit "$rc"
}
trap finish EXIT

echo "========== Ubuntu Openbox / JWM desktop installation =========="
. /etc/os-release
echo "OS: ${PRETTY_NAME:-Ubuntu}"
if [[ "${ID:-}" != ubuntu && ! " ${ID_LIKE:-} " =~ ubuntu ]]; then
    echo "WARNING: this script is designed for Ubuntu; continuing because apt is available."
fi

export DEBIAN_FRONTEND=noninteractive
echo "========== Updating package lists =========="
apt-get update

install_one() {
    local package="$1"
    echo
    echo "===== Installing: $package ====="
    if apt-get install -y "$package"; then
        echo "OK: $package"
    else
        FAILED+=("$package")
        echo "WARNING: package failed: $package (continuing)"
    fi
}

echo "========== Xorg, window managers and desktop utilities =========="
for package in \
    xorg xinit x11-xserver-utils \
    openbox jwm obconf \
    tint2 rofi jgmenu \
    pcmanfm alacritty \
    feh nitrogen lxappearance \
    dbus-x11 xdg-utils shared-mime-info hicolor-icon-theme \
    fonts-dejavu-core file-roller \
    firefox mousepad mc curl git openssh-client openssh-server sudo screen \
    qemu-system-x86 qemu-utils \
    pipewire pipewire-pulse wireplumber pavucontrol \
    qt6-webengine-dev-tools
do
    install_one "$package"
done

echo
echo "========== Openbox user configuration =========="
USER_CONFIG="${HOME_DIR}/.config/openbox"
install -d -o "$LOGIN_USER" -g "$LOGIN_USER" "$USER_CONFIG"

if [[ ! -f "$USER_CONFIG/autostart" ]]; then
    cat > "$USER_CONFIG/autostart" <<'AUTOSTART'
#!/bin/sh
xsetroot -solid '#202020' &
(sleep 1; tint2) &
if command -v pcmanfm >/dev/null 2>&1; then
    pcmanfm --desktop &
fi
AUTOSTART
    echo "Created $USER_CONFIG/autostart"
else
    echo "Preserving existing $USER_CONFIG/autostart"
fi

echo
echo "========== X session configuration =========="
XINITRC="${HOME_DIR}/.xinitrc"
NEW_XINITRC="${HOME_DIR}/.xinitrc.openbox-new"
cat > "$NEW_XINITRC" <<'XINITRC'
#!/bin/sh
if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- openbox-session
fi
exec openbox-session
XINITRC

if [[ -f "$XINITRC" ]] && ! cmp -s "$XINITRC" "$NEW_XINITRC"; then
    backup="${XINITRC}.backup-$(date +%Y%m%d-%H%M%S)"
    cp -a "$XINITRC" "$backup"
    echo "Previous .xinitrc backed up to $backup"
fi
mv "$NEW_XINITRC" "$XINITRC"
chmod 0755 "$XINITRC"
chown "$LOGIN_USER:$LOGIN_USER" "$XINITRC"
chown -R "$LOGIN_USER:$LOGIN_USER" "$USER_CONFIG"

echo
echo "========== Services =========="
systemctl enable --now ssh 2>/dev/null || echo "SSH service not enabled (openssh-server may not have installed)."

echo
echo "========== Installation result =========="
if ((${#FAILED[@]})); then
    printf 'Packages that need review:'
    printf ' %s' "${FAILED[@]}"
    printf '\n'
else
    echo "All requested package installations succeeded."
fi

echo
echo "Desktop configured for user: $LOGIN_USER"
echo "To start Openbox: log in as $LOGIN_USER and run: startx"
echo "To use JWM instead, change the final exec in ~/.xinitrc to: exec jwm"
echo "For an automatic graphical login, configure a display manager separately."
