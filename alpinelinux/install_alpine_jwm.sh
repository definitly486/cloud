#!/bin/sh
#
# Alpine Linux JWM Cloud VM for FreeBSD bhyve
# Usage: doas ./install_alpine_jwm.sh create|recreate|reset-password|start|stop|restart|status
#
# Uses the official Alpine Linux cloud-init QCOW2 image.
# bhyve fbuf exposes the guest framebuffer over VNC. LPC provides legacy
# keyboard input; xHCI tablet provides synchronized VNC mouse input.
# The downloaded image is SHA512-verified. "recreate" backs up and replaces the guest disk.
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

# The package installer must sit next to this VM installer on FreeBSD.
SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PACKAGE_SCRIPT="$SCRIPT_DIR/install_alpine_packages.sh"
OPENBOX_SCRIPT="$SCRIPT_DIR/install_openbox_desktop.sh"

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
    cat > "$USER_DATA" <<EOF
#cloud-config
hostname: $VM_NAME
manage_etc_hosts: true

users:
  - default
EOF

    cat >> "$USER_DATA" <<'EOF'

# Must be a top-level cloud-init key.
ssh_pwauth: true

chpasswd:
  expire: false

write_files:
  - path: /etc/apk/repositories
    owner: root:root
    permissions: '0644'
    content: |
      https://dl-cdn.alpinelinux.org/alpine/latest-stable/main
      https://dl-cdn.alpinelinux.org/alpine/latest-stable/community
  - path: /home/vcore/install_alpine_packages.sh
    owner: root:root
    permissions: '0644'
    encoding: b64
    content: |
      __PACKAGE_SCRIPT_BASE64__
  - path: /home/vcore/install_openbox_desktop.sh
    owner: root:root
    permissions: '0644'
    encoding: b64
    content: |
      __OPENBOX_SCRIPT_BASE64__
runcmd:
  # Original, simple Alpine SSH setup: create the user with adduser,
  # set its password with chpasswd, install OpenSSH and enable the OpenRC service.
  - |
    set -eu
    exec >> /var/log/alpine-ssh-setup.log 2>&1
    trap 'rc=$?; echo "SSH setup failed at line $LINENO (exit $rc)"' EXIT
    echo "===== SSH setup started: $(date) ====="
    if ! id vcore >/dev/null 2>&1; then
      adduser -D -s /bin/ash vcore
    fi
    for group in wheel audio video input disk; do
      addgroup vcore "$group" 2>/dev/null || true
    done
    printf '%s\n' 'vcore:639639' | chpasswd
    if command -v usermod >/dev/null 2>&1; then
      usermod -s /bin/ash vcore || true
    fi
    passwd -u vcore || true
    install -d -m 0750 /etc/sudoers.d
    printf '%s\n' 'vcore ALL=(ALL) NOPASSWD: ALL' > /etc/sudoers.d/10-vcore
    chmod 0440 /etc/sudoers.d/10-vcore
    install -d -m 0750 -o vcore -g vcore /home/vcore
    if [ -f /home/vcore/install_alpine_packages.sh ]; then
      chown vcore:vcore /home/vcore/install_alpine_packages.sh
      chmod 0755 /home/vcore/install_alpine_packages.sh
    fi
    if [ -f /home/vcore/install_openbox_desktop.sh ]; then
      chown vcore:vcore /home/vcore/install_openbox_desktop.sh
      chmod 0755 /home/vcore/install_openbox_desktop.sh
    fi
    passwd -l root || true

    apk add --no-cache openssh
    ssh-keygen -A

    # Use an explicit, minimal SSH policy. The base cloud image may include
    # Match/Include rules that disable password login for this account; merely
    # prepending one directive is not sufficient in that case.
        cat > /etc/ssh/sshd_config <<'SSHD_EOF'
    Port 22
    AddressFamily any
    ListenAddress 0.0.0.0
    HostKey /etc/ssh/ssh_host_ed25519_key
    HostKey /etc/ssh/ssh_host_rsa_key
    PubkeyAuthentication yes
    PasswordAuthentication yes
    KbdInteractiveAuthentication no
    PermitEmptyPasswords no
    PermitRootLogin no
    UseDNS no
    AllowUsers vcore
    SSHD_EOF
    rc-update add sshd default
    sshd -t -f /etc/ssh/sshd_config
    EFFECTIVE_SSH="$(sshd -T -f /etc/ssh/sshd_config -C user=vcore,host=localhost,addr=127.0.0.1)"
    printf '%s\n' "$EFFECTIVE_SSH" | grep -q '^passwordauthentication yes$'
    printf '%s\n' "$EFFECTIVE_SSH" | grep -q '^kbdinteractiveauthentication no$'
    echo "Effective SSH authentication settings:"
    printf '%s\n' "$EFFECTIVE_SSH" | grep -Ei '^(passwordauthentication|kbdinteractiveauthentication|pubkeyauthentication|allowusers) '
    rc-service sshd restart || rc-service sshd start
    rc-service sshd status
    echo "===== SSH setup completed: $(date) ====="

  # Install and update the Alpine desktop environment.
  - |
    set -eu
    echo "========== ALPINE LINUX: APK UPDATE =========="
    apk update
    apk upgrade

    echo "========== ALPINE LINUX: INSTALL PACKAGES =========="
    # Install packages one by one: a missing package must not abort the
    # remaining desktop setup. Keep a report of anything unavailable.
    FAILED_PACKAGES=""
    for package in \
      jwm xorg-server xinit xrandr xsetroot \
      xf86-input-libinput xf86-video-vesa mesa \
      git curl firefox mousepad mc pcmanfm \
      qemu-system-x86_64 qemu-img jgmenu alacritty sudo openssh \
      pipewire wireplumber pipewire-pulse pavucontrol file-roller screen \
      firefox-langpack-ru qt6-qtwebengine
    do
      echo "Installing package: $package"
      if apk add --no-cache "$package"; then
        echo "Installed: $package"
      else
        echo "PACKAGE INSTALL FAILED: $package"
        FAILED_PACKAGES="$FAILED_PACKAGES $package"
      fi
    done
    if [ -n "$FAILED_PACKAGES" ]; then
      echo "Packages not installed:$FAILED_PACKAGES"
    else
      echo "All requested packages installed."
    fi

    # Validate SSH after package updates. Keep the custom config created above.
    sshd -t -f /etc/ssh/sshd_config
    EFFECTIVE_SSH="$(sshd -T -f /etc/ssh/sshd_config -C user=vcore,host=localhost,addr=127.0.0.1)"
    printf '%s\n' "$EFFECTIVE_SSH" | grep -q '^passwordauthentication yes$'
    rc-update add sshd default
    rc-service sshd restart || rc-service sshd start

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

    # Insert the adjacent package installer as base64 within the existing
    # write_files list (one YAML key only; no indentation/quoting ambiguity).
    [ -r "$PACKAGE_SCRIPT" ] || die "Package installer not found beside this script: $PACKAGE_SCRIPT"
    [ -r "$OPENBOX_SCRIPT" ] || die "Openbox installer not found beside this script: $OPENBOX_SCRIPT"
    PACKAGE_B64="$VM_DIR/package-installer.$$.b64"
    OPENBOX_B64="$VM_DIR/openbox-installer.$$.b64"
    USER_DATA_TMP="$USER_DATA.tmp"
    base64 < "$PACKAGE_SCRIPT" > "$PACKAGE_B64"
    base64 < "$OPENBOX_SCRIPT" > "$OPENBOX_B64"
    awk -v package_b64file="$PACKAGE_B64" -v openbox_b64file="$OPENBOX_B64" '
      $0 == "      __PACKAGE_SCRIPT_BASE64__" {
        while ((getline line < package_b64file) > 0) print "      " line
        close(package_b64file)
        next
      }
      $0 == "      __OPENBOX_SCRIPT_BASE64__" {
        while ((getline line < openbox_b64file) > 0) print "      " line
        close(openbox_b64file)
        next
      }
      { print }
    ' "$USER_DATA" > "$USER_DATA_TMP"
    mv -f "$USER_DATA_TMP" "$USER_DATA"
    rm -f "$PACKAGE_B64" "$OPENBOX_B64"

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
        printf "Recreate cloud-init data (recommended; applies SSH/password/package fixes)? [Y/n] "
        IFS= read -r answer
        case "$answer" in
            n|N|no|NO)
                [ -s "$USER_DATA" ] || die "Missing $USER_DATA; cannot rebuild cloud-init ISO safely."
                [ -s "$META_DATA" ] || die "Missing $META_DATA; cannot rebuild cloud-init ISO safely."
                write_network_config
                build_seed_iso
                ;;
            *)
                make_cloud_init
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
    # Rebuild the FULL cloud-init configuration, not a password-only seed.
    # A new instance-id makes cloud-init run the complete setup on next boot.
    make_cloud_init
    echo "FULL cloud-init seed recreated (user, password, SSH, packages, network and desktop)."
    echo "Start the VM with: doas $0 start"
}


recreate_vm()
{
    # Destructive to the active guest disk, but preserve a timestamped backup.
    # The base downloaded cloud image is retained and SHA512-verified.
    printf "This will replace the guest disk. A backup will be kept. Continue? [y/N] "
    IFS= read -r answer
    case "$answer" in
        y|Y|yes|YES) ;;
        *) echo "Recreation cancelled; existing VM files were not changed."; return 0 ;;
    esac

    if vm_running; then
        echo "Stopping running VM before recreation..."
        stop_vm
    fi

    mkdir -p "$VM_DIR"
    BACKUP_DIR="$VM_DIR/backup-$(date +%Y%m%d-%H%M%S)"
    mkdir -p "$BACKUP_DIR"

    for file in "$DISK_FILE" "$UEFI_VARS" "$SEED_ISO" "$USER_DATA" "$META_DATA" "$NETWORK_CONFIG"; do
        if [ -s "$file" ]; then
            echo "Backing up $(basename "$file")..."
            cp -p "$file" "$BACKUP_DIR/"
        fi
    done

    echo "Backup saved in: $BACKUP_DIR"
    echo "Removing old guest disk and per-VM firmware/seed state..."
    rm -f "$DISK_FILE" "$UEFI_VARS" "$SEED_ISO" "$USER_DATA" "$META_DATA" "$NETWORK_CONFIG"

    # Build a completely new guest disk from the verified official cloud image.
    create_vm
    echo
    echo "Fresh Alpine VM has been prepared."
    echo "Old disk and configuration backups remain in: $BACKUP_DIR"
    echo "Start it with: doas $0 start"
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
    echo "Usage: doas $0 {create|recreate|reset-password|start|stop|restart|status}"
}

main()
{
    need_root "$@"
    check_tools

    command="${1:-}"
    case "$command" in
        create|recreate|reset-password)
            [ -r "$PACKAGE_SCRIPT" ] || die "Place install_alpine_packages.sh in the same directory as $0. Expected: $PACKAGE_SCRIPT"
            [ -r "$OPENBOX_SCRIPT" ] || die "Place install_openbox_desktop.sh in the same directory as $0. Expected: $OPENBOX_SCRIPT"
            ;;
    esac
    case "$command" in
        create)         create_vm ;;
        recreate)       recreate_vm ;;
        reset-password) reset_password_seed ;;
        start)          start_vm ;;
        stop)           stop_vm ;;
        restart)        stop_vm; start_vm ;;
        status)         status_vm ;;
        *)              usage; exit 2 ;;
    esac
}

main "$@"
