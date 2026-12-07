#!/bin/bash
# Runs in the distro container after setup.sh installed the package (PKG=deb|rpm|arch|apk|tar). Configures it with
# `certwarden-pull config set` and pulls from the mock Cert Warden at certwarden.test:4055. A local
# `openssl s_server` stands in for the service using the certificate, so RELOAD_COMMAND and VERIFY_PORT are
# real. pvenode, systemctl and systemd-analyze are stubs (setup.sh) that record their calls in /smoke-app.
set -uo pipefail
NAME=certwarden-pull
PKI=/smoke/pki MOCK=/smoke/mock APP=/smoke-app
TLS=/srv/tls CERT=/srv/tls/fullchain.pem KEY=/srv/tls/privkey.pem
PVE_PEM=/etc/pve/nodes/$(uname -n)/pveproxy-ssl.pem
pass=0 fail=0

check() {  # description command...
  if "${@:2}"; then pass=$((pass + 1)); echo "ok   - $1"; else fail=$((fail + 1)); echo "FAIL - $1"; echo "${out:-}" | head -n 3 | sed 's/^/       > /'; fi
}
has() { grep -q -- "$2" <<<"$1"; }
lacks() { ! grep -q -- "$2" <<<"$1"; }
serve() {  # scenario: what the mock returns for cert/key "node"
  cp "$PKI/$1/fullchain.pem" "$MOCK/certificates/node.pem"
  cp "$PKI/$1/privkey.pem" "$MOCK/privatekeys/node.pem"
  : > "$MOCK/requests.log"
}
fp() { openssl x509 -in "$1" -noout -fingerprint -sha256 2>/dev/null; }
served() { echo | openssl s_client -connect 127.0.0.1:8443 2>/dev/null | openssl x509 -noout -fingerprint -sha256 2>/dev/null; }
requests() { tr '\n' ';' < "$MOCK/requests.log"; }
cli() { out=$("$NAME" "$@" 2>&1); rc=$?; }
set_conf() { cli config set "$@"; [ $rc = 0 ] || echo "     config set $* failed: $out"; }
as_nobody() {  # util-linux setpriv, else su (BusyBox's setpriv lacks the options; minimal images lack su)
  local o; o=$(setpriv --reuid=65534 --regid=65534 --clear-groups "$@" 2>&1)
  if [ -z "$o" ] || ! grep -q "must be run as root" <<<"$o"; then o+=$(su -s /bin/sh nobody -c "$*" 2>&1); fi
  echo "$o"
}
cron_entry() { cat /etc/cron.d/$NAME /etc/crontabs/root 2>/dev/null | grep -F "$NAME run --cron"; }

# The "service": an openssl TLS server on 8443 serving CERT_FILE/KEY_FILE, restarted by the reload command.
cat > $APP/reload.sh <<EOF
#!/bin/sh
[ -f $APP/server.pid ] && kill \$(cat $APP/server.pid) 2>/dev/null && sleep 0.5
openssl s_server -accept 8443 -cert $CERT -key $KEY -www -quiet >/dev/null 2>&1 &
echo \$! > $APP/server.pid
EOF

check "version matches VERSION" test "$($NAME version)" = "$NAME $(cat /tmp/build/VERSION)"
cli run
check "unconfigured: run refuses" has "$out" "not configured"

# ---------------------------------------------------------------- configure
set_conf CW_HOST=certwarden.test CW_PORT=4055 CW_PATH=/certwarden CW_CA_FILE=$PKI/ca.crt \
  "NAMES=node.smoke.test alt.smoke.test" CW_CERT=node TARGET=files CERT_FILE=$CERT KEY_FILE=$KEY \
  SCHEDULER=cron SCHEDULE=disabled
check "config set: saved" has "$out" "^saved /etc/$NAME/$NAME.conf"
check "config: root-only (600)" test "$(stat -c %a /etc/$NAME/$NAME.conf)" = 600
cli config set CW_CERT_APIKEY=- </dev/null
check "key from empty stdin: refused" has "$out" "no value on stdin"
out=$(printf 'smoke-cert-key\nsmoke-privkey-key\n' | "$NAME" config set CW_CERT_APIKEY CW_KEY_APIKEY=- 2>&1); rc=$?
check "keys from stdin (bare KEY and KEY=-): saved" test $rc = 0
cli config reveal
check "config reveal: both keys read from stdin" test "$(tr -s ' ' <<<"$out")" = "$(printf 'CW_CERT_APIKEY smoke-cert-key\nCW_KEY_APIKEY smoke-privkey-key')"
cli config show
check "config show: keys hidden" lacks "$out" smoke-
check "config show: keys set" test "$(grep -c '(set)' <<<"$out")" = 2
cli status
check "status: keys hidden" lacks "$out" smoke-
check "status: nothing installed yet" has "$out" "no certificate at $CERT"
cli setup </dev/null
check "setup without a terminal: refused" has "$out" "setup is interactive"

# ---------------------------------------------------------------- test (download + verify, no install)
serve good
cli test
check "test: OK" has "$out" "^OK - certificate and key downloaded"
check "test: called both endpoints with valid keys" test "$(requests)" = "certificates node 200;privatekeys node 200;"
check "test: nothing written" test ! -e $CERT

# ---------------------------------------------------------------- run: install, reload, verify, post command
set_conf VALIDATE_COMMAND="test ! -f $APP/validate.fail" RELOAD_COMMAND="sh $APP/reload.sh" VERIFY_PORT=8443 \
  POST_COMMAND="echo post >> $APP/post.calls"
serve good
cli run
check "run: installed" has "$out" "^installed node.smoke.test alt.smoke.test"
check "run: cert file is the served cert" test "$(fp $CERT)" = "$(fp "$PKI/good/cert.pem")"
check "run: key 600, cert 644" test "$(stat -c %a $KEY) $(stat -c %a $CERT)" = "600 644"
check "run: the service now serves it (VERIFY_PORT)" test "$(served)" = "$(fp "$PKI/good/cert.pem")"
check "run: post command ran once" test "$(cat $APP/post.calls 2>/dev/null)" = post
check "run: no temp or backup files left" test -z "$(find $TLS -name '.cwp-*' -o -name '*.cwp-prev')"
check "run: temp download removed" test -z "$(find /tmp -maxdepth 2 -name privkey.pem 2>/dev/null)"

cli run
check "run again: unchanged" has "$out" "^unchanged"
check "run again: post command not run" test "$(wc -l < $APP/post.calls)" = 1

serve renewed
cli run
check "renewal: installed" test $rc = 0
check "renewal: the service serves the renewed cert" test "$(served)" = "$(fp "$PKI/renewed/cert.pem")"

# ---------------------------------------------------------------- rollback, and a failing post command
serve good; touch $APP/validate.fail
cli run
check "validate fails: run fails" test $rc = 1
check "validate fails: rolled back" has "$out" "validate failed (exit 1) - rolled back"
check "validate fails: files are the renewed cert again" test "$(fp $CERT)" = "$(fp "$PKI/renewed/cert.pem")"
check "validate fails: no backup files left" test -z "$(find $TLS -name '*.cwp-prev' -o -name '.cwp-*')"
rm -f $APP/validate.fail

set_conf POST_COMMAND="exit 3"
cli run
check "post command fails: warned" has "$out" "WARNING post command failed (exit 3)"
check "post command fails: new cert kept" test "$(fp $CERT)" = "$(fp "$PKI/good/cert.pem")"
set_conf POST_COMMAND="echo post >> $APP/post.calls"

# ---------------------------------------------------------------- bundle file, owner, mode
set_conf BUNDLE_FILE=$TLS/bundle.pem FILE_OWNER=nobody KEY_MODE=640
serve renewed
cli run
check "bundle: written with chain and key" test "$(grep -c 'BEGIN' $TLS/bundle.pem 2>/dev/null)" = 3
check "owner and mode applied" test "$(stat -c '%U %a' $KEY) $(stat -c '%U %a' $TLS/bundle.pem)" = "nobody 640 nobody 640"
set_conf BUNDLE_FILE= FILE_OWNER= KEY_MODE=600

# ---------------------------------------------------------------- bad certificates are refused
before=$(fp $CERT)
for case in "wrongsan:cert does not cover node.smoke.test" "expiring:cert expires within 24h" \
            "mismatch:key does not match cert"; do
  serve "${case%%:*}"
  cli run
  check "${case%%:*}: refused ($rc)" has "$out" "REJECT: ${case#*:}"
done
check "bad certs: cert file unchanged" test "$(fp $CERT)" = "$before"

# ---------------------------------------------------------------- Cert Warden refuses or can't be trusted
serve good
set_conf CW_KEY_APIKEY=wrong-key
cli test
check "wrong API key: HTTP 401" has "$out" "privatekeys/node -> HTTP 401"
set_conf CW_KEY_APIKEY=smoke-privkey-key CW_CERT=missing
cli test
check "unknown cert name: HTTP 404" has "$out" "certificates/missing -> HTTP 404"
set_conf CW_CERT=node CW_CA_FILE=
cli test
check "untrusted TLS cert: refused" has "$out" "unreachable or TLS failed"
set_conf CW_PATH=/elsewhere CW_CA_FILE=$PKI/ca.crt
cli test
check "wrong base path: HTTP 404" has "$out" "HTTP 404"
set_conf CW_PATH=/certwarden
set_conf CW_HOST=pinned.certwarden.test CW_IP="$CW_MOCK_IP"
cli test
check "pinned IP: OK via --resolve" has "$out" "^OK"
set_conf CW_HOST=certwarden.test CW_IP=

# ---------------------------------------------------------------- bad settings are refused
for kv in CW_PORT=0 CW_HOST=bad_host TARGET=nginx KEY_MODE=999 CERT_FILE=relative FILE_OWNER='a b' RANDOM_DELAY=soon; do
  cli config set "$kv"
  check "refused: $kv" test $rc = 1
done

# ---------------------------------------------------------------- install-files
cli install-files "$PKI/renewed/fullchain.pem" "$PKI/renewed/privkey.pem"
check "install-files: installed" test "$(fp $CERT)" = "$(fp "$PKI/renewed/cert.pem")"
cli install-files "$PKI/good/fullchain.pem" "$PKI/renewed/privkey.pem"
check "install-files: mismatched pair refused" has "$out" "key does not match"

# ---------------------------------------------------------------- Proxmox target (pvenode stub)
serve good
set_conf TARGET=proxmox RESTART_PVEPROXY=yes
cli run
check "proxmox: installed" has "$out" "^installed"
check "proxmox: pvenode cert set --force 1 --restart 1" grep -q "^cert set .*/fullchain.pem .*/privkey.pem --force 1 --restart 1$" $APP/pvenode.calls
check "proxmox: node cert is the served cert" test "$(fp "$PVE_PEM")" = "$(fp "$PKI/good/cert.pem")"
check "proxmox: post command ran" test "$(tail -n 1 $APP/post.calls)" = post
cli run
check "proxmox: unchanged" has "$out" "^unchanged"
set_conf TARGET=files

# ---------------------------------------------------------------- schedulers
set_conf SCHEDULER=cron "SCHEDULE=0 5 * * *" RANDOM_DELAY=0
check "cron: entry written" has "$(cron_entry)" "^0 5 \* \* \* .*$NAME run --cron"
set_conf SCHEDULE=daily
check "cron: daily = 0 0 * * *" has "$(cron_entry)" "^0 0 \* \* \* "
check "cron: one entry only" test "$(cron_entry | wc -l)" = 1
cli config set "SCHEDULE=*-*-* 05:00:00"
check "cron: OnCalendar expression refused" has "$out" "5 cron fields"
out=$("$NAME" run --cron 2>&1); rc=$?
check "run --cron: quiet and OK" test "$rc:$out" = "0:"
: > $APP/systemctl.calls
set_conf SCHEDULER=systemd "SCHEDULE=*-*-* 05:00:00" RANDOM_DELAY=15min
check "systemd: drop-in written" grep -qx 'OnCalendar=\*-\*-\* 05:00:00' /etc/systemd/system/$NAME.timer.d/schedule.conf
check "systemd: random delay in seconds" grep -qx 'RandomizedDelaySec=900' /etc/systemd/system/$NAME.timer.d/schedule.conf
check "systemd: timer enabled" grep -qx "enable $NAME.timer" $APP/systemctl.calls
check "systemd: cron entry removed" test -z "$(cron_entry)"
set_conf SCHEDULE=disabled
check "disabled: drop-in removed" test ! -e /etc/systemd/system/$NAME.timer.d/schedule.conf
set_conf SCHEDULER=cron SCHEDULE=weekly

# ---------------------------------------------------------------- log, root only, removal
cli log 200
check "log: has the installs and the refusals" test "$(grep -c -e installed -e REJECT <<<"$out")" -ge 8
check "non-root: refused" has "$(as_nobody "$(command -v $NAME)" run 2>&1)" "must be run as root"
kill "$(cat $APP/server.pid)" 2>/dev/null
case $PKG in
  deb) apt-get -qq remove -y $NAME >/dev/null 2>&1 ;;
  rpm) rpm -e $NAME >/dev/null 2>&1 ;;
  arch) pacman -R --noconfirm $NAME >/dev/null 2>&1 ;;
  apk) apk del -q $NAME >/dev/null 2>&1 ;;
  tar) sh /tmp/unpacked/$NAME-*/install.sh uninstall >/dev/null 2>&1 ;;
esac
check "removed ($PKG): command gone" test -z "$(command -v $NAME)"
check "removed: schedule gone" test -z "$(cron_entry)"
if [ "$PKG" = deb ] || [ "$PKG" = tar ]; then   # deb remove / plain uninstall keep the settings; purge deletes them
  check "removed: config kept" test -f /etc/$NAME/$NAME.conf
  if [ "$PKG" = deb ]; then dpkg --purge $NAME >/dev/null 2>&1; else sh /tmp/unpacked/$NAME-*/install.sh uninstall --purge >/dev/null 2>&1; fi
fi
check "removed/purged: config and log deleted" test ! -e /etc/$NAME -a ! -e /var/log/$NAME.log
check "removed: installed cert kept" test -f $CERT

echo "RESULT: $pass passed, $fail failed"
[ "$fail" = 0 ]
