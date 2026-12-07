#!/bin/sh
# Installs certwarden-pull from the repository at $BASE with the README's steps, then checks it runs and that
# removal cleans up. Signature checks stay on: an unsigned or wrongly signed repo fails here.
set -eu
FPR=$(cat /w/fpr)
step() { echo "  \$ $*"; "$@" >/tmp/step.log 2>&1 || { cat /tmp/step.log; echo "FAIL - $*"; exit 1; }; }
case $DISTRO in
  debian|ubuntu)
    export DEBIAN_FRONTEND=noninteractive
    step apt-get -qq update; step apt-get -qq install -y --no-install-recommends curl ca-certificates
    step install -d -m 755 /etc/apt/keyrings
    step curl -fsSL "$BASE/certwarden-pull.gpg" -o /etc/apt/keyrings/certwarden-pull.gpg
    echo "deb [signed-by=/etc/apt/keyrings/certwarden-pull.gpg] $BASE/deb ./" > /etc/apt/sources.list.d/certwarden-pull.list
    step apt-get -qq update; step apt-get -qq install -y certwarden-pull
    REMOVE="apt-get -qq purge -y certwarden-pull" ;;
  fedora|alma)
    step rpm --import "$BASE/certwarden-pull.asc"
    step curl -fsSL "$BASE/rpm/certwarden-pull.repo" -o /etc/yum.repos.d/certwarden-pull.repo
    step dnf -q -y install certwarden-pull
    REMOVE="dnf -q -y remove certwarden-pull" ;;
  opensuse)
    step rpm --import "$BASE/certwarden-pull.asc"
    step zypper -q addrepo "$BASE/rpm/certwarden-pull.repo"
    step zypper -q -n install certwarden-pull
    REMOVE="zypper -q -n remove certwarden-pull" ;;
  arch)
    sed -i 's/^\[options\]$/[options]\nDisableSandbox/' /etc/pacman.conf   # emulated/CI containers only
    step pacman-key --init
    curl -fsSL "$BASE/certwarden-pull.asc" | pacman-key --add - >/dev/null 2>&1
    step pacman-key --lsign-key "$FPR"
    printf '\n[certwarden-pull]\nServer = %s/arch\n' "$BASE" >> /etc/pacman.conf
    step pacman -Sy --noconfirm certwarden-pull
    REMOVE="pacman -R --noconfirm certwarden-pull" ;;
  alpine)
    step wget -qO /etc/apk/keys/certwarden-pull.rsa.pub "$BASE/alpine/certwarden-pull.rsa.pub"
    echo "$BASE/alpine" >> /etc/apk/repositories
    step apk add -q certwarden-pull
    REMOVE="apk del -q certwarden-pull" ;;
esac
v=$(certwarden-pull version)
echo "  installed: $v"
certwarden-pull config set CW_HOST=cw.test >/dev/null
# shellcheck disable=SC2086 # REMOVE is a command line
step $REMOVE
if [ -e /usr/bin/certwarden-pull ] || [ -e /etc/certwarden-pull ]; then echo "FAIL - removal left files"; exit 1; fi
echo "ok   - $DISTRO: signed repo install, run, removal ($v)"
