#!/bin/sh
# Runs as root in a fresh container of the distro under test (see run.sh). Installs the build tools, stubs
# pvenode/systemctl/systemd-analyze, builds this distro's own package from a copy of the repo, installs it
# with the distro's package manager, then runs checks.sh. PKG tells checks.sh how to remove it again.
set -eu
q() { "$@" >/tmp/setup.log 2>&1 || { cat /tmp/setup.log; echo "FAIL - setup: $*"; exit 1; }; }

# Stubs first, so not even the package's post-install touches anything real.
mkdir -p /usr/local/bin /smoke-app
cat > /usr/local/bin/pvenode <<'STUB'
#!/bin/sh
# stub: pvenode cert set <cert> <key> --force 1 --restart 0|1, writes the node's files like the real one
echo "$*" >> /smoke-app/pvenode.calls
[ "$1 $2" = "cert set" ] || exit 2
d=/etc/pve/nodes/$(uname -n); mkdir -p "$d"
cp "$3" "$d/pveproxy-ssl.pem"; cp "$4" "$d/pveproxy-ssl.key"
STUB
cat > /usr/local/bin/systemctl <<'STUB'
#!/bin/sh
echo "$*" >> /smoke-app/systemctl.calls
case $1 in is-enabled|is-active) exit 1 ;; esac
STUB
cat > /usr/local/bin/systemd-analyze <<'STUB'
#!/bin/sh
# stub: every calendar expression with a digit or a keyword is accepted
case "$2" in *[0-9]*|daily|hourly|weekly|monthly) exit 0 ;; esac; exit 1
STUB
chmod 755 /usr/local/bin/pvenode /usr/local/bin/systemctl /usr/local/bin/systemd-analyze
touch /smoke-app/pvenode.calls /smoke-app/systemctl.calls

cp -r /repo /tmp/build && rm -rf /tmp/build/.git /tmp/build/dist
cd /tmp/build
case $DISTRO in
  debian|ubuntu)
    export DEBIAN_FRONTEND=noninteractive
    q apt-get -qq update
    q apt-get -qq install -y --no-install-recommends bash ca-certificates
    q ./build.sh deb
    q apt-get -qq install -y ./dist/*.deb
    PKG=deb ;;
  fedora|alma)
    q dnf -q -y install rpm-build python3 gzip util-linux
    q ./build.sh rpm
    q dnf -q -y install ./dist/*.noarch.rpm
    PKG=rpm ;;
  opensuse)
    q zypper -q -n install rpm-build python3 gzip
    q ./build.sh rpm
    q zypper -q -n install --allow-unsigned-rpm ./dist/*.noarch.rpm
    PKG=rpm ;;
  arch)
    # pacman's download sandbox needs seccomp, which emulated and some CI containers refuse.
    sed -i 's/^\[options\]$/[options]\nDisableSandbox/' /etc/pacman.conf
    q pacman -Syu --noconfirm --needed base-devel python
    chown -R nobody /tmp/build
    q runuser -u nobody -- env HOME=/tmp ./build.sh arch
    q pacman -U --noconfirm ./dist/*-any.pkg.tar.*
    PKG=arch ;;
  alpine)
    q apk add -q bash curl openssl ca-certificates python3 abuild
    q ./build.sh apk
    q apk add -q --allow-untrusted ./dist/certwarden-pull-[0-9]*.apk
    PKG=apk ;;
  tarball)   # the generic install: release tarball + install.sh, on Alpine (BusyBox, no systemd)
    q apk add -q bash curl openssl ca-certificates python3
    q ./build.sh tar
    mkdir -p /tmp/unpacked && tar xzf dist/*.tar.gz -C /tmp/unpacked
    q sh /tmp/unpacked/certwarden-pull-*/install.sh
    PKG=tar ;;
  *) echo "unknown DISTRO=$DISTRO"; exit 1 ;;
esac
# A cron directory for the cron scheduler checks (the tool only writes the entry; no daemon is needed).
[ -d /etc/crontabs ] || [ -d /etc/cron.d ] || mkdir -p /etc/cron.d
echo "installed via $PKG: $(certwarden-pull version)"
exec env PKG="$PKG" bash /tmp/build/tests/smoke/checks.sh
