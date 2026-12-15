#!/bin/sh
# Install JWM/Xorg desktop and common tools on Alpine Linux 3.25.
# Run inside the Alpine VM: doas sh /home/vcore/install_alpine_packages.sh

set -u

LOGIN_USER="vcore"
HOME_DIR="/home/${LOGIN_USER}"
LOG_FILE="/var/log/alpine-package-install.log"

if [ "$(id -u)" -ne 0 ]; then
    echo "Run as root: doas sh $0" >&2
    exit 1
fi

# Keep a copy in vcore's home directory, even if this script was started elsewhere.
SCRIPT_PATH="$(readlink -f "$0" 2>/dev/null || echo "$0")"
mkdir -p "$HOME_DIR"
if [ "$SCRIPT_PATH" != "$HOME_DIR/install_alpine_packages.sh" ]; then
    cp "$SCRIPT_PATH" "$HOME_DIR/install_alpine_packages.sh"
    chmod 0755 "$HOME_DIR/install_alpine_packages.sh"
    chown "$LOGIN_USER" "$HOME_DIR/install_alpine_packages.sh" 2>/dev/null || true
fi

# Ensure the normal Alpine repositories are enabled.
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
        echo "FAILED: ${package} (continuing with the next package)"
    fi
}

# Log to a file while keeping output visible in the terminal.
# The script itself is POSIX sh; use a temporary log and print it at the end.
TMP_LOG="/tmp/alpine-package-install.$$.log"
exec 3>&1 4>&2
exec >> "$TMP_LOG" 2>&1

echo "========== Alpine Linux package installation =========="
echo "Started: $(date)"
echo "Alpine: $(cat /etc/alpine-release 2>/dev/null || echo unknown)"

echo "========== Repository update =========="
if ! apk update; then
    echo "ERROR: apk update failed. Check network and /etc/apk/repositories."
    exec 1>&3 2>&4
    cat "$TMP_LOG"
    cp "$TMP_LOG" "$LOG_FILE"
    exit 1
fi

# Upgrade existing packages, but continue to the install stage if upgrade fails.
echo "========== System upgrade =========="
apk upgrade || echo "WARNING: apk upgrade reported an error; continuing."

echo "========== Desktop and applications =========="
for package in \
    jwm \
    xorg-server xinit xrandr xsetroot \
    xf86-input-libinput xf86-video-vesa mesa \
    git curl firefox mousepad mc pcmanfm openbox \
    qemu-system-x86 qemu-img \
    jgmenu alacritty sudo openssh \
    pipewire wireplumber pipewire-pulse pavucontrol mesa-dri-gallium mesa-gl \
    file-roller screen \
    firefox-langpack-ru qt6-qtwebengine
do
    install_one "$package"
done

echo
echo "========== JWM session configuration =========="
# Create a default X session for startx. Preserve an existing user configuration.
if [ ! -f "$HOME_DIR/.xinitrc" ]; then
    cat > "$HOME_DIR/.xinitrc" <<'XINITRC'
#!/bin/sh
xsetroot -solid '#202020' 2>/dev/null || true
exec jwm
XINITRC
    echo "Created: $HOME_DIR/.xinitrc"
else
    echo "Preserving existing: $HOME_DIR/.xinitrc"
fi
chmod 0755 "$HOME_DIR/.xinitrc"
chown "$LOGIN_USER" "$HOME_DIR/.xinitrc" 2>/dev/null || true

echo
echo "========== OpenRC services =========="
if command -v rc-update >/dev/null 2>&1; then
    rc-update add sshd default 2>/dev/null || true
    rc-service sshd restart 2>/dev/null || rc-service sshd start 2>/dev/null || true
fi

echo
echo "========== Result =========="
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
echo "Script saved to: $HOME_DIR/install_alpine_packages.sh"

[ "$SKIPPED" -eq 0 ]
