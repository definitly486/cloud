#!/bin/sh
mkdir -p $HOME/.config
cp -R openbox $HOME/.config
cp -R tint2 $HOME/.config
cp dzenconkyrc $HOME/.dzenconkyrc
cp screenrc $HOME/.screenrc
cp xxkbrc  $HOME/.xxkbrc
cp zshrc   $HOME/.zshrc
sudo cp dzenconky /usr/bin
sudo cp screen_check.sh /usr/bin
chsh -s "$(which zsh)"
sudo timedatectl set-timezone Europe/Moscow
