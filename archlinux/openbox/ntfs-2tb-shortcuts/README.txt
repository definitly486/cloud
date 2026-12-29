Установка ярлыков для пользователя vcore (Debian 13)

Из каталога распакованного архива выполните:

mkdir -p ~/.local/share/applications ~/.local/share/icons
install -m 644 applications/*.desktop ~/.local/share/applications/
install -m 644 icons/*.png ~/.local/share/icons/
chmod +x ~/.local/share/applications/mount-ntfs-2tb.desktop
chmod +x ~/.local/share/applications/unmount-ntfs-2tb.desktop

Ярлыки запускаются в терминале (Terminal=true), чтобы sudo мог запросить пароль.
Если sudo настроен без пароля, команды выполнятся без дополнительного ввода.
