#!/bin/sh
# shellcheck disable=SC2016,SC2086 # the quoted snippets expand inside the containers; $amd64 is 0 or 1 option
# Repository test: builds every package, makes the signed repositories with packaging/repo/make-repo.sh and
# THROWAWAY keys, serves them over HTTP as repo.test, and installs from them on each distro with the steps the
# README gives (tests/repo/client.sh). Needs Docker. Arch is built and tested emulated off x86_64.
#   tests/repo/run.sh [distro ...]    default: debian ubuntu fedora alma opensuse arch alpine
set -eu
cd "$(dirname "$0")/../.."
id=cwp-repo-$$
img=cwp-smoke-mock   # tests/smoke/Dockerfile: debian + python3 + openssl
[ $# -gt 0 ] || set -- debian ubuntu fedora alma opensuse arch alpine
amd64=""; [ "$(uname -m)" = x86_64 ] || amd64="--platform linux/amd64"

cleanup() {
  docker rm -f "$id-web" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null 2>&1 || true
  docker volume rm "$id" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM
q() { docker run --rm -v "$id:/w" -v "$PWD:/repo:ro" "$@" >/tmp/$id.log 2>&1 || { cat /tmp/$id.log; echo "FAIL - $*"; exit 1; }; }

docker build -q -t "$img" tests/smoke >/dev/null
docker volume create "$id" >/dev/null
docker network create "$id" >/dev/null

echo "--- throwaway keys"
q debian:stable-slim sh -c '
  apt-get -qq update && apt-get -qq install -y --no-install-recommends gnupg openssl >/dev/null
  mkdir -p -m 700 /w/gnupg && mkdir -p /w/site /w/apk /w/dist && export GNUPGHOME=/w/gnupg
  gpg --batch --pinentry-mode loopback --passphrase "" --quick-gen-key "certwarden-pull repo test <test@repo.test>" rsa4096 sign never
  gpg --list-keys --with-colons | awk -F: "/^fpr/{print \$10; exit}" > /w/fpr
  gpg --armor --export > /w/site/certwarden-pull.asc && gpg --export > /w/site/certwarden-pull.gpg
  openssl genrsa -out /w/apk/certwarden-pull.rsa 2048 && openssl rsa -in /w/apk/certwarden-pull.rsa -pubout -out /w/apk/certwarden-pull.rsa.pub'

prep='cp -r /repo /tmp/b && rm -rf /tmp/b/dist && cp -r /w/gnupg /tmp/gnupg && chmod 700 /tmp/gnupg && export GNUPGHOME=/tmp/gnupg SIGN_KEY=$(cat /w/fpr) && cd /tmp/b'
mk='packaging/repo/make-repo.sh $F dist /w/site http://repo.test:8080 && cp dist/* /w/dist/'
echo "--- deb";  q -e F=deb debian:stable-slim sh -c "apt-get -qq update && apt-get -qq install -y --no-install-recommends apt-utils gnupg >/dev/null && $prep && ./build.sh deb && $mk"
echo "--- rpm";  q -e F=rpm fedora:latest sh -c "dnf -q -y install rpm-build rpm-sign createrepo_c gnupg2 python3 gzip && $prep && ./build.sh rpm && $mk"
echo "--- apk";  q -e F=apk alpine:latest sh -c "apk add -q bash python3 openssl abuild apk-tools gnupg && $prep && export APK_KEY=/w/apk/certwarden-pull.rsa && ./build.sh apk && $mk"
case " $* " in *" arch "*)
echo "--- arch"; q -e F=arch $amd64 archlinux:latest sh -c "sed -i 's/^\[options\]\$/[options]\nDisableSandbox/' /etc/pacman.conf && pacman -Syu --noconfirm --needed base-devel python gnupg >/dev/null && $prep && chown -R nobody /tmp/b && runuser -u nobody -- env HOME=/tmp ./build.sh arch && $mk" ;;
esac
docker run -d --name "$id-web" --network "$id" --network-alias repo.test -v "$id:/w:ro" "$img" \
  python3 -m http.server 8080 --directory /w/site >/dev/null

failed="" ran=""
for d in "$@"; do
  case $d in
    debian) i=debian:stable-slim ;; ubuntu) i=ubuntu:latest ;; fedora) i=fedora:latest ;;
    alma) i=almalinux:latest ;; opensuse) i=opensuse/leap:latest ;; alpine) i=alpine:latest ;;
    arch) i=archlinux:latest ;; *) echo "unknown distro: $d"; exit 2 ;;
  esac
  plat=""; [ "$d" != arch ] || plat=$amd64
  echo "=== $d: install from the repository"
  # shellcheck disable=SC2086 # plat is empty or one --platform option
  if docker run --rm --network "$id" $plat -e DISTRO="$d" -e BASE=http://repo.test:8080 -v "$id:/w:ro" \
       -v "$PWD:/repo:ro" "$i" sh /repo/tests/repo/client.sh; then ran="$ran $d"; else failed="$failed $d"; fi
done
if [ -n "$failed" ]; then echo "FAILED on:$failed"; exit 1; fi
echo "all passed:$ran"
