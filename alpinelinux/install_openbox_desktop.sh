#!/bin/sh
# Install an Openbox desktop environment on Alpine Linux 3.25.
# Run inside Alpine as root:
#   doas sh /home/vcore/install_openbox_desktop.sh

set -u

LOGIN_USER="vcore"
HOME_DIR="/home/${LOGIN_USER}"
LOG_FILE="/var/log/openbox-desktop-install.log"
TMP_LOG="/tmp/openbox-desktop-install.$$.log"

if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root: doas sh $0" >&2
    exit 1
fi

if ! id "$LOGIN_USER" >/dev/null 2>&1; then
    echo "ERROR: user '$LOGIN_USER' does not exist." >&2
    exit 1
fi

mkdir -p "$HOME_DIR"
chown "$LOGIN_USER" "$HOME_DIR" 2>/dev/null || true

# Keep a copy in the user's home directory, even if launched from elsewhere.
SCRIPT_PATH="$(readlink -f "$0" 2>/dev/null || echo "$0")"
if [ -f "$SCRIPT_PATH" ] && [ "$SCRIPT_PATH" != "$HOME_DIR/install_openbox_desktop.sh" ]; then
    cp "$SCRIPT_PATH" "$HOME_DIR/install_openbox_desktop.sh"
    chmod 0755 "$HOME_DIR/install_openbox_desktop.sh"
    chown "$LOGIN_USER" "$HOME_DIR/install_openbox_desktop.sh" 2>/dev/null || true
fi

# Enable the standard Alpine 3.25 repositories.
if [ -f /etc/alpine-release ] && grep -q '^3\.25' /etc/alpine-release; then
    cat > /etc/apk/repositories <<'REPOS'
https://dl-cdn.alpinelinux.org/alpine/v3.25/main
https://dl-cdn.alpinelinux.org/alpine/v3.25/community
REPOS
fi

FAILED=""
INSTALLED=0
SKIPPED=0

install_one() {
    package="$1"
    echo
    echo "===== Installing: ${package} ====="
    if apk add --no-cache "$package"; then
        INSTALLED=$((INSTALLED + 1))
        echo "OK: ${package}"
    else
        SKIPPED=$((SKIPPED + 1))
        FAILED="${FAILED} ${package}"
        echo "WARNING: ${package} unavailable or failed; continuing."
    fi
}

exec 3>&1 4>&2
exec > "$TMP_LOG" 2>&1

echo "========== Alpine Openbox desktop installation =========="
echo "Started: $(date)"
echo "Alpine: $(cat /etc/alpine-release 2>/dev/null || echo unknown)"

echo
echo "========== Repository update =========="
if ! apk update; then
    echo "ERROR: apk update failed. Check network and /etc/apk/repositories."
    exec 1>&3 2>&4
    cat "$TMP_LOG"
    cp "$TMP_LOG" "$LOG_FILE"
    exit 1
fi

echo
echo "========== System upgrade =========="
apk upgrade || echo "WARNING: apk upgrade reported an error; continuing."

echo
echo "========== Xorg, Openbox and desktop utilities =========="
for package in \
    xorg-server xinit xrandr xsetroot \
    xf86-input-libinput xf86-video-vesa \
    mesa mesa-dri-gallium mesa-gl \
    openbox obconf \
    tint2 rofi \
    pcmanfm lxterminal \
    feh nitrogen lxappearance \
    dbus dbus-x11 \
    xdg-utils shared-mime-info hicolor-icon-theme \
    fontconfig ttf-dejavu \
    file-roller xarchiver \
    firefox firefox-langpack-ru \
    mousepad mc curl git \
    pipewire wireplumber pipewire-pulse pavucontrol
do
    install_one "$package"
done

echo
echo "========== Openbox user configuration =========="
USER_CONFIG="${HOME_DIR}/.config/openbox"
mkdir -p "$USER_CONFIG"

# Keep existing Openbox configuration files. Create a useful default autostart
# only when the user has not already customized one.
if [ ! -f "$USER_CONFIG/autostart" ]; then
    cat > "$USER_CONFIG/autostart" <<'AUTOSTART'
#!/bin/sh

# Desktop background and panel.
xsetroot -solid '#202020' &
(sleep 1; tint2) &

# Desktop wallpaper / icons and file manager desktop.
if command -v pcmanfm >/dev/null 2>&1; then
    pcmanfm --desktop &
fi
AUTOSTART
    echo "Created: $USER_CONFIG/autostart"
else
    echo "Preserving existing: $USER_CONFIG/autostart"
fi

# Configure startx to launch Openbox. Preserve a non-default .xinitrc as backup.
XINITRC="${HOME_DIR}/.xinitrc"
NEW_XINITRC="${HOME_DIR}/.xinitrc.openbox-new"

cat > "$NEW_XINITRC" <<'XINITRC'
#!/bin/sh

# Start a D-Bus session when available, then launch the Openbox desktop.
if command -v dbus-run-session >/dev/null 2>&1; then
    exec dbus-run-session -- openbox-session
fi

exec openbox-session
XINITRC

if [ -f "$XINITRC" ] && ! cmp -s "$XINITRC" "$NEW_XINITRC"; then
    BACKUP="${XINITRC}.backup-$(date +%Y%m%d-%H%M%S)"
    cp "$XINITRC" "$BACKUP"
    echo "Backed up previous .xinitrc to: $BACKUP"
fi

mv "$NEW_XINITRC" "$XINITRC"
chmod 0755 "$XINITRC"
chown "$LOGIN_USER" "$XINITRC" 2>/dev/null || true
chown -R "$LOGIN_USER" "$USER_CONFIG" 2>/dev/null || true

echo
echo "========== OpenRC services =========="
if command -v rc-update >/dev/null 2>&1; then
    # D-Bus is optional; start it at boot if the service exists.
    rc-update add dbus default 2>/dev/null || true
    rc-service dbus start 2>/dev/null || true
    rc-update add sshd default 2>/dev/null || true
    rc-service sshd restart 2>/dev/null || rc-service sshd start 2>/dev/null || true
fi

echo
echo "========== Installation result =========="
echo "Successful package operations: ${INSTALLED}"
echo "Failed/unavailable packages: ${SKIPPED}"
if [ -n "$FAILED" ]; then
    echo "Packages to review:${FAILED}"
else
    echo "All requested packages installed successfully."
fi
echo "Finished: $(date)"

exec 1>&3 2>&4
cat "$TMP_LOG"
cp "$TMP_LOG" "$LOG_FILE"
chown root:root "$LOG_FILE" 2>/dev/null || true
chmod 0644 "$LOG_FILE"
rm -f "$TMP_LOG"

echo
echo "Log saved to: $LOG_FILE"
echo "Installer copied to: $HOME_DIR/install_openbox_desktop.sh"
echo
echo "To start the desktop as ${LOGIN_USER}, log in as that user and run:"
echo "  startx"
