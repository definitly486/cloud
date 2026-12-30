
#!/usr/bin/env bash
set -Eeuo pipefail

SYSTEM_URL="${SYSTEM_URL:-http://192.168.8.45/lineage-20.0-20260927-GAPPS-waydroid_x86_64-system.zip}"
VENDOR_URL="${VENDOR_URL:-http://192.168.8.45/lineage-20.0-20261022-MAINLINE-waydroid_x86_64-vendor.zip}"

IMG_DIR=/etc/waydroid-extra/images
CACHE=/var/cache/waydroid-installer
VERSION=20260927

info(){ printf '\n\033[1;32m[INFO]\033[0m %s\n' "$*"; }
warn(){ printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
die(){ printf '\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; exit 1; }

usage(){
cat <<'EOF'
Waydroid Manager for Arch Linux

Использование:
  sudo ./install_waydroid_arch.sh [команда]

Команды:
  install     Установка и инициализация
  reinstall   Повторная установка образов
  gui         Запуск Android через Weston в X11
  gui-stop    Закрыть Weston
  start       Запуск контейнера
  stop        Остановка контейнера
  restart     Перезапуск контейнера
  status      Состояние Waydroid
  logs        Журнал контейнера
  help        Справка

Переменные:
  SYSTEM_URL  URL ZIP с system.img
  VENDOR_URL  URL ZIP с vendor.img

Пример:
  sudo env VENDOR_URL="http://192.168.8.45/vendor.zip" \
    ./install_waydroid_arch.sh install

GUI:
  ./install_waydroid_arch.sh gui
EOF
}

check_root(){
 [[ $EUID -eq 0 ]] || die "Запусти через sudo или doas."
}

check_os(){
 source /etc/os-release

 [[ ${ID:-} == arch ]] || die "Требуется Arch Linux."
 [[ $(uname -m) == x86_64 ]] || die "Требуется x86_64."
 command -v systemctl >/dev/null || die "Требуется systemd."
}

packages(){
 info "Обновление системы и установка зависимостей..."

 pacman -Syu --needed --noconfirm \
   ca-certificates \
   curl \
   unzip \
   kmod \
   weston \
   xorg-xwayland \
   waydroid

 info "Пакеты установлены."
}

binder(){
 info "Проверка Binder..."

 if [[ ! -e /dev/binder && ! -e /dev/binderfs ]]; then
   modprobe binder_linux devices=binder,hwbinder,vndbinder 2>/dev/null || \
   modprobe binder_linux 2>/dev/null || true
 fi

 if [[ ! -e /dev/binder && ! -e /dev/binderfs ]]; then
   warn "Binder не обнаружен."
   warn "Проверь поддержку binder_linux в ядре."
 else
   info "Binder обнаружен."
 fi
}

download(){
 local url=$1
 local out=$2

 if [[ -s $out ]] && unzip -tq "$out" >/dev/null 2>&1; then
   info "Используется кэш: $out"
   return
 fi

 rm -f "$out.part"

 info "Загрузка: $url"

 curl --fail --location --retry 3 \
   --continue-at - \
   --output "$out.part" "$url"

 unzip -tq "$out.part" >/dev/null || \
   die "Повреждённый ZIP: $out.part"

 mv -f "$out.part" "$out"
}

extract_image(){
 local archive=$1
 local name=$2
 local dest=$3
 local member

 member=$(unzip -Z1 "$archive" | awk -v n="$name" '
   {
     sub(/\r$/, "")
     if ($0 == n || $0 ~ ("/" n "$")) {
       print
       exit
     }
   }
 ')

 [[ -n $member ]] || die "В архиве не найден $name"

 info "Распаковка $name..."

 unzip -p "$archive" "$member" > "$dest"

 [[ -s $dest ]] || die "$name пустой."
}

setup_launcher(){
 info "Создание ярлыка Waydroid..."

 mkdir -p /usr/local/share/applications
 mkdir -p /usr/local/bin

 install -m 0755 "$0" \
   /usr/local/bin/waydroid-arch-manager

 cat > /usr/local/bin/waydroid-weston-launch <<'EOF'
#!/usr/bin/env bash
exec /usr/local/bin/waydroid-arch-manager gui
EOF

 chmod 0755 /usr/local/bin/waydroid-weston-launch

 cat > /usr/local/share/applications/waydroid-weston.desktop <<'EOF'
[Desktop Entry]
Type=Application
Name=Waydroid (Weston)
Comment=Android через Weston в X11
Exec=/usr/local/bin/waydroid-weston-launch
Icon=waydroid
Terminal=false
Categories=System;Emulator;
StartupNotify=true
EOF

 info "Ярлык создан."
}

install_images(){
 mkdir -p "$CACHE" "$IMG_DIR"

 download "$SYSTEM_URL" "$CACHE/system.zip"
 download "$VENDOR_URL" "$CACHE/vendor.zip"

 local stage
 stage=$(mktemp -d "$IMG_DIR/.install.XXXXXX")

 trap 'rm -rf "$stage"' RETURN

 extract_image "$CACHE/system.zip" \
   system.img "$stage/system.img"

 extract_image "$CACHE/vendor.zip" \
   vendor.img "$stage/vendor.img"

 chmod 0644 "$stage/system.img" "$stage/vendor.img"

 info "Остановка контейнера..."
 systemctl stop waydroid-container.service 2>/dev/null || true

 mv -f "$stage/system.img" "$IMG_DIR/system.img"
 mv -f "$stage/vendor.img" "$IMG_DIR/vendor.img"

 rmdir "$stage"
 trap - RETURN

 info "Инициализация Waydroid..."

 waydroid init -f

 systemctl enable --now waydroid-container.service

 info "Waydroid установлен."
}

gui(){
 [[ $EUID -ne 0 ]] || die "GUI запускай без sudo."
 [[ -n ${DISPLAY:-} ]] || die "DISPLAY не задан. Нужна X11-сессия."

 command -v weston >/dev/null || die "Weston не установлен."
 command -v waydroid >/dev/null || die "Waydroid не установлен."

 local runtime=${XDG_RUNTIME_DIR:-/run/user/$UID}
 [[ -d $runtime ]] || die "Не найден XDG_RUNTIME_DIR."

 export XDG_RUNTIME_DIR="$runtime"

 local socket=waydroid-weston
 local pidfile="$runtime/waydroid-weston.pid"

 [[ ! -S "$runtime/$socket" ]] || \
   die "Weston уже запущен: $runtime/$socket"

 info "Запуск Weston..."

 weston \
   --backend=vnc \
   --address=127.0.0.1 \
   --port=5900 \
   --disable-transport-layer-security \
   --socket="$socket" \
   --width=1280 \
   --height=768 \
   --idle-time=0 &

 local pid=$!
 echo "$pid" > "$pidfile"

 cleanup(){
   waydroid session stop >/dev/null 2>&1 || true
   kill "$pid" 2>/dev/null || true
   rm -f "$pidfile"
 }

 trap cleanup EXIT INT TERM

 local i

 for ((i=0; i<60; i++)); do
   kill -0 "$pid" 2>/dev/null || die "Weston завершился."
   [[ -S "$runtime/$socket" ]] && break
   sleep 0.25
 done

 [[ -S "$runtime/$socket" ]] || die "Сокет Weston не создан."

 export WAYLAND_DISPLAY="$socket"

 info "Запуск Waydroid session..."

 waydroid session start &
 local session_pid=$!

 for ((i=0; i<120; i++)); do
   if waydroid status 2>/dev/null | \
      grep -Eq 'Session:[[:space:]]*RUNNING'; then
     break
   fi

   kill -0 "$pid" 2>/dev/null || die "Weston завершился."
   sleep 1
 done

 waydroid status 2>/dev/null | \
   grep -Eq 'Session:[[:space:]]*RUNNING' || \
   die "Waydroid session не запустилась."

 info "Запуск Android GUI..."

 waydroid show-full-ui

 wait "$pid"
}

gui_stop(){
 local runtime=${XDG_RUNTIME_DIR:-/run/user/$UID}
 local pidfile="$runtime/waydroid-weston.pid"

 [[ -f $pidfile ]] || die "PID Weston не найден."

 local pid
 read -r pid < "$pidfile"

 [[ $pid =~ ^[0-9]+$ ]] || die "Некорректный PID."

 if [[ -r /proc/$pid/cmdline ]] && \
    tr '\0' ' ' < "/proc/$pid/cmdline" | \
    grep -q 'weston.*waydroid-weston'; then
   kill "$pid"
   rm -f "$pidfile"
   info "Weston остановлен."
 else
   die "Процесс Weston не найден."
 fi
}

main(){
 local cmd=${1:-install}

 case "$cmd" in

 help|-h|--help)
   usage
   ;;

 gui)
   gui
   ;;

 gui-stop)
   gui_stop
   ;;

 install|reinstall)
   check_root
   check_os

   if [[ $cmd == install ]]; then
     packages
   fi

   command -v waydroid >/dev/null || \
     die "Waydroid не установлен."

   command -v unzip >/dev/null || \
     die "Установи unzip."

   binder
   install_images
   setup_launcher

   printf '\nУстановка завершена.\n'
   printf 'Запуск GUI:\n'
   printf '  waydroid-weston-launch\n'
   ;;

 start|stop|restart)
   check_root
   systemctl "$cmd" waydroid-container.service
   ;;

 status)
   waydroid status
   systemctl --no-pager status waydroid-container.service
   ;;

 logs)
   check_root
   journalctl -u waydroid-container.service -f
   ;;

 *)
   usage
   die "Неизвестная команда: $cmd"
   ;;

 esac
}

main "$@"
