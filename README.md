# Cert Warden Pull for Linux (`certwarden-pull`)

Pulls this host's TLS certificate from [Cert Warden](https://www.certwarden.com/) and installs it when it
changes. It installs for any service that reads PEM files (nginx, Apache, HAProxy, Caddy, Postfix, Dovecot,
Grafana, MQTT brokers, ...) or on Proxmox VE. It runs on Debian, Ubuntu, Fedora, RHEL/Alma/Rocky, openSUSE,
Arch, Alpine and any other Linux with `bash`, `curl`, `openssl` and `flock`. It is plain bash with no compiled
code, so the same package works on **x86_64, arm64 and armhf** (Raspberry Pi included).

It grew out of [`proxmox-certwarden-pull`](https://github.com/maxandcheeses/proxmox-certwarden-pull), which it
replaces, and keeps the setting names of its siblings (Unraid, GL.iNet, Docker).

Every run:

1. **Download.** It fetches the certificate (with chain) and the private key **separately**, each with its
   own Cert Warden API key, from `https://<host>:<port><base path>/api/v1/download/{certificates,privatekeys}/<name>`.
   It uses HTTPS only, and checks Cert Warden's certificate against the host name, using the system CAs or
   a CA file you choose. You can pin the connection to an IP. API keys reach curl on stdin, so they never
   appear in the process list.
2. **Validate.** The certificate must parse, cover **every** name in `NAMES`, have at least `MIN_VALID_HOURS`
   of validity left, and match the key.
3. **Compare.** If the installed certificate has the same fingerprint, the run stops.
4. **Install** to the target:
   - `files`: writes the certificate, key and/or bundle file, runs `VALIDATE_COMMAND` (e.g. `nginx -t`) and
     `RELOAD_COMMAND` (e.g. `systemctl reload nginx`), and **rolls every file back** if either fails.
     Optionally it then checks that a local port (`VERIFY_PORT`) serves the new certificate.
   - `proxmox`: `pvenode cert set`, then restarts `pveproxy` (optional).
5. **Post command.** Runs `POST_COMMAND` after every successful install, e.g. to restart other services
   that serve the certificate. A failure is logged as a warning. The new certificate stays in place.

## Install

### From the package repository (recommended: updates come with your normal system updates)

The repositories at <https://maxandcheeses.github.io/linux-certwarden-pull/> are signed with the key `EC3AD9EF03D5134AA8B63624153A93B1BE59C6DC`
([`certwarden-pull.asc`](packaging/repo/keys/certwarden-pull.asc)). Run as root:

**Debian, Ubuntu, Raspberry Pi OS, Proxmox VE**
```
install -d -m 755 /etc/apt/keyrings
curl -fsSL https://maxandcheeses.github.io/linux-certwarden-pull/certwarden-pull.gpg -o /etc/apt/keyrings/certwarden-pull.gpg
echo "deb [signed-by=/etc/apt/keyrings/certwarden-pull.gpg] https://maxandcheeses.github.io/linux-certwarden-pull/deb ./" > /etc/apt/sources.list.d/certwarden-pull.list
apt update && apt install certwarden-pull
```

**Fedora, RHEL, AlmaLinux, Rocky Linux**
```
rpm --import https://maxandcheeses.github.io/linux-certwarden-pull/certwarden-pull.asc
curl -fsSL https://maxandcheeses.github.io/linux-certwarden-pull/rpm/certwarden-pull.repo -o /etc/yum.repos.d/certwarden-pull.repo
dnf install certwarden-pull
```

**openSUSE, SLES**
```
rpm --import https://maxandcheeses.github.io/linux-certwarden-pull/certwarden-pull.asc
zypper addrepo https://maxandcheeses.github.io/linux-certwarden-pull/rpm/certwarden-pull.repo
zypper install certwarden-pull
```

**Arch Linux, Manjaro**
```
curl -fsSL https://maxandcheeses.github.io/linux-certwarden-pull/certwarden-pull.asc | pacman-key --add -
pacman-key --lsign-key EC3AD9EF03D5134AA8B63624153A93B1BE59C6DC
printf '\n[certwarden-pull]\nServer = https://maxandcheeses.github.io/linux-certwarden-pull/arch\n' >> /etc/pacman.conf
pacman -Sy certwarden-pull
```

**Alpine Linux** (also `rc-update add crond && rc-service crond start` for the schedule)
```
wget -qO /etc/apk/keys/certwarden-pull.rsa.pub https://maxandcheeses.github.io/linux-certwarden-pull/alpine/certwarden-pull.rsa.pub
echo "https://maxandcheeses.github.io/linux-certwarden-pull/alpine" >> /etc/apk/repositories
apk add certwarden-pull
```

### From a downloaded package

The [releases](https://github.com/maxandcheeses/linux-certwarden-pull/releases) have every package. Each one is
`all`/`noarch`/`any`, so there is one per format, not one per CPU.

| Distro | Package | Install |
|---|---|---|
| Debian, Ubuntu, Raspberry Pi OS, Proxmox VE | `certwarden-pull_<v>_all.deb` | `apt install ./certwarden-pull_<v>_all.deb` |
| Fedora, RHEL, Alma, Rocky | `certwarden-pull-<v>-1.noarch.rpm` | `dnf install ./certwarden-pull-<v>-1.noarch.rpm` |
| openSUSE | `certwarden-pull-<v>-1.noarch.rpm` | `zypper install ./certwarden-pull-<v>-1.noarch.rpm` |
| Arch, Manjaro | `certwarden-pull-<v>-1-any.pkg.tar.zst` | `pacman -U ./certwarden-pull-<v>-1-any.pkg.tar.zst` |
| Alpine | `certwarden-pull-<v>-r0.apk` | `apk add --allow-untrusted ./certwarden-pull-<v>-r0.apk` |
| Gentoo, Void, anything else | `certwarden-pull-<v>.tar.gz` | unpack, then `./install.sh` (installs to `/usr/local`) |

The rpm and Arch packages are signed with the key above. For the tarball you need `bash`, `curl`, `openssl` and `flock`.

Then configure it:

```
certwarden-pull setup
```

## Configuring over SSH without leaving keys in your history

Any setting given as `KEY=-`, or as a bare `KEY`, is asked for instead of being taken from the command
line. On a terminal the prompt is hidden. Without a terminal, the value is read as one line from stdin:

```
ssh -t root@host certwarden-pull config set CW_CERT_APIKEY CW_KEY_APIKEY    # hidden prompts
ssh root@host certwarden-pull config set CW_CERT_APIKEY=- < cert.apikey      # from a file
pass show cw/host | ssh root@host certwarden-pull config set CW_KEY_APIKEY=- # from a password manager
```

If several keys ask for values from stdin, they read one line each, in order. `setup` is interactive and
needs `ssh -t`.

## Configuration

Nothing site-specific is hardcoded. Settings live in `/etc/certwarden-pull/certwarden-pull.conf` (mode 600,
`KEY="value"` lines). The file is parsed, never sourced. Change settings with `certwarden-pull setup` or
`certwarden-pull config set KEY=VALUE ...`. Every value is validated, and the schedule is re-applied after
each change.

| Setting | Key | Default |
|---|---|---|
| Cert Warden host name | `CW_HOST` | (required) |
| HTTPS port | `CW_PORT` | `4055` |
| Base path | `CW_PATH` | `/certwarden` |
| Pin to IP | `CW_IP` | blank (use DNS) |
| Custom CA file | `CW_CA_FILE` | blank (system CAs) |
| Host name(s) the cert must cover | `NAMES` | (required) |
| Certificate name / API key | `CW_CERT` / `CW_CERT_APIKEY` | (required) |
| Private key name / API key | `CW_KEY` / `CW_KEY_APIKEY` | key name = certificate name |
| Reject if valid for less than (hours) | `MIN_VALID_HOURS` | `24` |
| Install target | `TARGET` | `files`, or `proxmox` |
| **files:** certificate (full chain) | `CERT_FILE` | `/etc/ssl/certwarden-pull/fullchain.pem` |
| **files:** private key | `KEY_FILE` | `/etc/ssl/certwarden-pull/privkey.pem` |
| **files:** chain + key in one file | `BUNDLE_FILE` | blank (e.g. for HAProxy) |
| **files:** owner, `user[:group]` | `FILE_OWNER` | blank (root) |
| **files:** key and bundle file mode | `KEY_MODE` | `600` |
| **files:** check before reload | `VALIDATE_COMMAND` | blank |
| **files:** reload command | `RELOAD_COMMAND` | blank |
| **files:** local port that must serve the new cert | `VERIFY_PORT` | blank (no check) |
| **proxmox:** restart pveproxy | `RESTART_PVEPROXY` | `yes` |
| Command after every install | `POST_COMMAND` | blank |
| Scheduler | `SCHEDULER` | `auto` (systemd if running, else cron), `systemd`, `cron` |
| Schedule | `SCHEDULE` | `disabled`, `hourly`/`daily`/`weekly`/`monthly`, or an `OnCalendar` expression (systemd) / 5 cron fields (cron) |
| Random delay per scheduled run | `RANDOM_DELAY` | `15min` (`0`, `90s`, `15min`, `1h`) |

Leave `CERT_FILE` and `KEY_FILE` blank to write only `BUNDLE_FILE`. The commands are run with `sh -c` as
root, and can chain several commands with `;` or `&&`.

### Examples

```
# nginx (any distro)
certwarden-pull config set TARGET=files VALIDATE_COMMAND='nginx -t' RELOAD_COMMAND='systemctl reload nginx' VERIFY_PORT=443

# Apache on RHEL/Fedora
certwarden-pull config set VALIDATE_COMMAND='apachectl configtest' RELOAD_COMMAND='systemctl reload httpd'

# HAProxy: one combined file
certwarden-pull config set CERT_FILE= KEY_FILE= BUNDLE_FILE=/etc/haproxy/certs/site.pem \
  VALIDATE_COMMAND='haproxy -c -f /etc/haproxy/haproxy.cfg' RELOAD_COMMAND='systemctl reload haproxy'

# A service running as its own user, plus other services restarted afterwards
certwarden-pull config set FILE_OWNER=root:mosquitto KEY_MODE=640 \
  POST_COMMAND='systemctl restart mosquitto; systemctl restart grafana-server'

# Alpine/OpenRC
certwarden-pull config set RELOAD_COMMAND='rc-service nginx reload' SCHEDULE='0 5 * * *'

# Proxmox VE, and restart another proxy that reads pveproxy's files
certwarden-pull config set TARGET=proxmox POST_COMMAND='systemctl restart my-proxy'
```

### Schedule

With systemd, the schedule is a drop-in for `certwarden-pull.timer`
(`/etc/systemd/system/certwarden-pull.timer.d/schedule.conf`). Without systemd, it is a cron entry: in
`/etc/cron.d/certwarden-pull` (cronie, Debian cron), or a marked line in `/etc/crontabs/root` (BusyBox crond,
dcron). The keywords `hourly`, `daily`, `weekly` and `monthly` work with both, at the same times. Nothing is
scheduled until the config is complete and `SCHEDULE` is not `disabled`.

## Commands

```
certwarden-pull run                  # fetch, validate, install if changed
certwarden-pull test                 # fetch + validate only
certwarden-pull status               # summary (no secrets), installed cert, schedule
certwarden-pull setup                # interactive config
certwarden-pull config [show]        # all settings (API keys shown as set/not set)
certwarden-pull config set K=V ...   # change settings (K=- or K alone asks for the value)
certwarden-pull config reveal        # print the saved API keys
certwarden-pull install-files C K    # install a local cert + key through the same target (no download)
certwarden-pull log [N|clear]        # last N lines of /var/log/certwarden-pull.log, or clear it
journalctl -u certwarden-pull        # scheduled runs (systemd)
```

## Upgrading from `proxmox-certwarden-pull`

It is the same package name with the same config file. Install the new `.deb` over the old one. The first
install finds the existing config, sees `pvenode`, and adds `TARGET=proxmox`. Your schedule and keys are kept.

## Remove

| | Remove | |
|---|---|---|
| deb | `apt purge certwarden-pull` | `apt remove` keeps the settings (Debian's convention) |
| rpm | `dnf remove` / `zypper remove certwarden-pull` | |
| Arch | `pacman -R certwarden-pull` | |
| Alpine | `apk del certwarden-pull` | |
| tarball | `./install.sh uninstall --purge` | without `--purge` it keeps the settings |

Removing turns off the schedule and deletes `/etc/certwarden-pull` (settings and API keys) and the log. The
installed certificate stays in place.

## Build and test

```
./build.sh                 # dist/: tarball and .deb anywhere (Python fallback for dpkg-deb), plus .rpm/.pkg.tar.zst if rpmbuild/makepkg exist
tests/smoke/run.sh         # Docker: every distro below against a mock Cert Warden
tests/smoke/run.sh alpine fedora    # just these
tests/repo/run.sh          # Docker: signed repositories (throwaway keys), installed on every distro
```

The smoke test builds each distro's native package inside that distro's container and installs it with its
package manager. `tarball` tests `install.sh` on Alpine. It then runs the tool against a mock Cert Warden:
install, renewal, rollback, refused certificates, API errors, IP pinning, the Proxmox target, both
schedulers, keys read from stdin and removal. The distros tested are Debian, Ubuntu, Fedora, AlmaLinux,
openSUSE Leap, Arch and Alpine. The repository test builds the signed apt, rpm, pacman and apk repositories
with throwaway keys and installs from them on each distro, using the steps above. CI runs them on x86_64 and arm64 runners. Arch is x86_64 only, because
there is no official arm64 Arch image.

Releases: bump `VERSION`, add a `changelog` entry, push, then push the tag `v<version>`. GitHub Actions
builds and signs every package, publishes them with `SHA256SUMS`, and updates the repositories on GitHub
Pages. It needs two repository secrets: `SIGNING_KEY` (the GnuPG private key) and `APK_SIGNING_KEY` (the
Alpine RSA private key).

## License

GPL-3.0-or-later. See [LICENSE](LICENSE).
