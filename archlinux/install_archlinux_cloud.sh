#!/bin/sh
#
# Arch Linux Cloud VM for FreeBSD bhyve
# Usage: doas ./install_archlinux_cloud.sh {create|reset-password|start|stop|restart|status|delete}
#
# Arch Linux cloud image for bhyve; network/TAP/VNC layout follows the working Debian 12 VM.
# Uses the official Arch Linux cloud image (cloud-init preinstalled).
# Existing image files are reused; the SHA256 manifest is refreshed from
# mirror.truenetwork.ru and verified before disk preparation.
#

set -eu

VM_NAME="archlinux"
VM_DIR="/media/vm/archlinux"
VCPUS="2"
MEMORY="2G"
DISK_SIZE="20G"
BRIDGE="bridge0"
TAP="tap10"
VNC_PORT="5900"
LOGIN_USER="vcore"

BASE_URL="https://mirror.truenetwork.ru/archlinux/images/v20261115.625457/"
IMAGE_NAME="Arch-Linux-x86_64-cloudimg.qcow2"
IMAGE_FILE="$VM_DIR/$IMAGE_NAME"
MANIFEST="$VM_DIR/$IMAGE_NAME.SHA256"
DISK_FILE="$VM_DIR/archlinux.img"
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

# Оставьте пустым, если пакеты ставятся отдельным скриптом после входа.
PACKAGES="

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
    for cmd in fetch sha256 awk qemu-img mkisofs openssl ifconfig bhyve bhyvectl daemon tar; do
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
    echo
    echo "[1/7] Обновление контрольных сумм Arch Linux..."
    echo "Загрузка $IMAGE_NAME.SHA256..."
    fetch -o "$local_tmp" "$BASE_URL/$IMAGE_NAME.SHA256" ||
        die "Cannot download Arch Linux SHA256 manifest"

    hash="$(awk 'NR == 1 { print $1; exit }' "$local_tmp")"
    case "$hash" in
        ''|*[!0-9a-fA-F]*)
            die "Invalid SHA256 manifest: $local_tmp"
            ;;
    esac
    [ "${#hash}" -eq 64 ] || die "Unexpected SHA256 length in manifest"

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
    echo "Проверка образа завершена."
}

download_image_if_missing()
{
    if [ -s "$IMAGE_FILE" ]; then
        echo "Reusing existing image: $IMAGE_FILE"
        return
    fi

    echo
    echo "[2/7] Загрузка образа Arch Linux..."
    echo "fetch покажет ход загрузки ниже."
    tmp_image="$IMAGE_FILE.download"
    rm -f "$tmp_image"
    fetch -o "$tmp_image" "$BASE_URL/$IMAGE_NAME" ||
        die "Image download failed"

    expected="$(expected_hash)"
    actual="$(sha256 -q "$tmp_image")"
    if [ -z "$expected" ] || [ "$actual" != "$expected" ]; then
        rm -f "$tmp_image"
        die "Downloaded image failed SHA256 verification; temporary file removed"
    fi

    mv "$tmp_image" "$IMAGE_FILE"
    echo "Image downloaded and verified."
}

prepare_disk()
{
    if [ ! -s "$DISK_FILE" ]; then
        echo
        echo "[3/7] Преобразование QCOW2 в RAW..."
        echo "qemu-img -p показывает процент выполнения."
        qemu-img convert -p -f qcow2 -O raw "$IMAGE_FILE" "$DISK_FILE"
    else
        echo "Reusing existing disk: $DISK_FILE"
    fi

    echo
    echo "[4/7] Проверка и изменение размера виртуального диска..."
    echo "Ensuring virtual disk size is $DISK_SIZE..."
    qemu-img resize "$DISK_FILE" "$DISK_SIZE"
}

prepare_uefi()
{
    if [ ! -s "$UEFI_VARS" ]; then
        echo
        echo "[5/7] Создание UEFI variables..."
        echo "Creating VM-specific UEFI variables..."
        cp "$UEFI_VARS_TEMPLATE" "$UEFI_VARS"
    else
        echo "Reusing UEFI variables: $UEFI_VARS"
    fi
}

select_home_files()
{
    rm -f "$HOME_FILES_ARCHIVE" "$VM_DIR/home-files.list"

    echo
    echo "Select files or directories from the FreeBSD host."
    echo "Enter one full path per line; an empty line finishes selection."
    echo "Selected items will be placed in /home/$LOGIN_USER by their names."
    echo "Large folders are archived directly; no Base64 conversion is used."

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
            /) echo "Selecting / itself is not supported." >&2; continue ;;
        esac

        duplicate=0
        if [ -f "$VM_DIR/home-files.list" ]; then
            while IFS= read -r selected_path; do
                case "$source_path" in
                    "$selected_path"|"$selected_path"/*)
                        echo "Already included by selected folder, skipping: $source_path"
                        duplicate=1
                        break
                        ;;
                esac
                case "$selected_path" in
                    "$source_path"/*)
                        echo "Warning: $source_path contains an already selected item: $selected_path"
                        echo "Select the parent folder first to avoid duplicate data."
                        duplicate=1
                        break
                        ;;
                esac
            done < "$VM_DIR/home-files.list"
        fi
        [ "$duplicate" -eq 0 ] || continue

        parent=$(dirname "$source_path")
        item=$(basename "$source_path")
        echo
        echo "Архивация: $source_path"
        echo "Список обрабатываемых файлов будет отображаться ниже."

        if [ "$first" -eq 1 ]; then
            tar -cvf "$HOME_FILES_ARCHIVE" -C "$parent" "$item" ||
                die "Cannot archive: $source_path"
            first=0
        else
            tar -rvf "$HOME_FILES_ARCHIVE" -C "$parent" "$item" ||
                die "Cannot add to archive: $source_path"
        fi

        echo "$source_path" >> "$VM_DIR/home-files.list"
        echo "Добавлено: $source_path"
        echo "Текущий размер архива: $(du -h "$HOME_FILES_ARCHIVE" | awk '{print $1}')"
    done

    if [ "$first" -eq 0 ]; then
        archive_size=$(du -h "$HOME_FILES_ARCHIVE" | awk '{print $1}')
        file_count=$(tar -tf "$HOME_FILES_ARCHIVE" | wc -l | tr -d ' ')
        echo
        echo "[6/7] Архивирование завершено."
        echo "Файлов и каталогов в архиве: $file_count"
        echo "Размер архива: $archive_size"
        printf "Использовать этот архив? [Y/n] "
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
    VM_PASSWORD="639639"
    PASSWORD_HASH="$(printf '%s' "$VM_PASSWORD" | openssl passwd -6 -stdin)"
    unset VM_PASSWORD

    printf "SSH public key (leave empty to skip): "
    IFS= read -r SSH_KEY

    select_home_files

    cat > "$USER_DATA" <<EOF
#cloud-config
hostname: $VM_NAME
manage_etc_hosts: true

output:
  all: "| tee -a /var/log/cloud-init-output.log"

users:
  - default
  - name: $LOGIN_USER
    gecos: Arch Linux User
    groups: [wheel, audio, video, storage, optical, input]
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

runcmd:
  - |
    set -eu
    if ! id vcore >/dev/null 2>&1; then
      useradd --create-home --shell /bin/bash vcore
    fi
    usermod -aG wheel,audio,video,storage,optical,input vcore
    printf '%s\n' 'vcore:639639' | chpasswd
    usermod -U vcore
    install -d -m 0750 /etc/sudoers.d
    printf '%s\n' 'vcore ALL=(ALL:ALL) NOPASSWD: ALL' > /etc/sudoers.d/10-vcore
    chmod 0440 /etc/sudoers.d/10-vcore
    passwd -l root || true

  - |
    set -eu
    export LANG=C

    echo
    echo "========== НАСТРОЙКА ЗЕРКАЛА ARCH LINUX =========="
    mkdir -p /etc/pacman.d
    cat > /etc/pacman.d/mirrorlist <<'MIRRORS'
Server = https://truenetwork.ru
MIRRORS

    echo "Используется зеркало: https://truenetwork.ru"
    echo
    echo "========== ОБНОВЛЕНИЕ БАЗЫ ПАКЕТОВ И СИСТЕМЫ =========="
    pacman -Syyu --noconfirm

    echo
    echo "========== УСТАНОВКА SSH И SUDO =========="
    pacman -S --needed --noconfirm openssh sudo
EOF

    if [ -n "$(printf '%s' "$PACKAGES" | tr -d '[:space:]')" ]; then
        cat >> "$USER_DATA" <<'EOF'

    echo
    echo "========== УСТАНОВКА ПАКЕТОВ =========="
EOF
        printf '    pacman -S --needed --noconfirm' >> "$USER_DATA"
        for package in $PACKAGES; do
            printf ' \\\n      %s' "$package" >> "$USER_DATA"
        done
        printf '\n' >> "$USER_DATA"
    fi

    cat >> "$USER_DATA" <<'EOF'

    echo
    echo "========== КОПИРОВАНИЕ В ДОМАШНЮЮ ПАПКУ =========="
    install -d -m 0755 /mnt/cloud-seed
    SEED_DIR=
    SEED_DEVICE=""

    # Сначала проверяем стандартные каталоги NoCloud, если cloud-init
    # уже скопировал туда содержимое seed ISO.
    for seed_path in \
      /var/lib/cloud/seed/nocloud \
      /var/lib/cloud/seed/nocloud-net \
      /run/cloud-init \
      /mnt/cloud-seed; do
      if [ -f "$seed_path/home-files.tar" ]; then
        SEED_DIR="$seed_path"
        break
      fi
    done

    # Если cloud-init не оставил архив в seed-каталоге, читаем CD-ROM
    # напрямую. Не полагаемся только на LABEL=cidata: имя устройства
    # у bhyve/Arch может отличаться.
    if [ -z "$SEED_DIR" ]; then
      SEED_DEVICE="$(blkid -L cidata 2>/dev/null || blkid -L CIDATA 2>/dev/null || true)"
      for candidate in $SEED_DEVICE /dev/sr0 /dev/sr1 /dev/cdrom /dev/cdrom0; do
        [ -n "$candidate" ] || continue
        [ -b "$candidate" ] || continue
        if mountpoint -q /mnt/cloud-seed; then
          umount /mnt/cloud-seed || true
        fi
        if mount -t iso9660 -o ro "$candidate" /mnt/cloud-seed 2>/dev/null; then
          if [ -f /mnt/cloud-seed/home-files.tar ]; then
            SEED_DIR=/mnt/cloud-seed
            SEED_DEVICE="$candidate"
            break
          fi
          umount /mnt/cloud-seed || true
        fi
      done
    fi

    if [ -n "$SEED_DIR" ] && [ -s "$SEED_DIR/home-files.tar" ]; then
      echo "Найден архив: $SEED_DIR/home-files.tar"
      tar -tf "$SEED_DIR/home-files.tar" >/dev/null
      tar -xvpf "$SEED_DIR/home-files.tar" -C /home/vcore
      chown -R vcore:vcore /home/vcore
      if [ -f /home/vcore/run_deb ]; then
        chmod 0755 /home/vcore/run_deb
      fi
      test -f /home/vcore/run_deb || {
        echo "ERROR: archive was extracted, but /home/vcore/run_deb is absent." >&2
        echo "Archive contents:" >&2
        tar -tf "$SEED_DIR/home-files.tar" >&2
        exit 1
      }
      echo "run_deb установлен: /home/vcore/run_deb"
    else
      echo "ERROR: home-files.tar не найден на cloud-init ISO." >&2
      echo "Проверенные устройства: ${SEED_DEVICE:-/dev/sr0 /dev/sr1 /dev/cdrom}" >&2
      blkid || true
      ls -l /dev/sr* /dev/cdrom* 2>/dev/null || true
      exit 1
    fi

    if mountpoint -q /mnt/cloud-seed; then
      umount /mnt/cloud-seed || true
    fi

    echo
    echo "========== ПРОВЕРКА SUDOERS И ВКЛЮЧЕНИЕ SSH =========="
    visudo -c
    passwd -l root || true
    sshd -t
    systemctl enable --now sshd
    systemctl restart sshd
    sshd -T | grep -E '^(passwordauthentication|kbdinteractiveauthentication) ' || true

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
    # Точно такая же схема именования интерфейса, как в рабочем Debian 12
    # на этом же bhyve: первая virtio-net карта определяется как enp0s1.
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
    echo
    echo "[7/7] Создание cloud-init ISO..."
    echo "mkisofs выводит ход добавления файлов."
    if [ -e "$HOME_FILES_ARCHIVE" ] && [ ! -s "$HOME_FILES_ARCHIVE" ]; then
        die "home-files.tar exists but is empty: $HOME_FILES_ARCHIVE"
    fi
    if [ -s "$HOME_FILES_ARCHIVE" ]; then
        tar -tf "$HOME_FILES_ARCHIVE" >/dev/null || die "Invalid archive: $HOME_FILES_ARCHIVE"
        echo "В ISO будет добавлен архив: $HOME_FILES_ARCHIVE"
        echo "Содержимое архива:"
        tar -tf "$HOME_FILES_ARCHIVE"
    else
        echo "ВНИМАНИЕ: home-files.tar отсутствует — файлы с хоста не выбраны."
    fi
    (
        cd "$VM_DIR"
        if [ -s "$HOME_FILES_ARCHIVE" ]; then
            mkisofs -output "$SEED_ISO" -volid cidata -joliet -rock \
                user-data meta-data network-config home-files.tar
        else
            mkisofs -output "$SEED_ISO" -volid cidata -joliet -rock \
                user-data meta-data network-config
        fi
    ) || die "Failed to create cloud-init ISO"
    [ -s "$SEED_ISO" ] || die "Cloud-init ISO was not created"
    echo "Cloud-init seed created: $SEED_ISO"
}

create_vm()
{
    mkdir -p "$VM_DIR"
    echo "=============================================="
    echo "      СОЗДАНИЕ ВИРТУАЛЬНОЙ МАШИНЫ ARCH LINUX"
    echo "=============================================="
    refresh_manifest
    download_image_if_missing
    echo
    echo "Проверка SHA256 образа..."
    verify_image
    prepare_disk
    prepare_uefi

    if [ ! -s "$SEED_ISO" ]; then
        make_cloud_init
    else
        echo "Existing cloud-init ISO found: $SEED_ISO"
        printf "Recreate user-data too (updates password/packages/files)? [y/N] "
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
    echo "VM files are prepared in $VM_DIR"
    echo "Run: doas $0 start"
}

reset_password_seed()
{
    if vm_running; then
        die "Stop the VM first: doas $0 stop"
    fi

    mkdir -p "$VM_DIR"
    cat > "$USER_DATA" <<EOF
#cloud-config
hostname: $VM_NAME
ssh_pwauth: true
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
    if ! id vcore >/dev/null 2>&1; then
      useradd --create-home --shell /bin/bash vcore
    fi
    usermod -aG wheel,audio,video,storage,optical,input vcore
    printf '%s\n' 'vcore:639639' | chpasswd
    usermod -U vcore
    install -d -m 0750 /etc/sudoers.d
    printf '%s\n' 'vcore ALL=(ALL:ALL) NOPASSWD: ALL' > /etc/sudoers.d/10-vcore
    chmod 0440 /etc/sudoers.d/10-vcore
    passwd -l root || true
    systemctl enable --now sshd
    sshd -t
    systemctl restart sshd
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

    if ! ifconfig "$BRIDGE" | grep -Eq "[[:space:]]$TAP([[:space:]]|$)"; then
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

    echo "Starting bhyve VM: $VM_NAME (VNC port: $VNC_PORT)"
    daemon -p "$PIDFILE" -o "$LOGFILE" bhyve \
        -c "$VCPUS" \
        -m "$MEMORY" \
        -A -H -P \
        -s 0,hostbridge \
        -s 1,virtio-net,"$TAP" \
        -s 2,virtio-blk,"$DISK_FILE" \
        -s 3,ahci-cd,"$SEED_ISO" \
        -s 29,fbuf,tcp=0.0.0.0:"$VNC_PORT",w=1024,h=768 \
        -s 30,xhci,tablet \
        -K us \
        -l bootrom,"$UEFI_CODE","$UEFI_VARS" \
        -l com1,stdio \
        "$VM_NAME"

    sleep 1
    if vm_running; then
        echo "VM $VM_NAME started."
        echo "VNC: 0.0.0.0:$VNC_PORT (TCP)"
        echo "TAP: $TAP attached to $BRIDGE"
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
    if command -v sockstat >/dev/null 2>&1; then
        sockstat -4 -l -P tcp 2>/dev/null | grep -E "[.:]${VNC_PORT}[[:space:]]" ||
            echo "VNC TCP port $VNC_PORT is not currently listening."
    fi
}

delete_vm()
{
    echo "Удаление файлов виртуальной машины из $VM_DIR..."

    if vm_running; then
        stop_vm
    fi

    rm -f \
        "$UEFI_VARS" \
        "$META_DATA" \
        "$LOGFILE" \
        "$NETWORK_CONFIG" \
        "$MANIFEST" \
        "$SEED_ISO" \
        "$USER_DATA" \
        "$DISK_FILE" \
        "$HOME_FILES_ARCHIVE" \
        "$VM_DIR/home-files.list"

    echo "Файлы виртуальной машины удалены."
}

install_remote()
{
    # Run on the FreeBSD host; no bhyve tools or root privileges required.
    # Drop local root before SSH/SCP, so known_hosts belongs to the invoking user.
    if [ "$(id -u)" -eq 0 ]; then
        local_user=${DOAS_USER:-${SUDO_USER:-}}
        [ -n "$local_user" ] || die "Запускайте install обычным пользователем: ./install_debian13_cloud.sh install"
        local_uid=$(id -u "$local_user" 2>/dev/null) || die "Не найден локальный пользователь $local_user"
        [ "$local_uid" -ne 0 ] || die "SSH нельзя запускать от root в режиме install."
        need_command su
        script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
        script_path="$script_dir/$(basename -- "$0")"
        # Quote arbitrary script paths for the shell invoked by su.
        quoted_path=$(printf '%s\n' "$script_path" | sed "s/'/'\\\\''/g")
        exec su -l "$local_user" -c "'$quoted_path' install"
    fi

    for cmd in arp-scan ssh scp sshpass ssh-keygen ssh-keyscan awk doas mktemp; do
        need_command "$cmd"
    done

    script_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
    printf "Путь к локальному run_deb [%s/run_deb]: " "$script_dir"
    IFS= read -r run_file
    run_file=${run_file:-"$script_dir/run_deb"}
    [ -f "$run_file" ] && [ -r "$run_file" ] || die "Файл не найден или недоступен: $run_file"

    echo "Сканирование локальной сети..."
    if ! scan_result=$(doas arp-scan --localnet); then
        die "arp-scan --localnet не выполнен. Проверьте права doas, сетевой интерфейс по умолчанию и его IPv4."
    fi
    echo "$scan_result"

    candidates=$(printf '%s\n' "$scan_result" | awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ {print $1}')
    [ -n "$candidates" ] || die "ARP-устройства не найдены."
    echo "Найденные адреса:"
    printf '%s\n' "$candidates" | awk '{print NR ") " $0}'
    echo "ARP не определяет ОС. Выберите IP машины с Linux."

    while :; do
        printf "Номер из списка или IPv4-адрес: "
        IFS= read -r choice
        case "$choice" in
            *[!0-9.]*|'') echo "Некорректный ввод."; continue ;;
            *.*) target_ip=$choice ;;
            *) target_ip=$(printf '%s\n' "$candidates" | awk -v n="$choice" 'NR==n {print; exit}') ;;
        esac
        printf '%s\n' "$candidates" | grep -Fxq "$target_ip" && break
        echo "Адрес отсутствует в результатах сканирования."
    done

    remote_user=$LOGIN_USER
    echo "SSH пользователь на Linux: $remote_user"
    case "$remote_user" in
        ''|*[!a-zA-Z0-9_.-]*) die "Некорректное имя пользователя." ;;
    esac
    target="$remote_user@$target_ip"

    # Password for the cloud-init account; sshpass reads it from the environment.
    SSHPASS="639639"
    export SSHPASS
    # Capture the first SSH result. Only the specific changed-host-key error
    # permits a recovery attempt; authentication and network failures stay fatal.
    ssh_log=$(mktemp -t run_deb_ssh) || die "Не удалось создать временный файл."
    key_file=$(mktemp -t run_deb_key) || { rm -f "$ssh_log"; die "Не удалось создать временный файл."; }
    SSH_HOST_CHECK=accept-new
    check_remote()
    {
        sshpass -e ssh -o ConnectTimeout=10 \
            -o StrictHostKeyChecking="$SSH_HOST_CHECK" \
            -o PreferredAuthentications=password,keyboard-interactive \
            -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 "$target" \
            'test -d "$HOME" && test -w "$HOME" && test "$(uname -s)" = Linux' \
            >"$ssh_log" 2>&1
    }

    echo "Проверка Linux и домашнего каталога через SSH: $target"
    if ! check_remote; then
        cat "$ssh_log" >&2
        if grep -q "REMOTE HOST IDENTIFICATION HAS CHANGED" "$ssh_log"; then
            echo "SSH-ключ для $target изменился."
            echo "Получение нового ED25519 ключа (без передачи пароля)..."
            if ! ssh-keyscan -T 10 -t ed25519 "$target_ip" >"$key_file" || [ ! -s "$key_file" ]; then
                rm -f "$ssh_log" "$key_file"
                die "Не удалось получить новый SSH-ключ."
            fi
            echo "Новый отпечаток:"
            ssh-keygen -lf "$key_file" -E sha256
            echo "Сверьте отпечаток с консолью Debian:"
            echo "  ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub"
            printf "Ключ совпадает? Удалить старый и доверять новому? [y/N]: "
            IFS= read -r confirm
            case "$confirm" in
                y|Y|yes|YES) ;;
                *) rm -f "$ssh_log" "$key_file"; die "Замена SSH-ключа отменена." ;;
            esac
            # Remove only this selected IP from the current user's known_hosts.
            if ! ssh-keygen -R "$target_ip"; then
                rm -f "$ssh_log" "$key_file"
                die "Не удалось удалить старый SSH-ключ."
            fi
            # Pin exactly the key whose fingerprint was confirmed; do not
            # fetch another key automatically during the password connection.
            mkdir -p "$HOME/.ssh"
            chmod 700 "$HOME/.ssh"
            if ! cat "$key_file" >> "$HOME/.ssh/known_hosts"; then
                rm -f "$ssh_log" "$key_file"
                die "Не удалось записать подтверждённый ключ."
            fi
            chmod 600 "$HOME/.ssh/known_hosts"
            SSH_HOST_CHECK=yes
            echo "Старый ключ удалён, подтверждённый ключ сохранён."
            if ! check_remote; then
                cat "$ssh_log" >&2
                rm -f "$ssh_log" "$key_file"
                die "Повторная SSH-проверка не удалась."
            fi
        else
            rm -f "$ssh_log" "$key_file"
            die "SSH недоступен, пароль неверный или машина не Linux."
        fi
    fi
    cat "$ssh_log"
    rm -f "$ssh_log" "$key_file"

    echo "Копирование run_deb в домашний каталог $remote_user..."
    remote_tmp="run_deb.upload.$$"
    sshpass -e scp -o StrictHostKeyChecking=yes -o PreferredAuthentications=password,keyboard-interactive -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 "$run_file" "$target:$remote_tmp" ||
        die "Не удалось скопировать run_deb."

    echo "Установка прав и запуск ~/run_deb..."
    sshpass -e ssh -t -o StrictHostKeyChecking=yes -o PreferredAuthentications=password,keyboard-interactive -o PubkeyAuthentication=no -o NumberOfPasswordPrompts=1 "$target" "set -e; cd \"\$HOME\"; mv -f '$remote_tmp' run_deb; chmod +x run_deb; exec ./run_deb" ||
        die "run_deb завершился с ошибкой (временный файл мог остаться в домашнем каталоге)."
    unset SSHPASS
    echo "run_deb успешно завершён."
}

usage()
{
    echo "Usage: doas $0 {create|reset-password|start|stop|restart|status|delete|install}"
}

main()
{
    command="${1:-}"
    if [ "$command" = install ]; then
        install_remote
        return
    fi
    need_root "$@"
    check_tools
    case "$command" in
        create)  create_vm ;;
         reset-password) reset_password_seed ;;
        start)   start_vm ;;
        stop)    stop_vm ;;
        restart) stop_vm; start_vm ;;
        status)  status_vm ;;
        delete)  delete_vm ;;
        *)       usage; exit 2 ;;
    esac
}

main "$@"
