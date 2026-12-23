#!/bin/sh

# Скрипт рассчитан на запуск от root по SSH на Debian 13 (trixie).
# Ошибка отдельной команды не завершает скрипт и не закрывает SSH-сессию.
# Полный журнал: /var/log/vcore-setup.log

NET_IFACE="enp0s10"

PACKAGES="
jwm xorg git curl firefox-esr-l10n-ru l3afpad mc
pcmanfm qemu-utils qemu-system-x86 jgmenu alacritty
sudo pipewire wireplumber pipewire-audio pasystray pavucontrol
arqiver screen libqt6webenginewidgets6 netplan.io openbox tint2 dzen2
feh conky-all xxkb xdg-utils zsh zsh-theme-powerlevel9k zsh-autosuggestions zsh-syntax-highlighting
libcap-dev build-essential libnetfilter-queue-dev libmnl-dev libluajit-5.1-dev zlib1g-dev
libnetfilter-queue1 libluajit-5.1-2 nftables ipset sshpass doas lm-sensors arp-scan
"

if [ "$(id -u)" -ne 0 ]; then
    echo "Запусти скрипт от root: su -c './install.sh' или sudo ./install.sh"
    exit 1
fi

# Отсоединяемся от SSH только при обычном запуске.
# Повторный запуск внутри nohup не создаёт ещё один фоновый процесс.
if [ "${INSTALL_SH_BACKGROUND:-0}" != "1" ]; then
    INSTALL_SH_BACKGROUND=1
    export INSTALL_SH_BACKGROUND
    nohup sh "$0" "$@" </dev/null >/dev/null 2>&1 &
    echo "Настройка запущена в фоне. Журнал: /var/log/vcore-setup.log"
    exit 0
fi

LOG_FILE="/var/log/vcore-setup.log"
mkdir -p /var/log
touch "$LOG_FILE" 2>/dev/null || LOG_FILE="/tmp/vcore-setup.log"

log() {
    printf '%s %s\n' "$(date '+%F %T' 2>/dev/null)" "$*" | tee -a "$LOG_FILE"
}

run_plain() {
    description=$1
    shift

    log "НАЧАЛО: $description"
    # Сохраняем stdout и stderr КАЖДОЙ команды в общий журнал.
    # Статус команды читаем сразу после её завершения (без конвейера),
    # поэтому решение совместимо с POSIX sh.
    "$@" >>"$LOG_FILE" 2>&1
    result=$?

    if [ "$result" -eq 0 ]; then
        log "OK: $description"
    else
        log "ОШИБКА (код $result): $description — продолжаю выполнение"
    fi
    return 0
}

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)

# Копируем run_deb в домашний каталог пользователя устанавливаемой системы.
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
        log "ПРЕДУПРЕЖДЕНИЕ: домашний каталог vcore или файл run_deb не найден"
    fi
fi

log "===== Начало настройки Debian 13 (trixie) ====="

# Добавление пользователя в sudo.
if id vcore >/dev/null 2>&1; then
    run_plain "Добавление vcore в группу sudo" usermod -aG sudo vcore
else
    log "ПРЕДУПРЕЖДЕНИЕ: пользователь vcore не найден; пропускаю usermod"
fi

# Настройка зеркала Debian 13 (trixie) в формате deb822.
run_plain "Создание каталога sources.list.d" mkdir -p /etc/apt/sources.list.d

if [ -f /etc/apt/sources.list ]; then
    run_plain "Отключение старого /etc/apt/sources.list" \
        mv /etc/apt/sources.list /etc/apt/sources.list.disabled
fi

if cat > /etc/apt/sources.list.d/debian.sources <<'EOF'
Types: deb
URIs: https://truenetwork.ru
Suites: trixie trixie-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: https://truenetwork.ru
Suites: trixie-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
then
    log "OK: записан /etc/apt/sources.list.d/debian.sources"
    run_plain "Очистка кэша apt" apt-get clean
else
    log "ОШИБКА: не удалось записать /etc/apt/sources.list.d/debian.sources"
fi

# Ограничиваем время ожидания apt, чтобы процесс не зависал бесконечно.
if command -v timeout >/dev/null 2>&1; then
    run_plain "Обновление индексов apt (лимит 10 минут)" \
        timeout 600 apt-get -o Acquire::Retries=2 update

    # shellcheck disable=SC2086
    run_plain "Установка графических и сетевых пакетов (лимит 30 минут)" \
        timeout 1800 env DEBIAN_FRONTEND=noninteractive apt-get \
        -o Dpkg::Options::=--force-confold install -y $PACKAGES
else
    log "ПРЕДУПРЕЖДЕНИЕ: timeout не найден; apt запускается без ограничения времени"
    run_plain "Обновление индексов apt" apt-get -o Acquire::Retries=2 update
    # shellcheck disable=SC2086
    run_plain "Установка пакетов" \
        env DEBIAN_FRONTEND=noninteractive apt-get install -y $PACKAGES
fi

if id vcore >/dev/null 2>&1; then
    run_plain "Добавление vcore в группу audio" usermod -aG audio vcore
fi

if printf '%s\n' "permit persist vcore as root" > /etc/doas.conf; then
    run_plain "Назначение владельца /etc/doas.conf" chown root:root /etc/doas.conf
    run_plain "Установка прав /etc/doas.conf" chmod 0600 /etc/doas.conf
else
    log "ОШИБКА: не удалось записать /etc/doas.conf"
fi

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

# Настройка сети.
run_plain "Создание каталога netplan" mkdir -p /etc/netplan

# Проверь имя сетевого интерфейса командой: ip -br link
if cat > /etc/netplan/50-cloud-init.yaml <<EOF
network:
  version: 2
  ethernets:
    $NET_IFACE:
      dhcp4: true
      dhcp6: true
EOF
then
    log "OK: записан /etc/netplan/50-cloud-init.yaml"
else
    log "ОШИБКА: не удалось записать конфигурацию netplan"
fi

run_plain "Установка прав netplan-конфигурации" chmod 600 /etc/netplan/50-cloud-init.yaml

if command -v timeout >/dev/null 2>&1; then
    run_plain "Проверка конфигурации netplan" timeout 30 netplan generate
else
    run_plain "Проверка конфигурации netplan" netplan generate
fi

# ВАЖНО: netplan apply здесь намеренно НЕ запускается.
# При запуске через SSH он может изменить сетевой интерфейс/маршрут
# и оборвать SSH. Применить сеть безопаснее отдельно после проверки
# интерфейса и наличия доступа к консоли VM.

# Настройка X-сессии и JWM.
if [ -d /home/vcore ]; then
    if cat > /home/vcore/.xinitrc <<'EOF'
#!/bin/sh
setxkbmap -layout us,ru -option "grp:alt_shift_toggle,grp_led:scroll" -variant ",winkeys" &
dzenconky &
tint2 &
exec openbox-session
EOF
    then
        run_plain "Назначение владельца .xinitrc" chown vcore:vcore /home/vcore/.xinitrc
        run_plain "Установка прав .xinitrc" chmod +x /home/vcore/.xinitrc
    else
        log "ОШИБКА: не удалось создать /home/vcore/.xinitrc"
    fi

    if [ -f /etc/jwm/system.jwmrc ]; then
        run_plain "Копирование системного JWM-конфига" cp /etc/jwm/system.jwmrc /home/vcore/.jwmrc
    else
        log "ПРЕДУПРЕЖДЕНИЕ: /etc/jwm/system.jwmrc не найден"
    fi

    if [ -f "$SCRIPT_DIR/jwmrc" ]; then
        run_plain "Копирование пользовательского jwmrc" cp "$SCRIPT_DIR/jwmrc" /home/vcore/.jwmrc
    else
        log "ПРЕДУПРЕЖДЕНИЕ: файл $SCRIPT_DIR/jwmrc не найден; оставляю системный конфиг"
    fi

    if [ -f /home/vcore/.jwmrc ]; then
        run_plain "Назначение владельца .jwmrc" chown vcore:vcore /home/vcore/.jwmrc
    fi
else
    log "ПРЕДУПРЕЖДЕНИЕ: /home/vcore не найден; пропускаю настройку JWM"
fi

# Настройка раскладки выполняется только при наличии графической сессии.
case "${XDG_CURRENT_DESKTOP:-}" in
    *GNOME*)
        if command -v gsettings >/dev/null 2>&1; then
            run_plain "Настройка раскладки GNOME" \
                gsettings set org.gnome.desktop.input-sources sources \
                "[('xkb', 'us'), ('xkb', 'ru')]"
            run_plain "Настройка переключения GNOME" \
                gsettings set org.gnome.desktop.input-sources xkb-options \
                "['grp:alt_shift_toggle']"
        else
            log "ПРЕДУПРЕЖДЕНИЕ: gsettings не найден"
        fi
        ;;
    *KDE*)
        if command -v kwriteconfig6 >/dev/null 2>&1; then
            run_plain "Настройка раскладки KDE" \
                kwriteconfig6 --file kxkbrc --group Layout --key LayoutList "us,ru"
            run_plain "Включение раскладки KDE" \
                kwriteconfig6 --file kxkbrc --group Layout --key Use true
            run_plain "Настройка переключения KDE" \
                kwriteconfig6 --file kxkbrc --group Layout --key Options "grp:alt_shift_toggle"
        else
            log "ПРЕДУПРЕЖДЕНИЕ: kwriteconfig6 не найден"
        fi
        ;;
    *)
        if [ -n "${DISPLAY:-}" ] && command -v setxkbmap >/dev/null 2>&1; then
            run_plain "Настройка раскладки X11" \
                setxkbmap -layout "us,ru" -option "grp:alt_shift_toggle"
        fi
        ;;
esac

log "===== Настройка завершена. Проверь сообщения ОШИБКА/ПРЕДУПРЕЖДЕНИЕ выше. ====="
log "Журнал сохранён: $LOG_FILE"
exit 0
