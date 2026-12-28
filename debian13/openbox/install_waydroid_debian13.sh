#!/usr/bin/env bash
set -Eeuo pipefail

SYSTEM_URL="${SYSTEM_URL:-http://192.168.8.45/lineage-20.0-20260927-GAPPS-waydroid_x86_64-system.zip}"
VENDOR_URL="${VENDOR_URL:-}"
IMG_DIR=/etc/waydroid-extra/images
CACHE=/var/cache/waydroid-installer
VERSION=20260927

info(){ printf '\n\033[1;32m[INFO]\033[0m %s\n' "$*"; }
warn(){ printf '\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
die(){ printf '\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; exit 1; }

usage(){
cat <<'EOF'
Использование: sudo ./install_waydroid_debian13.sh [команда]

 install    Установка и инициализация (по умолчанию)
 reinstall  Повторная инициализация образов
 gui        Запуск Android через Weston в X11 (без sudo)
 gui-stop   Закрыть Weston (без sudo)
 start      Запуск контейнера
 stop       Остановка контейнера
 restart    Перезапуск контейнера
 status     Состояние Waydroid
 logs       Журнал контейнера
 help       Справка

Переменные:
 SYSTEM_URL  URL ZIP с system.img
 VENDOR_URL  URL ZIP с vendor.img (желательно той же даты сборки)

Пример:
 sudo env VENDOR_URL="http://192.168.8.45/lineage-20.0-20260927-MAINLINE-waydroid_x86_64-vendor.zip" \
 ./install_waydroid_debian13.sh install

После установки в пользовательской графической сессии Wayland:
 waydroid session start
 waydroid show-full-ui
EOF
}

check_root(){
 [[ $EUID -eq 0 ]] || die "Запусти через sudo или doas."
}

check_os(){
 source /etc/os-release
 [[ ${ID:-} == debian && ${VERSION_ID:-} == 13 ]] || die "Требуется Debian 13."
 [[ $(dpkg --print-architecture) == amd64 ]] || die "Требуется архитектура amd64."
 command -v systemctl >/dev/null || die "Требуется systemd."
}

packages(){
 info "Подключение Debian trixie-backports..."
 if ! grep -RhsE '^[[:space:]]*deb[[:space:]].*[[:space:]]trixie-backports[[:space:]]|^[[:space:]]*Suites:.*\btrixie-backports\b' \
 /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null | grep -q .; then
 cat > /etc/apt/sources.list.d/waydroid-backports.sources <<'EOF'
Types: deb
URIs: https://deb.debian.org/debian
Suites: trixie-backports
Components: main
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF
 fi
 apt-get update
 DEBIAN_FRONTEND=noninteractive apt-get install -y ca-certificates curl unzip kmod weston xwayland
 DEBIAN_FRONTEND=noninteractive apt-get install -y -t trixie-backports waydroid
}

binder(){
 info "Проверка Binder..."
 if [[ ! -e /dev/binder && ! -e /dev/binderfs ]]; then
   modprobe binder_linux devices=binder,hwbinder,vndbinder 2>/dev/null || \
   modprobe binder_linux 2>/dev/null || true
 fi
 if [[ ! -e /dev/binder && ! -e /dev/binderfs ]]; then
   warn "Binder не обнаружен. Проверь поддержку binder_linux в ядре перед запуском."
 fi
}

download(){
 local url=$1 out=$2
 if [[ -s $out ]] && unzip -tq "$out" >/dev/null 2>&1; then
   info "Используется проверенный ZIP из кэша: $out"
   return
 fi
 info "Загрузка: $url"
 curl --fail --location --retry 3 --continue-at - \
   --output "$out.part" "$url"
 unzip -tq "$out.part" >/dev/null || die "Повреждённый ZIP: $out.part"
 mv -f "$out.part" "$out"
}

extract_image(){
 local archive=$1 name=$2 dest=$3 member
 member=$(unzip -Z1 "$archive" | awk -v n="$name" '
   {sub(/\r$/, ""); if ($0==n || $0 ~ ("/" n "$")) {print; exit}}')
 [[ -n $member ]] || die "В $archive не найден $name"
 info "Распаковка $name..."
 unzip -p "$archive" "$member" > "$dest"
 [[ -s $dest ]] || die "$name пустой"
}

setup_launcher(){
 local desktop_dir=/usr/local/share/applications
 mkdir -p "$desktop_dir"
 cat > "$desktop_dir/waydroid-weston.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Waydroid (Weston)
Comment=Android через Weston в X11
Exec=/usr/local/bin/waydroid-weston-launch
Icon=waydroid
Terminal=false
Categories=System;Emulator;
EOF
 install -m 0755 "$0" /usr/local/bin/waydroid-debian13-manager
 cat > /usr/local/bin/waydroid-weston-launch <<'EOF'
#!/usr/bin/env bash
exec /usr/local/bin/waydroid-debian13-manager gui
EOF
 chmod 0755 /usr/local/bin/waydroid-weston-launch
}
gui(){
 [[ $EUID -ne 0 ]] || die "GUI запускай от обычного пользователя, без sudo."
 [[ -n ${DISPLAY:-} ]] || die "Переменная DISPLAY не задана. Войди в X11."
 command -v weston >/dev/null || die "Weston не установлен."
 command -v waydroid >/dev/null || die "Waydroid не установлен."
 local runtime=${XDG_RUNTIME_DIR:-/run/user/$UID}
 [[ -d $runtime ]] || die "Не найден XDG_RUNTIME_DIR: $runtime"
 export XDG_RUNTIME_DIR="$runtime"
 local socket="waydroid-weston"
 local pidfile="$runtime/waydroid-weston.pid"
 if [[ -S $runtime/$socket ]]; then
   warn "Сокет Weston уже существует: $runtime/$socket"
   exit 1
 fi
 weston --backend=x11-backend.so --socket="$socket" --width=1024 --height=768 --idle-time=0 &
 local pid=$!
 echo "$pid" > "$pidfile"
 trap 'kill "$pid" 2>/dev/null || true; rm -f "$pidfile"' EXIT INT TERM
 local i
 for ((i=0;i<60;i++)); do
   kill -0 "$pid" 2>/dev/null || die "Weston завершился. Проверь журнал запуска."
   [[ -S $runtime/$socket ]] && break
   sleep 0.25
 done
 [[ -S $runtime/$socket ]] || die "Weston не создал Wayland-сокет."
 export WAYLAND_DISPLAY="$socket"
 waydroid session start &
 local session_pid=$!
 # Ждём именно готовности сессии, а не фиксированную задержку.
 for ((i=0;i<120;i++)); do
   if waydroid status 2>/dev/null | grep -Eq 'Session:[[:space:]]*RUNNING'; then break; fi
   kill -0 "$session_pid" 2>/dev/null || warn "Процесс запуска сессии завершился; проверяем состояние."
   sleep 1
 done
 waydroid status 2>/dev/null | grep -Eq 'Session:[[:space:]]*RUNNING' || die "Waydroid не запустился. Проверь waydroid log."
 waydroid show-full-ui
 wait "$pid"
}
gui_stop(){
 local pidfile="${XDG_RUNTIME_DIR:-/run/user/$UID}/waydroid-weston.pid"
 [[ -f $pidfile ]] || die "PID Weston не найден."
 local pid
 read -r pid < "$pidfile"
 [[ $pid =~ ^[0-9]+$ ]] || die "Некорректный PID."
 if [[ -r /proc/$pid/cmdline ]] && tr '\0' ' ' < "/proc/$pid/cmdline" | grep -q 'weston.*waydroid-weston'; then
   kill "$pid"
   rm -f "$pidfile"
 else
   die "Процесс Weston не найден."
 fi
}
install_images(){
 local vendor_default
 vendor_default="https://sourceforge.net/projects/waydroid/files/images/vendor/waydroid_x86_64/lineage-20.0-${VERSION}-MAINLINE-waydroid_x86_64-vendor.zip/download"
 VENDOR_URL="${VENDOR_URL:-$vendor_default}"
 mkdir -p "$CACHE" "$IMG_DIR"
 download "$SYSTEM_URL" "$CACHE/system.zip"
 download "$VENDOR_URL" "$CACHE/vendor.zip"
 local stage
 stage=$(mktemp -d "$IMG_DIR/.install.XXXXXX")
 extract_image "$CACHE/system.zip" system.img "$stage/system.img"
 extract_image "$CACHE/vendor.zip" vendor.img "$stage/vendor.img"
 systemctl stop waydroid-container.service 2>/dev/null || true
 chmod 0644 "$stage/system.img" "$stage/vendor.img"
 mv -f "$stage/system.img" "$IMG_DIR/system.img"
 mv -f "$stage/vendor.img" "$IMG_DIR/vendor.img"
 rmdir "$stage"
 info "Инициализация Waydroid..."
 waydroid init -f
 systemctl enable --now waydroid-container.service
 info "Waydroid установлен."
 warn "Если установленная версия waydroid init обращается к OTA, проверь /var/lib/waydroid/waydroid.cfg и waydroid log."
}

main(){
 local cmd=${1:-install}
 case "$cmd" in
 help|-h|--help) usage; return;;
 gui) gui;;
 gui-stop) gui_stop;;
 install|reinstall)
   check_root; check_os
   if [[ $cmd == install ]]; then packages; fi
   command -v waydroid >/dev/null || die "Waydroid не установлен. Выполни install."
   command -v unzip >/dev/null || die "Установи unzip."
   binder
   if [[ -n ${WAYLAND_DISPLAY:-} ]]; then info "Обнаружена сессия Wayland."; else warn "Для GUI войди в графическую сессию Wayland."; fi
   install_images
   printf '\nЗапуск от обычного пользователя:\n  ./install_waydroid_debian13.sh gui\n'
   ;;
 start|stop|restart) check_root; systemctl "$cmd" waydroid-container.service;;
 status) waydroid status; systemctl --no-pager status waydroid-container.service;;
 logs) check_root; journalctl -u waydroid-container.service -f;;
 *) usage; die "Неизвестная команда: $cmd";;
 esac
}
main "$@"

