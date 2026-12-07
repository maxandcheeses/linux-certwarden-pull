#!/bin/bash
# Turns built packages into a signed package repository for one format, for GitHub Pages.
#   packaging/repo/make-repo.sh deb|rpm|arch|apk <dist-dir> <site-dir> <base-url>
# Runs in that format's own distro (CI, tests/repo): deb needs apt-utils + gnupg, rpm needs rpm-sign +
# createrepo_c + gnupg2, arch needs pacman (repo-add) + gnupg, apk needs apk-tools + abuild.
# Signing: deb/rpm/arch use the GnuPG key SIGN_KEY (fingerprint) from the current GNUPGHOME; apk uses the RSA
# key APK_KEY, a file named certwarden-pull.rsa (its name is the key name apk checks), with .pub next to it.
set -euo pipefail
fmt=$1 dist=$(cd "$2" && pwd) site=$3 base=${4%/}
NAME=certwarden-pull
mkdir -p "$site"; site=$(cd "$site" && pwd)
gpgs() { gpg --batch --yes --pinentry-mode loopback --local-user "$SIGN_KEY" "$@"; }

case $fmt in
  deb)   # a flat repository: deb [signed-by=...] <base>/deb ./
    d=$site/deb; mkdir -p "$d"; cp "$dist"/*.deb "$d/"; cd "$d"
    apt-ftparchive packages . > Packages; gzip -9kn Packages
    apt-ftparchive -o APT::FTPArchive::Release::Origin=$NAME -o APT::FTPArchive::Release::Label=$NAME \
      -o APT::FTPArchive::Release::Suite=stable -o APT::FTPArchive::Release::Codename=stable \
      -o "APT::FTPArchive::Release::Architectures=all amd64 arm64 armhf i386 ppc64el riscv64 s390x" release . > Release
    gpgs --clearsign -o InRelease Release
    gpgs --detach-sign --armor -o Release.gpg Release ;;
  rpm)
    d=$site/rpm; mkdir -p "$d"; cp "$dist"/*.noarch.rpm "$d/"
    rpmsign --define "_gpg_name $SIGN_KEY" --addsign "$d"/*.rpm >/dev/null
    createrepo_c -q "$d"
    gpgs --detach-sign --armor -o "$d/repodata/repomd.xml.asc" "$d/repodata/repomd.xml"
    printf '[%s]\nname=Cert Warden Pull\nbaseurl=%s/rpm\nenabled=1\ngpgcheck=1\nrepo_gpgcheck=1\ngpgkey=%s/%s.asc\n' \
      "$NAME" "$base" "$base" "$NAME" > "$d/$NAME.repo" ;;
  arch)
    d=$site/arch; mkdir -p "$d"; cp "$dist"/*-any.pkg.tar.* "$d/"; cd "$d"
    for p in *-any.pkg.tar.zst; do gpgs --detach-sign -o "$p.sig" "$p"; done
    repo-add -q --sign --key "$SIGN_KEY" "$NAME.db.tar.gz" ./*-any.pkg.tar.zst
    # Pages serves no symlinks: make the .db/.files links real files.
    for l in "$NAME.db" "$NAME.db.sig" "$NAME.files" "$NAME.files.sig"; do
      if [ -L "$l" ]; then cp --remove-destination "$(readlink -f "$l")" "$l"; fi
    done ;;
  apk)   # one index per Alpine architecture, all listing the same noarch package
    d=$site/alpine; mkdir -p "$d"
    cp "${APK_KEY}.pub" "$d/$NAME.rsa.pub"
    for a in x86_64 x86 aarch64 armv7 armhf ppc64le s390x riscv64 loongarch64; do
      mkdir -p "$d/$a"; cp "$dist"/*.apk "$d/$a/"
      (cd "$d/$a" && apk index -q --allow-untrusted --rewrite-arch "$a" -o APKINDEX.tar.gz ./*.apk \
        && abuild-sign -q -k "$APK_KEY" APKINDEX.tar.gz)
    done ;;
  *) echo "usage: $0 deb|rpm|arch|apk <dist-dir> <site-dir> <base-url>" >&2; exit 1 ;;
esac
echo "repo: $fmt -> $site"
