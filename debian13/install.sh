#!/bin/sh
set -u

if [ "$(id -u)" -ne 0 ]; then
    echo "Ошибка: этот скрипт нужно запускать только от root (например: sudo $0 или doas $0)." >&2
    exit 1
fi


TARGET_USER="vcore"
USER_HOME="/home/${TARGET_USER}"
NET_IFACE="${NET_IFACE:-enp0s10}"
LOG_FILE="/var/log/vcore-setup.log"
LOCK_TIMEOUT=300
MIRROR="http://mirror.truenetwork.ru"

if [ "$(id -u)" -ne 0 ]; then
  echo "Запусти скрипт от root." >&2
  exit 1
fi

if [ "${1:-}" != "--worker" ]; then
  SCRIPT_PATH="$(readlink -f "$0" 2>/dev/null || printf '%s' "$0")"
  nohup sh "$SCRIPT_PATH" --worker >>"$LOG_FILE" 2>&1 </dev/null &
  echo "Запущено в фоне (PID $!). Лог: $LOG_FILE"
  exit 0
fi

log() {
  printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

run_step() {
  desc="$1"
  shift
  log "НАЧАЛО: $desc"
  if "$@"; then
    log "OK: $desc"
    return 0
  else
    rc=$?
    log "ОШИБКА (код $rc): $desc — продолжаю выполнение"
    return "$rc"
  fi
}

lock_holder_pids() {
  locks="/var/lib/apt/lists/lock /var/lib/dpkg/lock /var/lib/dpkg/lock-frontend /var/cache/apt/archives/lock"
  for fd in /proc/[0-9]*/fd/*; do
    target="$(readlink "$fd" 2>/dev/null)" || continue
    for lf in $locks; do
      if [ "$target" = "$lf" ]; then
        pid="${fd#/proc/}"
        pid="${pid%%/*}"
        printf '%s\n' "$pid"
      fi
    done
  done | sort -u
}

wait_for_apt_locks() {
  waited=0
  while [ "$waited" -lt "$LOCK_TIMEOUT" ]; do
    pids="$(lock_holder_pids)"
    if [ -z "$pids" ]; then
      return 0
    fi
    if [ "$waited" -eq 0 ]; then
      pids_line="$(printf '%s' "$pids" | tr '\n' ' ')"
      log "Ожидание освобождения APT/dpkg lock (PID: ${pids_line}, лимит ${LOCK_TIMEOUT}с)..."
    fi
    sleep 5
    waited=$((waited + 5))
  done
  log "ПРЕДУПРЕЖДЕНИЕ: APT/dpkg lock всё ещё занят спустя ${LOCK_TIMEOUT}с"
  return 1
}

if ! id "$TARGET_USER" >/dev/null 2>&1; then
  log "ОШИБКА: пользователь $TARGET_USER не найден"
  exit 1
fi

if [ -f "./run_deb" ] && [ "$(readlink -f ./run_deb 2>/dev/null)" != "${USER_HOME}/run_deb" ]; then
  cp -f ./run_deb "${USER_HOME}/run_deb" && chown "${TARGET_USER}:${TARGET_USER}" "${USER_HOME}/run_deb"
  log "OK: run_deb скопирован в ${USER_HOME}/run_deb"
fi

log "===== Начало настройки Debian 13 (trixie) ====="

run_step "Добавление ${TARGET_USER} в группу sudo" usermod -aG sudo "$TARGET_USER"
run_step "Создание каталога sources.list.d" mkdir -p /etc/apt/sources.list.d

if [ -f /etc/apt/sources.list ]; then
  run_step "Отключение старого /etc/apt/sources.list" \
    mv -f /etc/apt/sources.list /etc/apt/sources.list.disabled
fi

cat >/etc/apt/sources.list.d/debian.sources <<EOF
Types: deb
URIs: ${MIRROR}/debian
Suites: trixie trixie-updates trixie-backports
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: ${MIRROR}/debian-security
Suites: trixie-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
log "OK: записан /etc/apt/sources.list.d/debian.sources"

wait_for_apt_locks || true
run_step "Очистка кэша apt" \
  apt-get -o "DPkg::Lock::Timeout=${LOCK_TIMEOUT}" clean

wait_for_apt_locks || true
run_step "Обновление индексов apt (лимит 10 минут)" \
  timeout 600 apt-get -o "DPkg::Lock::Timeout=${LOCK_TIMEOUT}" -o Acquire::Retries=3 update

wait_for_apt_locks || true
run_step "Установка графических и сетевых пакетов (лимит 30 минут)" \
  env DEBIAN_FRONTEND=noninteractive timeout 1800 apt-get \
  -o "DPkg::Lock::Timeout=${LOCK_TIMEOUT}" \
  -o Acquire::Retries=3 \
  -o Dpkg::Options::=--force-confold \
  install -y \
  jwm xorg git curl firefox-esr-l10n-ru l3afpad mc \
  pcmanfm qemu-utils qemu-system-x86 jgmenu alacritty \
  sudo pipewire wireplumber pipewire-audio pasystray pavucontrol \
  arqiver screen libqt6webenginewidgets6 netplan.io openbox tint2 dzen2 \
  feh conky-all xxkb xdg-utils zsh zsh-theme-powerlevel9k \
  zsh-autosuggestions zsh-syntax-highlighting \
  libcap-dev build-essential libnetfilter-queue-dev libmnl-dev \
  libluajit-5.1-dev zlib1g-dev libnetfilter-queue1 libluajit-5.1-2 \
  nftables ipset sshpass doas lm-sensors arp-scan cmake gnupg mpv

run_step "Добавление ${TARGET_USER} в группу audio" usermod -aG audio "$TARGET_USER"

printf 'permit nopass %s as root\n' "$TARGET_USER" >/etc/doas.conf
run_step "Назначение владельца /etc/doas.conf" chown root:root /etc/doas.conf
run_step "Установка прав /etc/doas.conf" chmod 0400 /etc/doas.conf

run_step "Создание каталога getty@tty1.service.d" mkdir -p /etc/systemd/system/getty@tty1.service.d
cat >/etc/systemd/system/getty@tty1.service.d/override.conf <<EOF
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin ${TARGET_USER} --noclear %I \$TERM
EOF
log "OK: записан override.conf для getty@tty1"

run_step "Создание каталога netplan" mkdir -p /etc/netplan
cat >/etc/netplan/50-cloud-init.yaml <<EOF
network:
  version: 2
  ethernets:
    ${NET_IFACE}:
      dhcp4: true
EOF
log "OK: записан /etc/netplan/50-cloud-init.yaml"
run_step "Установка прав netplan-конфигурации" chmod 0600 /etc/netplan/50-cloud-init.yaml
if command -v netplan >/dev/null 2>&1; then
  run_step "Проверка конфигурации netplan" netplan generate
fi

cat >"${USER_HOME}/.xinitrc" <<'EOF'
#!/bin/sh
setxkbmap -layout us,ru -option grp:alt_shift_toggle &
tint2 &
dzenconky &
exec openbox-session
EOF
run_step "Назначение владельца .xinitrc" chown "${TARGET_USER}:${TARGET_USER}" "${USER_HOME}/.xinitrc"
run_step "Установка прав .xinitrc" chmod 0755 "${USER_HOME}/.xinitrc"

if [ -f /etc/jwm/system.jwmrc ]; then
  run_step "Копирование системного system.jwmrc" cp -f /etc/jwm/system.jwmrc "${USER_HOME}/.jwmrc"
else
  log "ПРЕДУПРЕЖДЕНИЕ: /etc/jwm/system.jwmrc не найден"
  touch "${USER_HOME}/.jwmrc"
fi
run_step "Назначение владельца .jwmrc" chown "${TARGET_USER}:${TARGET_USER}" "${USER_HOME}/.jwmrc"

log "===== Настройка завершена. Проверь сообщения ОШИБКА/ПРЕДУПРЕЖДЕНИЕ выше. ====="
log "Журнал сохранён: ${LOG_FILE}"
