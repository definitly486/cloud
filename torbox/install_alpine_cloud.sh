
#!/bin/sh
#
# Alpine Linux Cloud VM for FreeBSD bhyve
#
# Usage:
#   doas ./install_alpine_cloud.sh create
#   doas ./install_alpine_cloud.sh start
#   doas ./install_alpine_cloud.sh stop
#   doas ./install_alpine_cloud.sh restart
#   doas ./install_alpine_cloud.sh status
#   doas ./install_alpine_cloud.sh delete
#

set -eu

VM_NAME="torbox"
VM_DIR="/media/vm/torbox"

VCPUS="2"
MEMORY="2G"
DISK_SIZE="20G"

BRIDGE="bridge0"
TAP="tap10"

LOGIN_USER="vcore"
VM_PASSWORD="639639"

# Alpine Linux Cloud image
ALPINE_VERSION="3.25.1"

BASE_URL="https://dl-cdn.alpinelinux.org/alpine/v3.25/releases/cloud"

IMAGE_NAME="alpine-${ALPINE_VERSION}-x86_64-cloudinit-r0.qcow2"
IMAGE_FILE="$VM_DIR/$IMAGE_NAME"
MANIFEST="$IMAGE_FILE.sha512"

DISK_FILE="$VM_DIR/torbox.img"
SEED_ISO="$VM_DIR/cloud-init.iso"

USER_DATA="$VM_DIR/user-data"
META_DATA="$VM_DIR/meta-data"
NETWORK_CONFIG="$VM_DIR/network-config"

HOME_FILES_ARCHIVE="$VM_DIR/home-files.tar"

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

info()
{
    echo "[INFO] $*"
}

need_root()
{
    [ "$(id -u)" -eq 0 ] || die "Run as root: doas $0 $*"
}

need_command()
{
    command -v "$1" >/dev/null 2>&1 ||
        die "Required command not found: $1"
}

check_tools()
{
    for cmd in \
        fetch sha512 awk qemu-img mkisofs openssl \
        ifconfig bhyve bhyvectl daemon grep \
        tar wc du tr dirname basename id date sleep tail
    do
        need_command "$cmd"
    done

    [ -r "$UEFI_CODE" ] ||
        die "UEFI firmware not found: $UEFI_CODE"

    [ -r "$UEFI_VARS_TEMPLATE" ] ||
        die "UEFI vars template not found: $UEFI_VARS_TEMPLATE"
}

expected_hash()
{
    awk 'NR == 1 { print $1; exit }' "$MANIFEST"
}

refresh_manifest()
{
    echo
    echo "[1/7] Обновление контрольной суммы Alpine..."

    tmp_manifest="$MANIFEST.download"
    rm -f "$tmp_manifest"

    fetch -o "$tmp_manifest" "$BASE_URL/$IMAGE_NAME.sha512" ||
        die "Cannot download Alpine SHA512 manifest"

    hash="$(awk 'NR == 1 { print $1; exit }' "$tmp_manifest")"

    case "$hash" in
        ''|*[!0-9a-fA-F]*)
            die "Invalid SHA512 manifest"
            ;;
    esac

    [ "${#hash}" -eq 128 ] ||
        die "Unexpected SHA512 length"

    mv -f "$tmp_manifest" "$MANIFEST"

    echo "Alpine SHA512 manifest updated."
}

verify_image()
{
    expected="$(expected_hash)"
    [ -n "$expected" ] ||
        die "No SHA512 entry for $IMAGE_NAME"

    actual="$(sha512 -q "$IMAGE_FILE")"

    if [ "$actual" != "$expected" ]; then
        echo "Expected: $expected" >&2
        echo "Actual:   $actual" >&2
        die "SHA512 verification failed. Existing image was preserved."
    fi

    echo "SHA512 verification passed."
}

download_image_if_missing()
{
    if [ -s "$IMAGE_FILE" ]; then
        echo "Reusing existing Alpine image: $IMAGE_FILE"
        return
    fi

    echo
    echo "[2/7] Загрузка Alpine Linux $ALPINE_VERSION..."

    tmp_image="$IMAGE_FILE.download"
    rm -f "$tmp_image"

    if ! fetch -o "$tmp_image" "$BASE_URL/$IMAGE_NAME"; then
        rm -f "$tmp_image"
        die "Alpine image download failed"
    fi

    expected="$(expected_hash)"
    actual="$(sha512 -q "$tmp_image")"

    if [ -z "$expected" ] || [ "$actual" != "$expected" ]; then
        rm -f "$tmp_image"
        die "Downloaded image failed SHA512 verification"
    fi

    mv "$tmp_image" "$IMAGE_FILE"

    echo "Alpine image downloaded and verified."
}

prepare_disk()
{
    if [ ! -s "$DISK_FILE" ]; then
        echo
        echo "[3/7] Преобразование QCOW2 в RAW..."

        qemu-img convert -p \
            -f qcow2 \
            -O raw \
            "$IMAGE_FILE" \
            "$DISK_FILE"
    else
        echo "Reusing existing disk: $DISK_FILE"
    fi

    echo
    echo "[4/7] Изменение размера виртуального диска..."

    qemu-img resize "$DISK_FILE" "$DISK_SIZE"
}

prepare_uefi()
{
    if [ ! -s "$UEFI_VARS" ]; then
        echo
        echo "[5/7] Создание UEFI variables..."

        cp "$UEFI_VARS_TEMPLATE" "$UEFI_VARS"
    else
        echo "Reusing UEFI variables: $UEFI_VARS"
    fi
}

select_home_files()
{
    rm -f "$HOME_FILES_ARCHIVE" "$VM_DIR/home-files.list"

    echo
    echo "Выбор файлов и каталогов FreeBSD-хоста."
    echo "Введи полный путь. Пустая строка завершает выбор."
    echo "Файлы будут помещены в /home/$LOGIN_USER."

    first=1

    while :; do
        printf "Host path (empty to finish): "
        IFS= read -r source_path

        [ -n "$source_path" ] || break

        if [ ! -e "$source_path" ]; then
            echo "Path does not exist: $source_path" >&2
            continue
        fi

        case "$source_path" in
            /)
                echo "Selecting / itself is not supported." >&2
                continue
                ;;
        esac

        duplicate=0

        if [ -f "$VM_DIR/home-files.list" ]; then
            while IFS= read -r selected_path; do
                case "$source_path" in
                    "$selected_path"|"$selected_path"/*)
                        echo "Already included, skipping."
                        duplicate=1
                        break
                        ;;
                esac

                case "$selected_path" in
                    "$source_path"/*)
                        echo "Parent directory already contains this item."
                        duplicate=1
                        break
                        ;;
                esac
            done < "$VM_DIR/home-files.list"
        fi

        [ "$duplicate" -eq 0 ] || continue

        parent="$(dirname "$source_path")"
        item="$(basename "$source_path")"

        echo
        echo "Архивация: $source_path"

        if [ "$first" -eq 1 ]; then
            tar -cvf "$HOME_FILES_ARCHIVE" \
                -C "$parent" "$item" ||
                die "Cannot archive: $source_path"

            first=0
        else
            tar -rvf "$HOME_FILES_ARCHIVE" \
                -C "$parent" "$item" ||
                die "Cannot add to archive: $source_path"
        fi

        echo "$source_path" >> "$VM_DIR/home-files.list"

        echo "Добавлено: $source_path"
        echo "Размер: $(du -h "$HOME_FILES_ARCHIVE" | awk '{print $1}')"
    done

    if [ "$first" -eq 0 ]; then
        archive_size="$(du -h "$HOME_FILES_ARCHIVE" | awk '{print $1}')"
        file_count="$(tar -tf "$HOME_FILES_ARCHIVE" | wc -l | tr -d ' ')"

        echo
        echo "Архивирование завершено."
        echo "Элементов: $file_count"
        echo "Размер: $archive_size"

        printf "Использовать архив? [Y/n] "
        IFS= read -r use_archive

        case "$use_archive" in
            n|N|no|NO)
                rm -f "$HOME_FILES_ARCHIVE" "$VM_DIR/home-files.list"
                echo "Архив отменён."
                ;;
            *)
                echo "Архив будет добавлен в cloud-init ISO."
                ;;
        esac
    else
        rm -f "$HOME_FILES_ARCHIVE" "$VM_DIR/home-files.list"
        echo "No host files selected."
    fi
}

make_cloud_init()
{
    echo
    echo "[6/7] Создание Alpine cloud-init..."

    PASSWORD_HASH="$(
        printf '%s' "$VM_PASSWORD" |
            openssl passwd -6 -stdin
    )"

    [ -n "$PASSWORD_HASH" ] ||
        die "Cannot generate password hash"

    printf "SSH public key (leave empty to skip): "
    IFS= read -r SSH_KEY

    select_home_files

    cat > "$USER_DATA" <<EOF
#cloud-config

hostname: $VM_NAME
manage_etc_hosts: true

ssh_pwauth: true

users:
  - default

  - name: $LOGIN_USER
    gecos: Alpine Linux User
    groups: [wheel]
    shell: /bin/ash
    lock_passwd: false
    hashed_passwd: '$PASSWORD_HASH'
    sudo: ALL=(ALL) NOPASSWD:ALL
EOF

    if [ -n "$SSH_KEY" ]; then
        printf '    ssh_authorized_keys:\n      - "%s"\n' \
            "$SSH_KEY" >> "$USER_DATA"
    fi

    cat >> "$USER_DATA" <<'EOF'

write_files:
  - path: /home/vcore/run_alpine
    owner: vcore:vcore
    permissions: '0755'
    content: |
      #!/bin/sh

      set -eu

      URL="https://github.com/definitly486/cloud/archive/refs/heads/main.tar.gz"

      TMP_DIR="$(mktemp -d)"
      ARCHIVE="$TMP_DIR/cloud.tar.gz"

      cleanup()
      {
          rm -rf "$TMP_DIR"
      }

      trap cleanup EXIT

      echo "Downloading Alpine installation scripts..."

      curl -fL --retry 3 "$URL" -o "$ARCHIVE"

      echo "Extracting archive..."

      tar -xzf "$ARCHIVE" -C "$TMP_DIR"

      cd "$TMP_DIR/cloud-main/alpinelinux"

      echo "Starting Alpine package installation..."

      exec sudo sh ./install_alpine_packages.sh

runcmd:
  - |
    set -eu

    exec >> /var/log/alpine-cloud-setup.log 2>&1

    echo "========== ALPINE CLOUD SETUP =========="
    date

    # Repositories
    cat > /etc/apk/repositories <<'REPOS'
    https://dl-cdn.alpinelinux.org/alpine/v3.25/main
    https://dl-cdn.alpinelinux.org/alpine/v3.25/community
    REPOS

    echo "========== APK UPDATE =========="

    apk update

    echo "========== INSTALL BASE PACKAGES =========="

    apk add --no-cache \
      sudo \
      openssh \
      bash \
      curl \
      git \
      tar \
      ifupdown-ng

    # User and groups
    if ! id vcore >/dev/null 2>&1; then
        adduser -D -s /bin/ash vcore
    fi

    for group in wheel audio video input disk; do
        if ! grep -q "^${group}:" /etc/group; then
            addgroup "$group" || true
        fi

        addgroup vcore "$group" 2>/dev/null || true
    done

    install -d -m 0750 /etc/sudoers.d

    printf '%s\n' 'vcore ALL=(ALL) NOPASSWD: ALL' \
      > /etc/sudoers.d/10-vcore

    chmod 0440 /etc/sudoers.d/10-vcore

    install -d -m 0750 -o vcore -g vcore /home/vcore

    chown vcore:vcore /home/vcore/run_alpine
    chmod 0755 /home/vcore/run_alpine

    # SSH host keys
    ssh-keygen -A

    # Explicit SSH configuration
    cat > /etc/ssh/sshd_config <<'SSHD'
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
    SSHD

    sshd -t -f /etc/ssh/sshd_config

    rc-update add sshd default
    rc-service sshd restart || rc-service sshd start

    # Configure DHCP on the actual network interface.
    echo "========== NETWORK CONFIGURATION =========="

    NET_IF="$(ip -o link show |
      awk -F': ' '$2 != "lo" {
        sub(/@.*/, "", $2)
        print $2
        exit
      }')"

    if [ -n "$NET_IF" ]; then
        cat > /etc/network/interfaces <<NETEOF
    auto lo
    iface lo inet loopback

    auto $NET_IF
    iface $NET_IF inet dhcp
    NETEOF

        rc-update add networking boot || true
        rc-service networking restart || rc-service networking start || true

        echo "DHCP configured on: $NET_IF"
    else
        echo "WARNING: network interface not detected"
    fi

    # Import selected FreeBSD host files from the CIDATA ISO.
    echo "========== IMPORTING HOST FILES =========="

    SEED_DEVICE="$(
      blkid -L cidata 2>/dev/null ||
      blkid -L CIDATA 2>/dev/null ||
      true
    )"

    if [ -n "$SEED_DEVICE" ] && [ -b "$SEED_DEVICE" ]; then
        mkdir -p /mnt/cloud-seed

        if mount -t iso9660 -o ro "$SEED_DEVICE" /mnt/cloud-seed; then
            if [ -f /mnt/cloud-seed/home-files.tar ]; then
                tar -xpf /mnt/cloud-seed/home-files.tar -C /home/vcore
                chown -R vcore:vcore /home/vcore
                echo "Host files copied to /home/vcore"
            fi

            umount /mnt/cloud-seed
        else
            echo "WARNING: cannot mount cloud-init ISO"
        fi
    fi

    echo "========== ALPINE SETUP FINISHED =========="
    echo "User: vcore"
    echo "Password: 639639"
    echo "Package installer: /home/vcore/run_alpine"
    echo "Log: /var/log/alpine-cloud-setup.log"

EOF

    cat > "$META_DATA" <<EOF
instance-id: ${VM_NAME}-$(date +%Y%m%d%H%M%S)
local-hostname: $VM_NAME
EOF

    rm -f "$NETWORK_CONFIG"

    build_seed_iso
}

write_network_config()
{
    # Let NoCloud/cloud-init automatically configure DHCP
    # on the first available network interface.
    rm -f "$NETWORK_CONFIG"
}

build_seed_iso()
{
    echo
    echo "[7/7] Создание cloud-init ISO..."

    (
        cd "$VM_DIR"

        if [ -s "$HOME_FILES_ARCHIVE" ]; then
            mkisofs -output "$SEED_ISO" \
                -volid cidata \
                -joliet -rock \
                user-data meta-data home-files.tar
        else
            mkisofs -output "$SEED_ISO" \
                -volid cidata \
                -joliet -rock \
                user-data meta-data
        fi
    )

    echo "Cloud-init ISO created: $SEED_ISO"
}

create_vm()
{
    mkdir -p "$VM_DIR"

    echo "=============================================="
    echo "          СОЗДАНИЕ ALPINE LINUX VM"
    echo "=============================================="

    refresh_manifest
    download_image_if_missing

    echo
    echo "Проверка SHA512 образа..."
    verify_image

    prepare_disk
    prepare_uefi

    if [ ! -s "$SEED_ISO" ]; then
        make_cloud_init
    else
        echo "Existing cloud-init ISO found: $SEED_ISO"

        printf "Recreate cloud-init configuration? [y/N] "
        IFS= read -r answer

        case "$answer" in
            y|Y|yes|YES)
                make_cloud_init
                ;;
            *)
                [ -s "$USER_DATA" ] ||
                    die "Missing user-data"

                [ -s "$META_DATA" ] ||
                    die "Missing meta-data"

                write_network_config
                build_seed_iso
                ;;
        esac
    fi

    echo
    echo "=============================================="
    echo "Alpine VM prepared."
    echo "Directory: $VM_DIR"
    echo
    echo "Start with:"
    echo "doas $0 start"
    echo "=============================================="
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
    [ -s "$DISK_FILE" ] ||
        die "Disk not found. Run '$0 create' first."

    [ -s "$SEED_ISO" ] ||
        die "Cloud-init ISO not found. Run '$0 create' first."

    [ -s "$UEFI_VARS" ] ||
        die "UEFI variables not found. Run '$0 create' first."

    if vm_running; then
        echo "VM $VM_NAME is already running."
        return
    fi

    setup_network

    rm -f "$PIDFILE"

    echo "Starting Alpine Linux VM: $VM_NAME"

    daemon -p "$PIDFILE" -o "$LOGFILE" bhyve \
        -c "$VCPUS" \
        -m "$MEMORY" \
        -A -H -P \
        -s 0,hostbridge \
        -s 1,virtio-net,"$TAP" \
        -s 2,virtio-blk,"$DISK_FILE" \
        -s 3,ahci-cd,"$SEED_ISO" \
        -s 29,fbuf,tcp=0.0.0.0:5900,w=1024,h=768 \
        -s 30,xhci,tablet \
        -l bootrom,"$UEFI_CODE","$UEFI_VARS" \
        -l com1,stdio \
        "$VM_NAME"

    sleep 1

    if vm_running; then
        echo "Alpine VM started."
        echo "VNC: 0.0.0.0:5900"
        echo "Log: $LOGFILE"
    else
        echo "VM did not start. Check: $LOGFILE" >&2

        [ ! -f "$LOGFILE" ] ||
            tail -40 "$LOGFILE" >&2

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

    [ ! -s "$IMAGE_FILE" ] ||
        echo "Cloud image: $IMAGE_FILE"

    [ ! -s "$DISK_FILE" ] ||
        echo "Disk: $DISK_FILE"

    [ ! -s "$SEED_ISO" ] ||
        echo "Cloud-init: $SEED_ISO"

    [ ! -s "$UEFI_VARS" ] ||
        echo "UEFI: $UEFI_VARS"
}

delete_vm()
{
    echo "Удаление Alpine VM из $VM_DIR..."

    if vm_running; then
        stop_vm
    fi

    rm -f \
        "$UEFI_VARS" \
        "$VM_DIR/meta-data" \
        "$LOGFILE" \
        "$NETWORK_CONFIG" \
        "$MANIFEST" \
        "$SEED_ISO" \
        "$USER_DATA" \
        "$DISK_FILE" \
        "$HOME_FILES_ARCHIVE" \
        "$VM_DIR/home-files.list" \
        "$PIDFILE"

    # Keep the downloaded original QCOW2 image for reuse.
    echo "VM files deleted."
    echo "Original Alpine image preserved: $IMAGE_FILE"
}

usage()
{
    echo "Usage: doas $0 {create|start|stop|restart|status|delete}"
}

main()
{
    need_root "$@"
    check_tools

    command="${1:-}"

    case "$command" in
        create)
            create_vm
            ;;
        start)
            start_vm
            ;;
        stop)
            stop_vm
            ;;
        restart)
            stop_vm
            start_vm
            ;;
        status)
            status_vm
            ;;
        delete)
            delete_vm
            ;;
        *)
            usage
            exit 2
            ;;
    esac
}

main "$@"
