#!/bin/sh

if [ "$(id -u)" -eq 0 ]; then
    echo "Предупреждение: не запускайте этот скрипт от root." >&2
    exit 1
fi

mkdir -p $HOME/.config
cp -R openbox $HOME/.config
cp -R tint2 $HOME/.config
cp -R icons $HOME/.config
cp dzenconkyrc $HOME/.dzenconkyrc
cp screenrc $HOME/.screenrc
cp xxkbrc  $HOME/.xxkbrc
cp zshrc   $HOME/.zshrc
cp p10k.zsh   $HOME/.p10k.zsh
mkdir -p $HOME/.gnupg
cp gpg-agent.conf $HOME/.gnupg
mkdir -p $HOME/.local/share/applications/
cp gpg-decrypt.desktop $HOME/.local/share/applications/
mkdir -p $HOME/.local/bin
cp gpg-decrypt-gui $HOME/.local/bin
chmod +x $HOME/.local/bin/gpg-decrypt-gui
update-desktop-database $HOME/.local/share/applications  
mkdir -p $HOME/.local/bin 
curl -fL -o "$HOME/.local/bin/yt-dlp" "https://github.com/yt-dlp/yt-dlp/releases/download/2026.12.12/yt-dlp_linux"
chmod +x $HOME/.local/bin/yt-dlp
mkdir -p $HOME/2TB
sudo cp mount-ntfs-2TB.sh /usr/bin/mount-ntfs-2TB
sudo mkdir -p /usr/share/file-manager/actions
sudo cp openinterminal.desktop /usr/share/file-manager/actions
sudo cp screen_pcmanfm.sh /usr/bin
sudo cp dzenconky /usr/bin
sudo cp screen_check.sh /usr/bin
chsh -s "$(which zsh)"
sudo timedatectl set-timezone Europe/Moscow
sudo cp yt-download.sh /usr/bin/yt-download
cat <<'EOF' >> $HOME/.zprofile
if [[ -z "$DISPLAY" ]] && [[ "${XDG_VTNR:-0}" -eq 1 ]]; then
    exec startx
fi
EOF

curl -fL -o "$HOME/kodigui-linux-x86_64.tar.gz" "https://github.com/definitly486/KodiGui/releases/download/v1.0.3/kodigui-linux-x86_64.tar.gz"
tar -xzf "$HOME/kodigui-linux-x86_64.tar.gz" -C "$HOME"
curl -fL -o "$HOME/zapret2-manager-1.0.0-1-x86_64.pkg.tar.zst" "https://github.com/definitly486/zapret2-manager/releases/download/v1.0.1/zapret2-manager-1.0.0-1-x86_64.pkg.tar.zst"
sudo pacman -U --noconfirm "$HOME/zapret2-manager-1.0.0-1-x86_64.pkg.tar.zst"
curl -fL -o "$HOME/yay-bin-13.1.1-1-x86_64.pkg.tar.zst"               "https://github.com/definitly486/cloud/releases/download/yay-bin/yay-bin-13.1.1-1-x86_64.pkg.tar.zst"
sudo pacman -U --noconfirm "$HOME/yay-bin-13.1.1-1-x86_64.pkg.tar.zst"
curl -fL -o "$HOME/kodigui-1.0.0-2-x86_64.pkg.tar.zst"               "https://github.com/definitly486/KodiGui/releases/download/arch/kodigui-1.0.0-2-x86_64.pkg.tar.zst"
sudo pacman -U --noconfirm "$HOME/kodigui-1.0.0-2-x86_64.pkg.tar.zst"
curl -fL -o "$HOME/zsh-theme-powerlevel10k-1.1.21.0-1-x86_64.pkg.tar.zst"               "https://github.com/definitly486/cloud/releases/download/powerlevel10k/zsh-theme-powerlevel10k-1.1.21.0-1-x86_64.pkg.tar.zst"
sudo pacman -U --noconfirm "$HOME/zsh-theme-powerlevel10k-1.1.21.0-1-x86_64.pkg.tar.zst"
sudo ./install_obmenu_generator.sh
../firefox_enc/install.sh
./install_tor-snowflake-manager.sh
sudo ./setup_host_ssh.sh
./ntfs-2tb-shortcuts/install.sh

