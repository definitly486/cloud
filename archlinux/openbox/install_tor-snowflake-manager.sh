#!/bin/sh

USER="definitly486"
REPO="tor-snowflake-manager"
BRANCH="debian13-port"

curl -fL -o main.tar.gz "https://""github.com/${USER}/${REPO}/archive/refs/heads/${BRANCH}.tar.gz"
tar -xzf main.tar.gz
cd "${REPO}-${BRANCH}"
chmod +x install.sh
sudo ./install.sh