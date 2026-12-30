#!/bin/sh

# Скрипт рассчитан на запуск от root по SSH в Arch Linux.
# Ошибка отдельной команды не завершает скрипт и не закрывает SSH-сессию.
# Полный журнал: /var/log/vcore-setup.log

if [ "$(id -u)" -ne 0 ]; then
    echo "Запусти скрипт от root: su -c './install.sh' или sudo ./install.sh"
    exit 1
fi

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
SCRIPT_PATH="$SCRIPT_DIR/$(basename -- "$0")"

# Отсоединяемся от SSH только при обычном запуске.
if [ "${INSTALL_SH_BACKGROUND:-0}" != "1" ]; then
    INSTALL_SH_BACKGROUND=1
    export INSTALL_SH_BACKGROUND
    nohup sh "$SCRIPT_PATH" "$@" </dev/null >/dev/null 2>&1 &
    echo "Настройка запущена в фоне. Журнал: /var/log/vcore-setup.log"
    exit 0
fi

LOG_FILE="/var/log/vcore-setup.log"
mkdir -p /var/log
touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/vcore-setup.log"

log() {
    printf '%s %s\n' "$(date '+%F %T' 2>/dev/null)" "$*" >>"$LOG_FILE"
}

run_plain() {
    description=$1
    shift

    log "НАЧАЛО: $description"
    "$@" >>"$LOG_FILE" 2>&1
    result=$?

    if [ "$result" -eq 0 ]; then
        log "OK: $description"
    else
        log "ОШИБКА (код $result): $description — продолжаю выполнение"
    fi
    return 0
}

log "===== Начало настройки Arch Linux ====="

# Копируем run_deb в домашний каталог пользователя vcore.
VCORE_HOME=""
if id vcore >/dev/null 2>&1; then
    VCORE_HOME=$(getent passwd vcore | cut -d: -f6)
    if [ -n "$VCORE_HOME" ] && [ -f "$SCRIPT_DIR/run_deb" ]; then
        if cp "$SCRIPT_DIR/run_deb" "$VCORE_HOME/run_deb"; then
            chown vcore:vcore "$VCORE_HOME/run_deb"
            chmod +x "$VCORE_HOME/run_deb"
            log "OK: run_deb скопирован в $VCORE_HOME/run_deb"
        else
            log "ОШИБКА: не удалось скопировать run_deb в $VCORE_HOME"
        fi
    else
        log "ПРЕДУПРЕЖДЕНИЕ: домашний каталог vcore или файл $SCRIPT_DIR/run_deb не найден"
    fi

    run_plain "Добавление vcore в группы wheel и audio" usermod -aG wheel,audio vcore
else
    log "ПРЕДУПРЕЖДЕНИЕ: пользователь vcore не найден; пропускаю настройку пользователя"
fi

# Настройка зеркала Arch Linux (mirror.truenetwork.ru).
run_plain "Создание каталога /etc/pacman.d" mkdir -p /etc/pacman.d

if [ -f /etc/pacman.d/mirrorlist ] && [ ! -f /etc/pacman.d/mirrorlist.bak ]; then
    run_plain "Резервная копия mirrorlist" \
        cp /etc/pacman.d/mirrorlist /etc/pacman.d/mirrorlist.bak
fi

if cat > /etc/pacman.d/mirrorlist <<'EOF'
# Основное зеркало TrueNetwork
Server = https://mirror.truenetwork.ru/archlinux/$repo/os/$arch

# Резервное официальное географическое зеркало Arch Linux
Server = https://geo.mirror.pkgbuild.com/$repo/os/$arch
EOF
then
    log "OK: записан /etc/pacman.d/mirrorlist"
else
    log "ОШИБКА: не удалось записать /etc/pacman.d/mirrorlist"
fi

PACKAGES="base-devel jwm xorg-server xorg-xinit xorg-setxkbmap git curl neatvnc
firefox firefox-i18n-ru l3afpad mc pcmanfm qemu-img qemu-system-x86 tigervnc 
jgmenu alacritty sudo opendoas pipewire wireplumber pipewire-pulse weston zenity
pipewire-alsa pasystray pavucontrol screen qt6-webengine openbox tint2 htop
dzen2 feh conky xdg-utils zsh zsh-autosuggestions zsh-syntax-highlighting
libcap libnetfilter_queue libmnl luajit zlib nftables ipset sshpass lm_sensors wget less arp-scan
mpv yt-dlp pipewire-jack noto-fonts xterm lxqt-archiver  pinentry gtk3 ex-vi-compat  github-cli
xfce4-terminal xxkb"





TIMEOUT_BIN=""
if command -v timeout >/dev/null 2>&1; then
    TIMEOUT_BIN="timeout"
else
    log "ПРЕДУПРЕЖДЕНИЕ: timeout не найден; pacman запускается без ограничения времени"
fi

KEYRING_READY=1
if [ ! -f /etc/pacman.d/gnupg/pubring.gpg ]; then
    log "НАЧАЛО: Инициализация pacman-key (лимит 5 минут)"
    if ${TIMEOUT_BIN:+$TIMEOUT_BIN 300} pacman-key --init >>"$LOG_FILE" 2>&1; then
        log "OK: Инициализация pacman-key (лимит 5 минут)"
    else
        log "ОШИБКА (код $?): Инициализация pacman-key (лимит 5 минут)"
        KEYRING_READY=0
    fi

    if [ "$KEYRING_READY" -eq 1 ]; then
        log "НАЧАЛО: Заполнение ключей archlinux (лимит 5 минут)"
        if ${TIMEOUT_BIN:+$TIMEOUT_BIN 300} pacman-key --populate archlinux >>"$LOG_FILE" 2>&1; then
            log "OK: Заполнение ключей archlinux (лимит 5 минут)"
        else
            log "ОШИБКА (код $?): Заполнение ключей archlinux (лимит 5 минут)"
            KEYRING_READY=0
        fi
    fi
fi

KEYRING_UPDATED=0
if [ "$KEYRING_READY" -eq 1 ]; then
    log "НАЧАЛО: Обновление ключей archlinux-keyring (лимит 10 минут)"
    if ${TIMEOUT_BIN:+$TIMEOUT_BIN 600} pacman -Sy --noconfirm --needed archlinux-keyring >>"$LOG_FILE" 2>&1; then
        log "OK: Обновление ключей archlinux-keyring (лимит 10 минут)"
        KEYRING_UPDATED=1
    else
        log "ОШИБКА (код $?): Обновление ключей archlinux-keyring (лимит 10 минут)"
    fi
fi

SYSTEM_UPDATED=0
if [ "$KEYRING_UPDATED" -eq 1 ]; then
    log "НАЧАЛО: Полное обновление системы (лимит 20 минут)"
    if ${TIMEOUT_BIN:+$TIMEOUT_BIN 1200} pacman -Syu --noconfirm >>"$LOG_FILE" 2>&1; then
        log "OK: Полное обновление системы (лимит 20 минут)"
        SYSTEM_UPDATED=1
    else
        log "ОШИБКА (код $?): Полное обновление системы (лимит 20 минут)"
    fi
fi

if [ "$SYSTEM_UPDATED" -eq 1 ]; then
    log "НАЧАЛО: Установка графических и сетевых пакетов (лимит 30 минут)"
    # shellcheck disable=SC2086
    if ${TIMEOUT_BIN:+$TIMEOUT_BIN 1800} pacman -S --noconfirm --needed $PACKAGES >>"$LOG_FILE" 2>&1; then
        log "OK: Установка графических и сетевых пакетов (лимит 30 минут)"
    else
        log "ОШИБКА (код $?): Установка графических и сетевых пакетов (лимит 30 минут)"
    fi
else
    log "ОШИБКА: установка пакетов пропущена из-за сбоя ключей или обновления системы"
fi



log "ПРИМЕЧАНИЕ: пакеты xxkb, arqiver и zsh-theme-powerlevel9k (или powerlevel10k) ставятся отдельно из AUR"

# Настройка doas.
if printf 'permit persist vcore as root\n' > /etc/doas.conf; then
    chown root:root /etc/doas.conf
    chmod 0600 /etc/doas.conf
    log "OK: настроен /etc/doas.conf"
else
    log "ОШИБКА: не удалось записать /etc/doas.conf"
fi

# Автовход vcore на tty1.
run_plain "Создание каталога getty@tty1.service.d" \
    mkdir -p /etc/systemd/system/getty@tty1.service.d

if cat > /etc/systemd/system/getty@tty1.service.d/override.conf <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin vcore --noclear %I $TERM
EOF
then
    log "OK: записан override.conf для getty@tty1"
else
    log "ОШИБКА: не удалось записать override.conf для getty@tty1"
fi

# Настройка сети через systemd-networkd (без restart/start, чтобы не оборвать SSH).
run_plain "Создание каталога /etc/systemd/network" mkdir -p /etc/systemd/network

NET_IFACE=$(ip -o link show 2>/dev/null | awk -F': ' '$2 != "lo" { sub(/@.*/, "", $2); print $2; exit }')
[ -n "$NET_IFACE" ] || NET_IFACE="enp0s10"
log "Выбран сетевой интерфейс для systemd-networkd: $NET_IFACE"

if cat > /etc/systemd/network/20-wired.network <<EOF
[Match]
Name=${NET_IFACE}

[Network]
DHCP=yes
EOF
then
    log "OK: записан /etc/systemd/network/20-wired.network"
else
    log "ОШИБКА: не удалось записать /etc/systemd/network/20-wired.network"
fi

run_plain "Включение systemd-networkd на автозагрузку" systemctl enable systemd-networkd
run_plain "Включение systemd-resolved на автозагрузку" systemctl enable systemd-resolved

# Настройка X-сессии (Openbox) и резервного конфига JWM.
if [ -n "$VCORE_HOME" ] && [ -d "$VCORE_HOME" ]; then
    if cat > "$VCORE_HOME/.xinitrc" <<'EOF'
#!/bin/sh
setxkbmap -layout us,ru -option "grp:alt_shift_toggle,grp_led:scroll" -variant ",winkeys" &
dzenconky &
tint2 &
exec openbox-session
EOF
    then
        run_plain "Назначение владельца .xinitrc" chown vcore:vcore "$VCORE_HOME/.xinitrc"
        run_plain "Установка прав .xinitrc" chmod +x "$VCORE_HOME/.xinitrc"
    else
        log "ОШИБКА: не удалось создать $VCORE_HOME/.xinitrc"
    fi

    if [ -f "$SCRIPT_DIR/jwmrc" ]; then
        run_plain "Копирование пользовательского jwmrc" cp "$SCRIPT_DIR/jwmrc" "$VCORE_HOME/.jwmrc"
        run_plain "Назначение владельца .jwmrc" chown vcore:vcore "$VCORE_HOME/.jwmrc"
    elif [ -f /etc/system.jwmrc ]; then
        run_plain "Копирование системного JWM-конфига" cp /etc/system.jwmrc "$VCORE_HOME/.jwmrc"
        run_plain "Назначение владельца .jwmrc" chown vcore:vcore "$VCORE_HOME/.jwmrc"
    else
        log "ПРЕДУПРЕЖДЕНИЕ: ни $SCRIPT_DIR/jwmrc, ни /etc/system.jwmrc не найдены"
    fi
else
    log "ПРЕДУПРЕЖДЕНИЕ: домашний каталог vcore не найден; пропускаю настройку X-сессии"
fi

if [ -n "${DISPLAY:-}" ] && command -v setxkbmap >/dev/null 2>&1; then
    run_plain "Настройка раскладки X11" \
        setxkbmap -layout "us,ru" -option "grp:alt_shift_toggle"
fi

log "===== Настройка завершена. Проверь сообщения ОШИБКА/ПРЕДУПРЕЖДЕНИЕ выше. ====="
log "Журнал сохранён: $LOG_FILE"
exit 0
