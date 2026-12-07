#!/bin/sh
# Installs certwarden-pull from this directory (a release tarball or a git checkout). Works on any Linux
# with bash, curl, openssl and flock: systemd or cron (Alpine/BusyBox, OpenRC, runit, ...), x86 or ARM.
# The deb, rpm and Arch packages use it too, with --destdir and --no-hooks.
#
#   ./install.sh [--prefix DIR] [--destdir DIR] [--no-hooks]   install (default prefix /usr/local)
#   ./install.sh uninstall [--prefix DIR] [--purge]            remove (--purge: also config and log)
set -eu
cd "$(dirname "$0")"
NAME=certwarden-pull
PREFIX=/usr/local DESTDIR="" HOOKS=1 PURGE=0 ACTION=install

while [ $# -gt 0 ]; do
  case $1 in
    install|uninstall) ACTION=$1 ;;
    --prefix) PREFIX=${2:?--prefix DIR}; shift ;;
    --prefix=*) PREFIX=${1#*=} ;;
    --destdir) DESTDIR=${2:?--destdir DIR}; shift ;;
    --destdir=*) DESTDIR=${1#*=} ;;
    --no-hooks) HOOKS=0 ;;
    --purge) PURGE=1 ;;
    *) sed -n '2,8p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
  esac
  shift
done

BINDIR=$PREFIX/bin MANDIR=$PREFIX/share/man/man8 DOCDIR=$PREFIX/share/doc/$NAME
# Packages put units in /usr/lib/systemd/system; a local install puts them with the admin's own units.
if [ "$PREFIX" = /usr ]; then UNITDIR=/usr/lib/systemd/system; else UNITDIR=/etc/systemd/system; fi

need_root() { [ -n "$DESTDIR" ] || [ "$(id -u)" = 0 ] || { echo "$NAME: run as root" >&2; exit 1; }; }

if [ "$ACTION" = uninstall ]; then
  need_root
  if [ -x "$BINDIR/$NAME" ]; then "$BINDIR/$NAME" _pre-remove || true; fi
  rm -f "$BINDIR/$NAME" "$MANDIR/$NAME.8.gz" "$UNITDIR/$NAME.service" "$UNITDIR/$NAME.timer"
  rm -rf "$DOCDIR"
  if [ -d /run/systemd/system ]; then systemctl daemon-reload >/dev/null 2>&1 || true; fi
  if [ $PURGE = 1 ]; then
    rm -rf "/etc/${NAME:?}" "/etc/systemd/system/$NAME.timer.d"
    rm -f "/var/log/$NAME.log" "/var/log/$NAME.log.tmp"
    echo "removed $NAME, its config and log (the installed certificate stays)"
  else
    echo "removed $NAME (config kept in /etc/$NAME; --purge deletes it; the installed certificate stays)"
  fi
  exit 0
fi

need_root
VERSION=$(cat VERSION)
missing=""
for c in bash curl openssl flock; do command -v $c >/dev/null 2>&1 || missing="$missing $c"; done
[ -n "$DESTDIR" ] || [ -z "$missing" ] || echo "$NAME: warning: not found:$missing (needed to run)" >&2

install -d "$DESTDIR$BINDIR" "$DESTDIR$MANDIR" "$DESTDIR$DOCDIR" "$DESTDIR$UNITDIR"
sed "s/@VERSION@/$VERSION/g" src/$NAME > "$DESTDIR$BINDIR/$NAME"
chmod 755 "$DESTDIR$BINDIR/$NAME"
for u in service timer; do
  sed "s|@BINDIR@|$BINDIR|g" "src/$NAME.$u" > "$DESTDIR$UNITDIR/$NAME.$u"
  chmod 644 "$DESTDIR$UNITDIR/$NAME.$u"
done
sed "s/@VERSION@/$VERSION/g" src/$NAME.8 | gzip -9n > "$DESTDIR$MANDIR/$NAME.8.gz"
chmod 644 "$DESTDIR$MANDIR/$NAME.8.gz"
install -m 644 README.md "$DESTDIR$DOCDIR/README.md"

if [ $HOOKS = 1 ] && [ -z "$DESTDIR" ]; then
  "$BINDIR/$NAME" _post-install
  echo "installed $NAME $VERSION to $BINDIR"
fi
