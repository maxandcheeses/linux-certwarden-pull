#!/bin/sh
# Smoke test against a mock Cert Warden, on several distros. Needs Docker; never touches a real server or host.
#   tests/smoke/run.sh [distro ...]    default: all of them (see image_of); arch is skipped off x86_64
#   SMOKE_PLATFORM=linux/amd64 tests/smoke/run.sh arch   ...unless the distro containers run emulated
#   1. builds the mock image (tests/smoke/Dockerfile) and a throwaway PKI in a Docker volume (gen-certs.sh)
#   2. starts the mock Cert Warden (mock-certwarden.py) on a private network as certwarden.test:4055
#   3. per distro: setup.sh builds and installs that distro's own package in a fresh container of it, then
#      checks.sh runs the real download/validate/install/schedule paths against the mock
set -eu
cd "$(dirname "$0")/../.."
id=cwp-smoke-$$
img=cwp-smoke-mock

image_of() {
  case $1 in
    debian) echo debian:stable-slim ;; ubuntu) echo ubuntu:latest ;;
    fedora) echo fedora:latest ;; alma) echo almalinux:latest ;;
    opensuse) echo opensuse/leap:latest ;; arch) echo archlinux:latest ;;
    alpine|tarball) echo alpine:latest ;;
    *) return 1 ;;
  esac
}
ALL="debian ubuntu fedora alma opensuse arch alpine tarball"
# shellcheck disable=SC2086 # split on purpose
[ $# -gt 0 ] || set -- $ALL
for d in "$@"; do image_of "$d" >/dev/null || { echo "unknown distro: $d (known: $ALL)"; exit 2; }; done

cleanup() {
  docker rm -f "$id-cw" >/dev/null 2>&1 || true
  docker network rm "$id" >/dev/null 2>&1 || true
  docker volume rm "$id" >/dev/null 2>&1 || true
}
trap cleanup EXIT
trap 'exit 130' INT TERM

docker build -q -t "$img" tests/smoke >/dev/null
docker volume create "$id" >/dev/null
docker network create "$id" >/dev/null
docker run --rm -v "$id:/smoke" -v "$PWD/tests/smoke:/t:ro" "$img" bash /t/gen-certs.sh

docker run -d --name "$id-cw" --network "$id" --network-alias certwarden.test \
  -v "$id:/smoke" -v "$PWD/tests/smoke:/t:ro" "$img" python3 /t/mock-certwarden.py >/dev/null
i=0
until docker exec "$id-cw" test -f /smoke/mock/ready 2>/dev/null; do
  i=$((i + 1))
  if [ $i -gt 50 ]; then echo "mock Cert Warden did not start:"; docker logs "$id-cw"; exit 1; fi
  sleep 0.2
done
cw_ip=$(docker inspect -f "{{(index .NetworkSettings.Networks \"$id\").IPAddress}}" "$id-cw")
arch=$(uname -m)
platform=${SMOKE_PLATFORM:-}
[ -z "$platform" ] || arch="$platform (emulated)"

failed="" ran=""
for d in "$@"; do
  if [ "$d" = arch ] && [ "$arch" != x86_64 ] && [ "$platform" != linux/amd64 ]; then echo "=== arch: skipped (no official $arch image)"; continue; fi
  echo "=== $d ($(image_of "$d"), $arch)"
  if ! docker run --rm --network "$id" --hostname smoke-node -e CW_MOCK_IP="$cw_ip" -e DISTRO="$d" \
       ${platform:+--platform "$platform"} -v "$id:/smoke" -v "$PWD:/repo:ro" "$(image_of "$d")" sh /repo/tests/smoke/setup.sh; then
    failed="$failed $d"
  fi
  ran="$ran $d"
done
if [ -n "$failed" ]; then echo "FAILED on:$failed"; exit 1; fi
echo "all passed:$ran"
