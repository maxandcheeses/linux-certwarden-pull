#!/bin/bash
# Builds the packages into dist/. Every package is architecture-independent (bash, no compiled code), so the
# same files serve x86_64, arm64, armhf, ... The version comes from VERSION.
#   ./build.sh [tar|deb|rpm|arch|all]...   default: all (rpm and arch are skipped when their tools are missing)
#     tar   certwarden-pull-<v>.tar.gz          any distro: unpack, then ./install.sh (Alpine, Gentoo, Void, ...)
#     deb   certwarden-pull_<v>_all.deb         Debian, Ubuntu, Raspberry Pi OS, Proxmox VE (dpkg-deb, or Python)
#     rpm   certwarden-pull-<v>-1.noarch.rpm    Fedora, RHEL/Alma/Rocky, openSUSE (needs rpmbuild)
#     arch  certwarden-pull-<v>-1-any.pkg.tar.* Arch, Manjaro (needs makepkg, as non-root)
#     apk   certwarden-pull-<v>-r0.apk          Alpine (needs abuild; signed with $APK_KEY, else a throwaway key)
set -euo pipefail
cd "$(dirname "$0")"
NAME=certwarden-pull
VERSION=$(cat VERSION)
OUT=$PWD/dist
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$OUT"
find . \( -name '._*' -o -name '.DS_Store' \) -not -path './.git/*' -delete
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-$(git log -1 --format=%ct 2>/dev/null || date +%s)}

build_tar() {
  local d=$STAGE/tar/$NAME-$VERSION
  mkdir -p "$d"
  cp -R src install.sh VERSION README.md LICENSE changelog "$d/"
  python3 - "$STAGE/tar" "$NAME-$VERSION" "$OUT/$NAME-$VERSION.tar.gz" <<'PY'
import os, sys, tarfile, gzip, io
root, top, out = sys.argv[1:4]
mtime = int(os.environ["SOURCE_DATE_EPOCH"])
buf = io.BytesIO()
with tarfile.open(fileobj=buf, mode="w", format=tarfile.GNU_FORMAT) as t:
    for d, dirs, files in os.walk(os.path.join(root, top)):
        dirs.sort()
        for n in [""] + sorted(files):
            p = os.path.join(d, n) if n else d
            ti = t.gettarinfo(p, os.path.relpath(p, root))
            ti.uid = ti.gid = 0; ti.uname = ti.gname = "root"; ti.mtime = mtime
            ti.mode = 0o755 if (ti.isdir() or os.access(p, os.X_OK)) else 0o644
            if ti.isfile():
                with open(p, "rb") as f: t.addfile(ti, f)
            else: t.addfile(ti)
with open(out, "wb") as f:
    with gzip.GzipFile(fileobj=f, mode="wb", mtime=mtime, filename="") as g: g.write(buf.getvalue())
PY
  echo "built dist/$NAME-$VERSION.tar.gz"
}

build_deb() {
  local s=$STAGE/deb deb=$OUT/${NAME}_${VERSION}_all.deb doc
  ./install.sh --destdir "$s" --prefix /usr --no-hooks
  doc=$s/usr/share/doc/$NAME
  cp packaging/deb/copyright "$doc/copyright"
  # Debian changelog format, newest first.
  gzip -9n < changelog > "$doc/changelog.gz"
  mkdir -p "$s/DEBIAN"
  sed "s/@VERSION@/$VERSION/" packaging/deb/control > "$s/DEBIAN/control"
  cp packaging/deb/{postinst,prerm,postrm} "$s/DEBIAN/"
  find "$s" -type d -exec chmod 755 {} +
  find "$s" -type f -exec chmod 644 {} +
  chmod 755 "$s/usr/bin/$NAME" "$s"/DEBIAN/{postinst,prerm,postrm}
  echo "Installed-Size: $(( $(find "$s" -path "$s/DEBIAN" -prune -o -type f -print0 | xargs -0 cat | wc -c) / 1024 + 1 ))" >> "$s/DEBIAN/control"
  rm -f "$deb"
  if command -v dpkg-deb >/dev/null; then
    dpkg-deb --root-owner-group -Zxz --build "$s" "$deb" >/dev/null
  else
    python3 - "$s" "$deb" <<'PY'
import io, os, sys, tarfile
stage, out = sys.argv[1], sys.argv[2]
mtime = int(os.environ["SOURCE_DATE_EPOCH"])
def tar_xz(root, skip_debian):
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w:xz", format=tarfile.GNU_FORMAT) as t:
        def add(path, arc):
            ti = t.gettarinfo(path, arc)
            ti.uid = ti.gid = 0; ti.uname = ti.gname = "root"; ti.mtime = mtime
            if ti.isfile():
                with open(path, "rb") as f: t.addfile(ti, f)
            else: t.addfile(ti)
        add(root, ".")
        for d, dirs, files in os.walk(root):
            rel = os.path.relpath(d, root)
            if skip_debian and rel == ".": dirs[:] = [x for x in dirs if x != "DEBIAN"]
            dirs.sort()
            for n in sorted(dirs) + sorted(files):
                add(os.path.join(d, n), "./" + os.path.normpath(os.path.join(rel, n)))
    return buf.getvalue()
def member(name, body):
    hdr = f"{name:<16}{mtime:<12}{0:<6}{0:<6}{100644:<8}{len(body):<10}`\n".encode()
    return hdr + body + (b"\n" if len(body) % 2 else b"")
with open(out, "wb") as f:
    f.write(b"!<arch>\n")
    f.write(member("debian-binary", b"2.0\n"))
    f.write(member("control.tar.xz", tar_xz(os.path.join(stage, "DEBIAN"), False)))
    f.write(member("data.tar.xz", tar_xz(stage, True)))
PY
  fi
  echo "built dist/$(basename "$deb")"
}

build_rpm() {
  local top=$STAGE/rpm
  [ -f "$OUT/$NAME-$VERSION.tar.gz" ] || build_tar
  mkdir -p "$top"/{SOURCES,SPECS,BUILD,RPMS,SRPMS}
  cp "$OUT/$NAME-$VERSION.tar.gz" "$top/SOURCES/"
  rpmbuild -bb --quiet --define "_topdir $top" --define "cwp_version $VERSION" \
    --define "_build_id_links none" packaging/rpm/$NAME.spec
  cp "$top"/RPMS/noarch/*.rpm "$OUT/"
  echo "built dist/$(basename "$top"/RPMS/noarch/*.rpm)"
}

build_arch() {
  local d=$STAGE/arch
  [ "$(id -u)" != 0 ] || { echo "arch: makepkg refuses to run as root" >&2; return 1; }
  [ -f "$OUT/$NAME-$VERSION.tar.gz" ] || build_tar
  mkdir -p "$d"
  sed "s/@VERSION@/$VERSION/" packaging/arch/PKGBUILD > "$d/PKGBUILD"
  cp packaging/arch/$NAME.install "$OUT/$NAME-$VERSION.tar.gz" "$d/"
  (cd "$d" && PKGDEST="$OUT" makepkg --nodeps --force --noconfirm >/dev/null)
  echo "built dist/$(cd "$OUT" && find . -name "$NAME-$VERSION-*-any.pkg.tar.*" | sed 's|^\./||' | head -n 1)"
}

build_apk() {
  local d=$STAGE/apk/certwarden repo=$STAGE/apk/out key=${APK_KEY:-}
  [ -f "$OUT/$NAME-$VERSION.tar.gz" ] || build_tar
  mkdir -p "$d" "$repo"
  sed "s/@VERSION@/$VERSION/" packaging/alpine/APKBUILD > "$d/APKBUILD"
  cp packaging/alpine/$NAME.* "$OUT/$NAME-$VERSION.tar.gz" "$d/"
  if [ -z "$key" ]; then   # unsigned for practical purposes: install with apk add --allow-untrusted
    key=$STAGE/apk/throwaway.rsa
    openssl genrsa -out "$key" 2048 2>/dev/null && openssl rsa -in "$key" -pubout -out "$key.pub" 2>/dev/null
  fi
  # abuild's last step indexes the local repo, which fails unless the key is in /etc/apk/keys: only the .apk files count.
  (cd "$d" && export PACKAGER_PRIVKEY="$key" && abuild -F checksum >/dev/null && abuild -F -d -P "$repo" >"$STAGE/abuild.log" 2>&1) || true
  if [ -z "$(find "$repo" -name "$NAME-$VERSION-r0.apk")" ]; then cat "$STAGE/abuild.log" >&2; echo "apk: abuild failed" >&2; return 1; fi
  find "$repo" -name "*.apk" -exec cp {} "$OUT/" ';'
  echo "built dist/$NAME-$VERSION-r0.apk"
}

targets=("$@"); [ ${#targets[@]} -gt 0 ] || targets=(all)
for t in "${targets[@]}"; do
  case $t in
    tar|deb|rpm|arch|apk) "build_$t" ;;
    all)
      build_tar; build_deb
      if command -v rpmbuild >/dev/null; then build_rpm; else echo "skipped rpm (no rpmbuild)"; fi
      if command -v makepkg >/dev/null && [ "$(id -u)" != 0 ]; then build_arch; else echo "skipped arch (no makepkg, or root)"; fi
      if command -v abuild >/dev/null; then build_apk; else echo "skipped apk (no abuild)"; fi ;;
    *) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 1 ;;
  esac
done
(cd "$OUT" && rm -f SHA256SUMS && { sha256sum -- * 2>/dev/null || shasum -a 256 -- *; } > "$STAGE/sums" && mv "$STAGE/sums" SHA256SUMS)
