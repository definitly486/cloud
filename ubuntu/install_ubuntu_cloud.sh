#!/bin/sh
#
# Ubuntu Server Cloud VM for FreeBSD bhyve
# Usage: doas ./install_ubuntu_cloud.sh create|start|stop|restart|status|reset-password
#
# Uses the official Ubuntu 24.04 LTS (Noble) cloud image with cloud-init.
# Existing image and disk files are reused; the image is SHA256-verified.
#

set -eu

VM_NAME="ubuntu-cloud"
VM_DIR="/media/vm/ubuntu-cloud"
VCPUS="2"
MEMORY="2G"
DISK_SIZE="20G"
BRIDGE="bridge0"
TAP="tap11"
LOGIN_USER="vcore"

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
OPENBOX_SCRIPT="$SCRIPT_DIR/install_openbox_desktop_ubuntu.sh"

BASE_URL="https://cloud-images.ubuntu.com/noble/current"
IMAGE_NAME="noble-server-cloudimg-amd64.img"
IMAGE_FILE="$VM_DIR/$IMAGE_NAME"
MANIFEST="$VM_DIR/SHA256SUMS"
DISK_FILE="$VM_DIR/ubuntu-cloud.img"
SEED_ISO="$VM_DIR/cloud-init.iso"
USER_DATA="$VM_DIR/user-data"
META_DATA="$VM_DIR/meta-data"
NETWORK_CONFIG="$VM_DIR/network-config"

UEFI_CODE="/usr/local/share/uefi-firmware/BHYVE_UEFI.fd"
UEFI_VARS_TEMPLATE="/usr/local/share/uefi-firmware/BHYVE_UEFI_VARS.fd"
UEFI_VARS="$VM_DIR/BHYVE_UEFI_VARS.fd"

PIDFILE="$VM_DIR/bhyve.pid"
LOGFILE="$VM_DIR/bhyve.log"

# Ubuntu package names corresponding to the original lightweight desktop setup.
PACKAGES="
jwm
xorg
xinit
x11-xserver-utils
x11-utils
git
curl
firefox
firefox-locale-ru
mousepad
mc
pcmanfm
qemu-system-x86
qemu-utils
jgmenu
alacritty
sudo
openssh-server
pipewire
wireplumber
pipewire-audio
pasystray
pavucontrol
file-roller
screen
qt6-webengine-dev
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
    for cmd in fetch sha256 awk qemu-img mkisofs openssl ifconfig bhyve bhyvectl daemon; do
        need_command "$cmd"
    done

    [ -r "$UEFI_CODE" ] || die "UEFI firmware not found: $UEFI_CODE"
    [ -r "$UEFI_VARS_TEMPLATE" ] || die "UEFI vars template not found: $UEFI_VARS_TEMPLATE"
}

expected_hash()
{
    awk -v file="$IMAGE_NAME" '$2 == file || $2 == "*" file { print $1; exit }' "$MANIFEST"
}

refresh_manifest()
{
    local_tmp="$MANIFEST.download"
    echo "Updating Ubuntu SHA256 manifest..."
    fetch -o "$local_tmp" "$BASE_URL/SHA256SUMS" ||
        die "Cannot download Ubuntu SHA256SUMS"

    hash="$(awk -v file="$IMAGE_NAME" '$2 == file || $2 == "*" file { print $1; exit }' "$local_tmp")"
    case "$hash" in
        ''|*[!0-9a-fA-F]*)
            die "No valid SHA256 entry for $IMAGE_NAME in Ubuntu manifest"
            ;;
    esac
    [ "${#hash}" -eq 64 ] || die "Unexpected SHA256 length in Ubuntu manifest"

    mv -f "$local_tmp" "$MANIFEST"
}

verify_image()
{
    expected="$(expected_hash)"
    [ -n "$expected" ] || die "No SHA256 entry for $IMAGE_NAME"

    actual="$(sha256 -q "$IMAGE_FILE")"
    if [ "$actual" != "$expected" ]; then
        echo "Expected: $expected" >&2
        echo "Actual:   $actual" >&2
        die "SHA256 verification failed for $IMAGE_FILE. Image was not deleted or replaced."
    fi

    echo "SHA256 verification passed."
}

download_image_if_missing()
{
    if [ -s "$IMAGE_FILE" ]; then
        echo "Reusing existing image: $IMAGE_FILE"
        return
    fi

    echo "Downloading official Ubuntu 24.04 LTS cloud image..."
    tmp_image="$IMAGE_FILE.download"
    rm -f "$tmp_image"

    fetch -o "$tmp_image" "$BASE_URL/$IMAGE_NAME" ||
        die "Ubuntu cloud image download failed"

    expected="$(expected_hash)"
    actual="$(sha256 -q "$tmp_image")"

    if [ -z "$expected" ] || [ "$actual" != "$expected" ]; then
        rm -f "$tmp_image"
        die "Downloaded image failed SHA256 verification; temporary file removed"
    fi

    mv "$tmp_image" "$IMAGE_FILE"
    echo "Ubuntu cloud image downloaded and verified."
}

prepare_disk()
{
    if [ ! -s "$DISK_FILE" ]; then
        echo "Converting Ubuntu cloud image to raw disk..."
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
    printf "Password for %s (will not be displayed): " "$LOGIN_USER"
    stty -echo
    IFS= read -r VM_PASSWORD
    stty echo
    printf '\n'
    [ -n "$VM_PASSWORD" ] || die "Password cannot be empty"

    PASSWORD_HASH="$(printf '%s' "$VM_PASSWORD" | openssl passwd -6 -stdin)"
    unset VM_PASSWORD

    printf "SSH public key (leave empty to skip): "
    IFS= read -r SSH_KEY

    cat > "$USER_DATA" <<EOF
#cloud-config
hostname: $VM_NAME
manage_etc_hosts: true

output:
  all: "| tee -a /var/log/cloud-init-output.log"

users:
  - default
  - name: $LOGIN_USER
    gecos: Ubuntu Cloud User
    groups: [sudo, audio, video, plugdev]
    shell: /bin/bash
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

    [ -f "$OPENBOX_SCRIPT" ] || die "Required script not found beside installer: $OPENBOX_SCRIPT"

    cat >> "$USER_DATA" <<'EOF'
chpasswd:
  expire: false
ssh_pwauth: true

write_files:
  - path: /etc/ssh/sshd_config.d/10-vcore-password.conf
    owner: root:root
    permissions: '0600'
    content: |
      PasswordAuthentication yes
      KbdInteractiveAuthentication yes
EOF

    cat >> "$USER_DATA" <<EOF
  - path: /var/tmp/install_openbox_desktop_ubuntu.sh
    owner: root:root
    permissions: '0600'
    encoding: b64
    content: |
EOF
    base64 < "$OPENBOX_SCRIPT" | sed 's/^/      /' >> "$USER_DATA"

    cat >> "$USER_DATA" <<'EOF'

runcmd:
  - |
    set -eu
    if ! id vcore >/dev/null 2>&1; then
      useradd --create-home --shell /bin/bash vcore
    fi
    usermod -aG sudo,audio,video,plugdev vcore
    install -o vcore -g vcore -m 0755 /var/tmp/install_openbox_desktop_ubuntu.sh /home/vcore/install_openbox_desktop_ubuntu.sh
    rm -f /var/tmp/install_openbox_desktop_ubuntu.sh
    install -d -m 0750 /etc/sudoers.d
    printf '%s\n' 'vcore ALL=(ALL:ALL) NOPASSWD: ALL' > /etc/sudoers.d/10-vcore
    chmod 0440 /etc/sudoers.d/10-vcore
    visudo -c
    passwd -l root || true

  - |
    set -eu
    export DEBIAN_FRONTEND=noninteractive
    export NEEDRESTART_MODE=a

    echo
    echo "========== UBUNTU: НАСТРОЙКА РОССИЙСКОГО ЗЕРКАЛА APT =========="
    if [ -f /etc/apt/sources.list.d/ubuntu.sources ]; then
      cp -a /etc/apt/sources.list.d/ubuntu.sources /etc/apt/sources.list.d/ubuntu.sources.bak
    fi
    cat > /etc/apt/sources.list.d/ubuntu.sources <<'APT_SOURCES'
Types: deb
URIs: https://mirror.yandex.ru/ubuntu/
Suites: noble noble-updates noble-backports noble-security
Components: main restricted universe multiverse
Signed-By: /usr/share/keyrings/ubuntu-archive-keyring.gpg
APT_SOURCES
    if [ -f /etc/apt/sources.list ]; then
      : > /etc/apt/sources.list
    fi

    echo
    echo "========== UBUNTU: ОБНОВЛЕНИЕ СПИСКА ПАКЕТОВ =========="
    apt-get update

    echo
    echo "========== UBUNTU: ОБНОВЛЕНИЕ СИСТЕМЫ =========="
    apt-get -y full-upgrade

    echo
    echo "========== UBUNTU: УСТАНОВКА ПАКЕТОВ =========="
EOF

    printf '    apt-get install -y' >> "$USER_DATA"
    for package in $PACKAGES; do
        printf ' \\\n      %s' "$package" >> "$USER_DATA"
    done
    printf '\n' >> "$USER_DATA"

    cat >> "$USER_DATA" <<'EOF'

    echo
    echo "========== ПРОВЕРКА SUDOERS И БЛОКИРОВКА ROOT =========="
    visudo -c
    passwd -l root || true

    echo
    echo "========== НАСТРОЙКА И ВКЛЮЧЕНИЕ SSH =========="
    sshd -t
    systemctl enable --now ssh
    systemctl restart ssh

    echo
    echo "========== УСТАНОВКА ЗАВЕРШЕНА =========="
    echo "Пользователь: vcore"
    echo "Журнал: /var/log/cloud-init-output.log"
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
    # First virtio-net device is expected to appear as enp0s1.
    cat > "$NETWORK_CONFIG" <<EOF
version: 2
ethernets:
  enp0s1:
    dhcp4: true
    dhcp6: true
EOF
}

build_seed_iso()
{
    echo "Creating cloud-init seed ISO..."
    (
        cd "$VM_DIR"
        mkisofs -quiet -output "$SEED_ISO" -volid cidata -joliet -rock \
            user-data meta-data network-config
    )
    echo "Cloud-init seed created: $SEED_ISO"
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
    echo "Ubuntu Cloud VM files are prepared in $VM_DIR"
    echo "Run: doas $0 start"
}

reset_password_seed()
{
    if vm_running; then
        die "Stop the VM first: doas $0 stop"
    fi

    mkdir -p "$VM_DIR"
    printf "New password for %s (will not be displayed): " "$LOGIN_USER"
    stty -echo
    IFS= read -r VM_PASSWORD
    stty echo
    printf '\n'
    [ -n "$VM_PASSWORD" ] || die "Password cannot be empty"
    PASSWORD_HASH="$(printf '%s' "$VM_PASSWORD" | openssl passwd -6 -stdin)"
    unset VM_PASSWORD

    cat > "$USER_DATA" <<EOF
#cloud-config
hostname: $VM_NAME
ssh_pwauth: true
users:
  - default
  - name: $LOGIN_USER
    groups: [sudo, audio, video, plugdev]
    shell: /bin/bash
    sudo: ALL=(ALL) NOPASSWD:ALL
    lock_passwd: false
    passwd: '$PASSWORD_HASH'
write_files:
  - path: /etc/ssh/sshd_config.d/10-vcore-password.conf
    owner: root:root
    permissions: '0600'
    content: |
      PasswordAuthentication yes
      KbdInteractiveAuthentication yes
runcmd:
  - |
    set -eu
    usermod -aG sudo,audio,video,plugdev vcore
    printf '%s\n' 'vcore ALL=(ALL:ALL) NOPASSWD: ALL' > /etc/sudoers.d/10-vcore
    chmod 0440 /etc/sudoers.d/10-vcore
    systemctl enable --now ssh
    sshd -t
    systemctl restart ssh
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
        -l bootrom,"$UEFI_CODE","$UEFI_VARS" \
        -l com1,stdio \
        "$VM_NAME"

    sleep 1
    if vm_running; then
        echo "VM $VM_NAME started."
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
