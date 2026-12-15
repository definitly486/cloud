#!/bin/sh
#
# Void Linux (glibc) JWM VM for FreeBSD bhyve
# Usage: doas ./install_void_jwm.sh create|recreate|start|stop|restart|status
#
# create prepares a blank disk and boots the official Void live installer.
# Install Void manually from the VNC console with void-installer. After the
# installation, stop the VM and run "start" again; remove the installer ISO
# from the CD-ROM configuration below if you want to boot from disk only.
#
# The guest desktop helper is written to VM_DIR/install_void_jwm_guest.sh.
#

set -eu

VM_NAME="void-jwm"
VM_DIR="/media/vm/void-jwm"
VCPUS="2"
MEMORY="2G"
DISK_SIZE="20G"
BRIDGE="bridge0"
TAP="tap11"
VNC_HOST="0.0.0.0"
VNC_PORT="5900"
VNC_WIDTH="1280"
VNC_HEIGHT="800"

# Official Void x86_64 glibc base live installer.
VOID_BASE_URL="https://repo-default.voidlinux.org/live/current"
IMAGE_NAME="void-live-x86_64-20250202-base.iso"
IMAGE_FILE="$VM_DIR/$IMAGE_NAME"
CHECKSUMS="$VM_DIR/sha256sum.txt"
DISK_FILE="$VM_DIR/void-jwm.img"

UEFI_CODE="/usr/local/share/uefi-firmware/BHYVE_UEFI.fd"
UEFI_VARS_TEMPLATE="/usr/local/share/uefi-firmware/BHYVE_UEFI_VARS.fd"
UEFI_VARS="$VM_DIR/BHYVE_UEFI_VARS.fd"

PIDFILE="$VM_DIR/bhyve.pid"
LOGFILE="$VM_DIR/bhyve.log"

die()
{
    echo "ERROR: $*" >&2
    exit 1
}

need_root()
{
    [ "$(id -u)" -eq 0 ] || die "Run as root: doas $0 $*"
}

need_command()
{
    command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

check_tools()
{
    for cmd in fetch sha256 awk qemu-img mkisofs ifconfig bhyve bhyvectl daemon truncate; do
        need_command "$cmd"
    done
    [ -r "$UEFI_CODE" ] || die "UEFI firmware not found: $UEFI_CODE"
    [ -r "$UEFI_VARS_TEMPLATE" ] || die "UEFI vars template not found: $UEFI_VARS_TEMPLATE"
}

expected_hash()
{
    awk -v file="$IMAGE_NAME" '$0 ~ "\(" file "\)" { print $NF; exit }' "$CHECKSUMS"
}

download_installer()
{
    mkdir -p "$VM_DIR"

    echo "Downloading official Void checksum list..."
    fetch -o "$CHECKSUMS.download" "$VOID_BASE_URL/sha256sum.txt" ||
        die "Cannot download Void checksum list"
    mv -f "$CHECKSUMS.download" "$CHECKSUMS"

    expected="$(expected_hash)"
    [ -n "$expected" ] || die "No SHA256 checksum entry for $IMAGE_NAME"

    if [ ! -s "$IMAGE_FILE" ]; then
        echo "Downloading Void Linux live installer..."
        fetch -o "$IMAGE_FILE.download" "$VOID_BASE_URL/$IMAGE_NAME" ||
            die "Void Linux ISO download failed"
        mv -f "$IMAGE_FILE.download" "$IMAGE_FILE"
    fi

    actual="$(sha256 -q "$IMAGE_FILE")"
    if [ "$actual" != "$expected" ]; then
        echo "Expected: $expected" >&2
        echo "Actual:   $actual" >&2
        rm -f "$IMAGE_FILE"
        die "SHA256 verification failed; downloaded ISO was removed"
    fi
    echo "Void ISO SHA256 verification passed."
}

prepare_disk()
{
    if [ ! -s "$DISK_FILE" ]; then
        echo "Creating blank $DISK_SIZE virtual disk..."
        qemu-img create -f raw "$DISK_FILE" "$DISK_SIZE"
    else
        echo "Reusing existing disk: $DISK_FILE"
    fi
}

prepare_uefi()
{
    if [ ! -s "$UEFI_VARS" ]; then
        echo "Creating VM-specific UEFI variables..."
        cp "$UEFI_VARS_TEMPLATE" "$UEFI_VARS"
    fi
}

write_guest_helper()
{
    cat > "$VM_DIR/install_void_jwm_guest.sh" <<'GUEST_EOF'
#!/bin/sh
# Run as root inside the installed Void Linux guest.
set -eu

echo "Updating Void Linux..."
xbps-install -Syu

PACKAGES="
jwm
xorg-minimal
xorg-input-drivers
xf86-video-vesa
mesa-dri
xinit
xrandr
xsetroot
git
curl
firefox
firefox-i18n-ru
mousepad
mc
pcmanfm
qemu
jgmenu
alacritty
sudo
openssh
dbus
elogind
polkit
dhcpcd
pipewire
wireplumber
pavucontrol
file-roller
screen
"

FAILED=""
for package in $PACKAGES; do
    echo "Installing: $package"
    if xbps-install -y "$package"; then
        :
    else
        echo "Package unavailable or installation failed: $package"
        FAILED="$FAILED $package"
    fi
done

if ! id vcore >/dev/null 2>&1; then
    useradd -m -G wheel,audio,video,input,storage -s /bin/bash vcore
    echo "Set a password for vcore:"
    passwd vcore
else
    usermod -aG wheel,audio,video,input,storage vcore || true
fi

install -d -m 0750 /etc/sudoers.d
printf '%s\n' '%wheel ALL=(ALL:ALL) ALL' > /etc/sudoers.d/10-wheel
chmod 0440 /etc/sudoers.d/10-wheel
visudo -c

# Void uses runit. Enable services by linking them into /var/service.
for service in dbus elogind dhcpcd sshd; do
    if [ -d "/etc/sv/$service" ]; then
        ln -sfn "/etc/sv/$service" "/var/service/$service"
    fi
done

# Start JWM with startx for the vcore account.
install -d -o vcore -g vcore /home/vcore
cat > /home/vcore/.xinitrc <<'XINIT_EOF'
#!/bin/sh
exec jwm
XINIT_EOF
chown vcore:vcore /home/vcore/.xinitrc
chmod 0755 /home/vcore/.xinitrc

echo
echo "Void guest setup finished."
echo "Log in as vcore and run: startx"
if [ -n "$FAILED" ]; then
    echo "Packages requiring attention:$FAILED"
fi
GUEST_EOF
    chmod 0755 "$VM_DIR/install_void_jwm_guest.sh"
    echo "Guest setup helper created: $VM_DIR/install_void_jwm_guest.sh"
}

create_vm()
{
    mkdir -p "$VM_DIR"
    download_installer
    prepare_disk
    prepare_uefi
    write_guest_helper

    echo
    echo "Void Linux installer and blank VM disk are ready."
    echo "Start the VM and install Void from the VNC console:"
    echo "  doas $0 start"
    echo
    echo "In the live system:"
    echo "  1. Log in as root (password: voidlinux)."
    echo "  2. Run: void-installer"
    echo "  3. Select the 20G virtio disk, configure GPT/EFI, root filesystem,"
    echo "     hostname, user, network (DHCP), and install GRUB for UEFI."
    echo "  4. After installation, shut down the guest."
    echo
    echo "Then transfer and run the guest helper:"
    echo "  scp $VM_DIR/install_void_jwm_guest.sh vcore@GUEST_IP:/home/vcore/"
    echo "  ssh vcore@GUEST_IP 'sudo sh /home/vcore/install_void_jwm_guest.sh'"
}

vm_running()
{
    bhyvectl --vm="$VM_NAME" --get-stats >/dev/null 2>&1
}

setup_network()
{
    if ! ifconfig "$BRIDGE" >/dev/null 2>&1; then
        die "Bridge interface $BRIDGE does not exist"
    fi

    if ! ifconfig "$TAP" >/dev/null 2>&1; then
        echo "Creating TAP interface $TAP..."
        ifconfig "$TAP" create
    fi

    if ! ifconfig "$BRIDGE" | grep -q "[[:space:]]$TAP"; then
        echo "Adding $TAP to $BRIDGE..."
        ifconfig "$BRIDGE" addm "$TAP"
    fi
    ifconfig "$TAP" up
}

start_vm()
{
    [ -s "$DISK_FILE" ] || die "Disk not found. Run '$0 create' first."
    [ -s "$IMAGE_FILE" ] || die "Installer ISO not found. Run '$0 create' first."
    [ -s "$UEFI_VARS" ] || die "UEFI vars not found. Run '$0 create' first."

    if vm_running; then
        echo "VM $VM_NAME is already running."
        return
    fi

    setup_network
    rm -f "$PIDFILE"

    echo "Starting bhyve VM: $VM_NAME"
    daemon -p "$PIDFILE" -o "$LOGFILE" bhyve \
        -c "$VCPUS" \
        -m "$MEMORY" \
        -A -H -P \
        -s 0,hostbridge \
        -s 1,virtio-net,"$TAP" \
        -s 2,virtio-blk,"$DISK_FILE" \
        -s 3,ahci-cd,"$IMAGE_FILE" \
        -s 4,fbuf,tcp="$VNC_HOST:$VNC_PORT",w="$VNC_WIDTH",h="$VNC_HEIGHT" \
        -s 5,xhci,tablet \
        -s 31,lpc \
        -l bootrom,"$UEFI_CODE","$UEFI_VARS" \
        "$VM_NAME"

    sleep 1
    if vm_running; then
        echo "VM $VM_NAME started."
        echo "VNC: $VNC_HOST:$VNC_PORT (${VNC_WIDTH}x${VNC_HEIGHT})"
        echo "bhyve log: $LOGFILE"
    else
        echo "VM did not start. Check: $LOGFILE" >&2
        [ ! -f "$LOGFILE" ] || tail -40 "$LOGFILE" >&2
        return 1
    fi
}

stop_vm()
{
    if vm_running; then
        echo "Stopping VM $VM_NAME..."
        bhyvectl --vm="$VM_NAME" --destroy
    else
        echo "VM $VM_NAME is not running."
    fi
    rm -f "$PIDFILE"
}

recreate_vm()
{
    printf "This replaces the guest disk. A backup will be kept. Continue? [y/N] "
    IFS= read -r answer
    case "$answer" in
        y|Y|yes|YES) ;;
        *) echo "Recreation cancelled."; return 0 ;;
    esac

    if vm_running; then
        stop_vm
    fi

    mkdir -p "$VM_DIR"
    backup_dir="$VM_DIR/backup-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$backup_dir"
    [ ! -s "$DISK_FILE" ] || cp -p "$DISK_FILE" "$backup_dir/"
    [ ! -s "$UEFI_VARS" ] || cp -p "$UEFI_VARS" "$backup_dir/"
    echo "Backup: $backup_dir"

    rm -f "$DISK_FILE" "$UEFI_VARS"
    create_vm
}

status_vm()
{
    if vm_running; then
        echo "VM $VM_NAME: RUNNING"
    else
        echo "VM $VM_NAME: STOPPED"
    fi
    [ ! -s "$IMAGE_FILE" ] || echo "Installer: $IMAGE_FILE"
    [ ! -s "$DISK_FILE" ] || echo "Disk:      $DISK_FILE"
    [ ! -s "$UEFI_VARS" ] || echo "UEFI vars: $UEFI_VARS"
    echo "VNC:       $VNC_HOST:$VNC_PORT (${VNC_WIDTH}x${VNC_HEIGHT})"
}

usage()
{
    echo "Usage: doas $0 {create|recreate|start|stop|restart|status}"
}

main()
{
    need_root "$@"
    check_tools

    case "${1:-}" in
        create)   create_vm ;;
        recreate) recreate_vm ;;
        start)    start_vm ;;
        stop)     stop_vm ;;
        restart)  stop_vm; start_vm ;;
        status)   status_vm ;;
        *)        usage; exit 2 ;;
    esac
}

main "$@"
