#!/bin/sh
#
# Alpine Linux JWM Cloud VM for FreeBSD bhyve
# Usage: doas ./install_alpine_jwm.sh create|reset-password|start|stop|restart|status
#
# Uses the official Alpine Linux cloud-init QCOW2 image.
# bhyve fbuf exposes the guest framebuffer over VNC. LPC provides legacy
# keyboard input; xHCI tablet provides synchronized VNC mouse input.
# The downloaded image is SHA512-verified. Existing image/disk files are reused.
#

set -eu

VM_NAME="alpine-jwm"
VM_DIR="/media/vm/alpine-jwm"
VCPUS="2"
MEMORY="2G"
DISK_SIZE="20G"
BRIDGE="bridge0"
TAP="tap11"
VNC_HOST="0.0.0.0"
VNC_PORT="5900"
VNC_WIDTH="1280"
VNC_HEIGHT="800"
LOGIN_USER="vcore"

ALPINE_VERSION="3.25.0"
BASE_URL="https://dl-cdn.alpinelinux.org/alpine/latest-stable/releases/cloud"
IMAGE_NAME="alpine-${ALPINE_VERSION}-x86_64-cloudinit-r0.qcow2"
IMAGE_FILE="$VM_DIR/$IMAGE_NAME"
MANIFEST="$IMAGE_FILE.sha512"
DISK_FILE="$VM_DIR/alpine-jwm.img"
SEED_ISO="$VM_DIR/cloud-init.iso"
USER_DATA="$VM_DIR/user-data"
META_DATA="$VM_DIR/meta-data"
NETWORK_CONFIG="$VM_DIR/network-config"

UEFI_CODE="/usr/local/share/uefi-firmware/BHYVE_UEFI.fd"
UEFI_VARS_TEMPLATE="/usr/local/share/uefi-firmware/BHYVE_UEFI_VARS.fd"
UEFI_VARS="$VM_DIR/BHYVE_UEFI_VARS.fd"

PIDFILE="$VM_DIR/bhyve.pid"
LOGFILE="$VM_DIR/bhyve.log"

# Alpine package names. If a package is unavailable in the selected Alpine
# release/repository, apk reports it; remove or rename that package as needed.
PACKAGES="
jwm
xorg-server
xinit
xrandr
xsetroot
xf86-input-libinput
xf86-video-vesa
mesa
git
curl
firefox
firefox-langpack-ru
mousepad
mc
pcmanfm
qemu-system-x86_64
qemu-img
jgmenu
alacritty
sudo
openssh
pipewire
wireplumber
pipewire-pulse
pavucontrol
file-roller
screen
qt6-qtwebengine
"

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
    for cmd in fetch sha512 awk qemu-img mkisofs openssl ifconfig bhyve bhyvectl daemon; do
        need_command "$cmd"
    done

    [ -r "$UEFI_CODE" ] || die "UEFI firmware not found: $UEFI_CODE"
    [ -r "$UEFI_VARS_TEMPLATE" ] || die "UEFI vars template not found: $UEFI_VARS_TEMPLATE"
}

expected_hash()
{
    awk 'NR == 1 { print $1; exit }' "$MANIFEST"
}

refresh_manifest()
{
    local_tmp="$MANIFEST.download"
    echo "Downloading Alpine Linux SHA512 manifest..."
    fetch -o "$local_tmp" "$BASE_URL/$IMAGE_NAME.sha512" ||
        die "Cannot download Alpine Linux SHA512 manifest"

    hash="$(awk 'NR == 1 { print $1; exit }' "$local_tmp")"
    case "$hash" in
        ''|*[!0-9a-fA-F]*)
            die "Invalid SHA512 manifest: $local_tmp"
            ;;
    esac
    [ "${#hash}" -eq 128 ] || die "Unexpected SHA512 length in manifest"

    mv -f "$local_tmp" "$MANIFEST"
}

verify_image()
{
    expected="$(expected_hash)"
    [ -n "$expected" ] || die "No SHA512 entry for $IMAGE_NAME"

    actual="$(sha512 -q "$IMAGE_FILE")"
    if [ "$actual" != "$expected" ]; then
        echo "Expected: $expected" >&2
        echo "Actual:   $actual" >&2
        die "SHA512 verification failed for $IMAGE_FILE. Image was not deleted or replaced."
    fi

    echo "SHA512 verification passed."
}

download_image_if_missing()
{
    if [ -s "$IMAGE_FILE" ]; then
        echo "Reusing existing image: $IMAGE_FILE"
        return
    fi

    echo "Downloading official Alpine Linux cloud-init image..."
    tmp_image="$IMAGE_FILE.download"
    rm -f "$tmp_image"

    fetch -o "$tmp_image" "$BASE_URL/$IMAGE_NAME" ||
        die "Alpine Linux cloud image download failed"

    expected="$(expected_hash)"
    actual="$(sha512 -q "$tmp_image")"

    if [ -z "$expected" ] || [ "$actual" != "$expected" ]; then
        rm -f "$tmp_image"
        die "Downloaded image failed SHA512 verification; temporary file removed"
    fi

    mv "$tmp_image" "$IMAGE_FILE"
    echo "Alpine Linux cloud image downloaded and verified."
}

prepare_disk()
{
    if [ ! -s "$DISK_FILE" ]; then
        echo "Converting QCOW2 image to raw disk..."
        qemu-img convert -p -f qcow2 -O raw "$IMAGE_FILE" "$DISK_FILE"
    else
        echo "Reusing existing disk: $DISK_FILE"
    fi

    echo "Ensuring virtual disk size is $DISK_SIZE..."
    qemu-img resize "$DISK_FILE" "$DISK_SIZE"
}

prepare_uefi()
{
    if [ ! -s "$UEFI_VARS" ]; then
        echo "Creating VM-specific UEFI variables..."
        cp "$UEFI_VARS_TEMPLATE" "$UEFI_VARS"
    else
        echo "Reusing UEFI variables: $UEFI_VARS"
    fi
}

make_cloud_init()
{
    # Kept compatible with the original VM setup. Change this password after
    # the first login; SSH public-key authentication is preferable.
    VM_PASSWORD="639639"
    PASSWORD_HASH="$(printf '%s' "$VM_PASSWORD" | openssl passwd -6 -stdin)"
    unset VM_PASSWORD

    printf "SSH public key (leave empty to skip): "
    IFS= read -r SSH_KEY

    cat > "$USER_DATA" <<EOF
#cloud-config
hostname: $VM_NAME
manage_etc_hosts: true

users:
  - default
  - name: $LOGIN_USER
    gecos: Alpine Linux User
    groups: [wheel, audio, video, input, disk]
    shell: /bin/ash
    sudo: ALL=(ALL) NOPASSWD:ALL
    lock_passwd: false
    passwd: '$PASSWORD_HASH'
EOF

    if [ -n "$SSH_KEY" ]; then
        cat >> "$USER_DATA" <<EOF
    ssh_authorized_keys:
      - $SSH_KEY
EOF
    fi

    cat >> "$USER_DATA" <<'EOF'

chpasswd:
  expire: false
ssh_pwauth: true

write_files:
  - path: /etc/apk/repositories
    owner: root:root
    permissions: '0644'
    content: |
      https://dl-cdn.alpinelinux.org/alpine/latest-stable/main
      https://dl-cdn.alpinelinux.org/alpine/latest-stable/community

runcmd:
  # Create/configure the account before package installation.
  - |
    set -eu
    if ! id vcore >/dev/null 2>&1; then
      adduser -D -s /bin/ash vcore
    fi
    for group in wheel audio video input disk; do
      addgroup vcore "$group" 2>/dev/null || true
    done
    printf '%s\n' 'vcore:639639' | chpasswd
    install -d -m 0750 /etc/sudoers.d
    printf '%s\n' 'vcore ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/10-vcore
    chmod 0440 /etc/sudoers.d/10-vcore
    passwd -l root || true

  # Configure SSH for password/key login and enable it using OpenRC.
  - |
    set -eu
    if ! grep -q '^[[:space:]]*PasswordAuthentication' /etc/ssh/sshd_config; then
      printf '\nPasswordAuthentication yes\n' >> /etc/ssh/sshd_config
    else
      sed -i 's/^[[:space:]]*PasswordAuthentication.*/PasswordAuthentication yes/' /etc/ssh/sshd_config
    fi
    if ! grep -q '^[[:space:]]*KbdInteractiveAuthentication' /etc/ssh/sshd_config; then
      printf 'KbdInteractiveAuthentication yes\n' >> /etc/ssh/sshd_config
    fi
    ssh-keygen -A
    sshd -t
    rc-update add sshd default
    rc-service sshd restart || rc-service sshd start

  # Install and update the Alpine desktop environment.
  - |
    set -eu
    echo "========== ALPINE LINUX: APK UPDATE =========="
    apk update
    apk upgrade

    echo "========== ALPINE LINUX: INSTALL PACKAGES =========="
    apk add --no-cache \
      jwm \
      xorg-server \
      xinit \
      xrandr \
      xsetroot \
      xf86-input-libinput \
      xf86-video-vesa \
      mesa \
      git \
      curl \
      firefox \
      mousepad \
      mc \
      pcmanfm \
      qemu-system-x86 \
      qemu-img \
      jgmenu \
      alacritty \
      sudo \
      openssh \
      pipewire \
      wireplumber \
      pipewire-pulse \
      pavucontrol \
      file-roller \
      screen

    # Optional packages are installed separately so one unavailable package
    # does not prevent the core desktop from being installed.
    for package in firefox-langpack-ru qt6-qtwebengine; do
      apk add --no-cache "$package" || echo "Optional package unavailable: $package"
    done

    echo "========== ALPINE NETWORK CONFIGURATION =========="
    # Discover the actual virtio NIC name; it may be eth0 or enp0s1.
    NET_IF="$(ip -o link show | awk -F': ' '$2 != "lo" { sub(/@.*/, "", $2); print $2; exit }')"
    if [ -z "$NET_IF" ]; then
      echo "ERROR: no network interface detected"
      ip -br link || true
      exit 1
    fi
    mkdir -p /etc/network
    cat > /etc/network/interfaces <<NETEOF
auto lo
iface lo inet loopback

auto $NET_IF
iface $NET_IF inet dhcp
NETEOF
    rc-update add networking boot
    rc-service networking restart || rc-service networking start
    echo "Configured DHCP on interface: $NET_IF"
    ip -br address || true
    ip route || true

    echo "========== OPENRC SERVICES =========="
    rc-update add sshd default
    rc-service sshd restart || rc-service sshd start

    echo "========== CONFIGURATION CHECK =========="
    visudo -c
    sshd -t

    echo "========== INSTALLATION FINISHED =========="
    echo "User: vcore"
    echo "Password: 639639"
    echo "Cloud-init log: /var/log/cloud-init.log"
EOF

    cat > "$META_DATA" <<EOF
instance-id: ${VM_NAME}-$(date +%Y%m%d%H%M%S)
local-hostname: $VM_NAME
EOF

    write_network_config
    build_seed_iso
}

write_network_config()
{
    # Do not hard-code enp0s1/eth0 or use Netplan v2. With no NoCloud
    # network-config file, cloud-init selects the first usable NIC and
    # requests DHCP. This works with Alpine's ENI/ifupdown-ng renderer.
    rm -f "$NETWORK_CONFIG"
}

build_seed_iso()
{
    echo "Creating cloud-init seed ISO..."
    (
        cd "$VM_DIR"
        mkisofs -quiet -output "$SEED_ISO" -volid cidata -joliet -rock \
            user-data meta-data
    )
    echo "Cloud-init seed created (user-data + meta-data; DHCP auto-detection enabled): $SEED_ISO"
}

create_vm()
{
    mkdir -p "$VM_DIR"

    refresh_manifest
    download_image_if_missing
    verify_image
    prepare_disk
    prepare_uefi

    if [ ! -s "$SEED_ISO" ]; then
        make_cloud_init
    else
        echo "Existing cloud-init ISO found: $SEED_ISO"
        printf "Recreate cloud-init data (updates password/packages)? [y/N] "
        IFS= read -r answer
        case "$answer" in
            y|Y|yes|YES)
                make_cloud_init
                ;;
            *)
                [ -s "$USER_DATA" ] || die "Missing $USER_DATA; cannot rebuild cloud-init ISO safely."
                [ -s "$META_DATA" ] || die "Missing $META_DATA; cannot rebuild cloud-init ISO safely."
                write_network_config
                build_seed_iso
                ;;
        esac
    fi

    echo
    echo "Alpine Linux VM files are prepared in $VM_DIR"
    echo "Run: doas $0 start"
}

reset_password_seed()
{
    if vm_running; then
        die "Stop the VM first: doas $0 stop"
    fi

    mkdir -p "$VM_DIR"
    cat > "$USER_DATA" <<'EOF'
#cloud-config
hostname: alpine-jwm
ssh_pwauth: true
runcmd:
  - |
    set -eu
    if ! id vcore >/dev/null 2>&1; then
      adduser -D -s /bin/ash vcore
    fi
    for group in wheel audio video input disk; do
      addgroup vcore "$group" 2>/dev/null || true
    done
    printf '%s\n' 'vcore:639639' | chpasswd
    install -d -m 0750 /etc/sudoers.d
    printf '%s\n' 'vcore ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/10-vcore
    chmod 0440 /etc/sudoers.d/10-vcore
    passwd -l root || true
    ssh-keygen -A
    rc-update add sshd default
    sshd -t
    rc-service sshd restart || rc-service sshd start
EOF

    cat > "$META_DATA" <<EOF
instance-id: ${VM_NAME}-password-recovery-$(date +%Y%m%d%H%M%S)
local-hostname: $VM_NAME
EOF
    write_network_config
    build_seed_iso
    echo "Recovery cloud-init ISO created. Start the VM with: doas $0 start"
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

vm_running()
{
    bhyvectl --vm="$VM_NAME" --get-stats >/dev/null 2>&1
}

start_vm()
{
    [ -s "$DISK_FILE" ] || die "Disk not found. Run '$0 create' first."
    [ -s "$SEED_ISO" ] || die "Cloud-init ISO not found. Run '$0 create' first."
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
        -s 3,ahci-cd,"$SEED_ISO" \
        -s 4,fbuf,tcp="$VNC_HOST:$VNC_PORT",w="$VNC_WIDTH",h="$VNC_HEIGHT" \
        -s 5,xhci,tablet \
        -s 31,lpc \
        -l bootrom,"$UEFI_CODE","$UEFI_VARS" \
        "$VM_NAME"

    sleep 1
    if vm_running; then
        echo "VM $VM_NAME started."
        echo "VNC: $VNC_HOST:$VNC_PORT (${VNC_WIDTH}x${VNC_HEIGHT})"
        echo "Connect with a VNC client to the FreeBSD host address on TCP port $VNC_PORT."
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

status_vm()
{
    if vm_running; then
        echo "VM $VM_NAME: RUNNING"
    else
        echo "VM $VM_NAME: STOPPED"
    fi

    [ ! -s "$IMAGE_FILE" ] || echo "Image: $IMAGE_FILE"
    [ ! -s "$DISK_FILE" ] || echo "Disk:  $DISK_FILE"
    [ ! -s "$SEED_ISO" ] || echo "Seed:  $SEED_ISO"
    echo "VNC:   $VNC_HOST:$VNC_PORT (${VNC_WIDTH}x${VNC_HEIGHT})"
}

usage()
{
    echo "Usage: doas $0 {create|reset-password|start|stop|restart|status}"
}

main()
{
    need_root "$@"
    check_tools

    command="${1:-}"
    case "$command" in
        create)         create_vm ;;
        reset-password) reset_password_seed ;;
        start)          start_vm ;;
        stop)           stop_vm ;;
        restart)        stop_vm; start_vm ;;
        status)         status_vm ;;
        *)              usage; exit 2 ;;
    esac
}

main "$@"
