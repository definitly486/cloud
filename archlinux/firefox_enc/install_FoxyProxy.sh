#!/bin/sh
cd $HOME 
if ! [  -f "$HOME/FoxyProxy_2026-07-09.json.enc" ]; then
    wget https://github.com/definitly486/definitly486/releases/download/FoxyProxy.json/FoxyProxy_2026-07-09.json.enc 
fi
openssl enc -aes-256-cbc -pbkdf2 -iter 100000 -e -d -in FoxyProxy_2026-07-09.json.enc   -out FoxyProxy_2026-07-09.json 
