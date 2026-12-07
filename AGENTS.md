# AGENTS.md

Guidance for AI coding agents working in this repo: **Cert Warden Pull for Linux** (`certwarden-pull`). It
pulls a host's TLS certificate from [Cert Warden](https://www.certwarden.com/) and installs it as files for
any service (`TARGET=files`) or on Proxmox VE (`TARGET=proxmox`). See `README.md` for what it does for users.
It supersedes `proxmox-certwarden-pull` (same package name and config file). The siblings are
`unraid-certwarden-pull`, `glinet-certwarden-pull` and `docker-certwarden-pull`. Keep behaviour and setting
names in step where they overlap. License: GPL-3.0-or-later.

## Layout

```
VERSION                          the version (YYYY.MM.DD[.N]); build.sh, install.sh and CI read it
build.sh                         dist/: tar, deb (dpkg-deb or Python), rpm (rpmbuild), arch (makepkg, non-root)
install.sh                       the one place that knows install paths: tarball installs, and every package
                                 (--destdir --prefix /usr --no-hooks)
src/certwarden-pull              the tool (bash): run/test/status/setup/config/install-files/log/apply-schedule
src/certwarden-pull.{service,timer}   systemd units (@BINDIR@ filled in by install.sh; timer has no OnCalendar)
src/certwarden-pull.8            man page (gzipped by install.sh)
packaging/deb/                   control (@VERSION@), postinst/prerm/postrm (POSIX sh), copyright
packaging/rpm/certwarden-pull.spec
packaging/arch/PKGBUILD, certwarden-pull.install
changelog                        Debian changelog format, newest first (also the release notes)
tests/smoke/                     multi-distro smoke test against a mock Cert Warden (Docker), see below
```

Runtime files on the host:

| Path | What |
|---|---|
| `/etc/certwarden-pull/certwarden-pull.conf` | settings incl. API keys (dir 700, file 600). Not a conffile: written by the tool. deb purge / `install.sh uninstall --purge` delete it |
| `/etc/systemd/system/certwarden-pull.timer.d/schedule.conf` | systemd schedule (`apply-schedule`) |
| `/etc/cron.d/certwarden-pull`, or a line marked `# certwarden-pull-managed` in `/etc/crontabs/root` | cron schedule (`apply-schedule`) |
| `/var/log/certwarden-pull.log` | the tool's log (last 1000 lines) |
| `/run/certwarden-pull.lock` (`/tmp` if `/run` isn't writable) | `flock` lock on fd 9 |

## Portability

The packages must run on Debian/Ubuntu, Fedora/RHEL, openSUSE, Arch and Alpine (BusyBox), on any CPU.
- bash 4.4+, curl, OpenSSL 1.1.1+ (`cert_sans` falls back to `-text` for older), `flock`. No GNU-only options:
  `stat -c`, `readlink -f`, `mktemp`, `timeout` and `grep -qixF` all work with BusyBox. No `hostname`
  (Arch lacks it): use `uname -n`. No compiled code: packages are `all`/`noarch`/`any`.
- Binary in `/usr/bin` (Arch forbids `/usr/sbin`), units in `/usr/lib/systemd/system` for packages and in
  `/etc/systemd/system` for a `/usr/local` tarball install.
- **fd 9 is the run lock.** Anything that may leave a process behind (user commands, BusyBox `timeout`) runs
  with `9>&-`, or every later run reports "another run is in progress". The smoke test caught both cases.

## Rules

### Nothing site-specific is hardcoded
Host, IP, names and keys have **no** default. Only generic defaults are allowed: port 4055, `/certwarden`, 24h,
`files`, `/etc/ssl/certwarden-pull/{fullchain,privkey}.pem`, `600`, `yes`, `auto`, `disabled`, `15min`.
Never commit real host names, IPs, certificate names or keys, in code, examples or the changelog.

### Adding a setting
1. `KEYS` and the defaults block in `src/certwarden-pull`. Add it to `SECRETS`/`REQUIRED` (or `conf_missing`) if
   that applies.
2. A `validate` case for it. `config set` and `setup` refuse anything that doesn't validate.
3. A prompt in `cmd_setup`.
4. The settings table in `README.md`, plus the man page if it changes usage, plus a smoke check.

### Config file
`KEY="value"` lines, **parsed** by `read_conf`, which accepts only known keys. Never `source` or `eval` it.
Values may not contain `"` or newlines.

### Secrets
API keys are shown only by `config reveal`. `config show` and `status` print `(set)`/`(not set)`. They reach curl
on stdin (`--config -`), never in argv. `config set KEY=-` or a bare `KEY` asks for the value: hidden
on a terminal, otherwise one line from stdin. That way keys set over ssh stay out of shell history. Keep it that way.

### Commands (VALIDATE_COMMAND, RELOAD_COMMAND, POST_COMMAND)
Run by `run_cmd` with `sh -c`, stdin `/dev/null`, fd 9 closed. A failing validate or reload rolls back every
written file (`install_files`). POST_COMMAND runs after a successful install for both targets. Its failure is a
WARNING with exit 1, and it is never rolled back, because the new certificate is already live.

### Logging
`log` writes to stdout and the log file. Under systemd (`$JOURNAL_STREAM` set) it must **not** also call
`logger`, or every line lands in the journal twice. `run --cron` is quiet (log file + syslog only).

### Schedule
`SCHEDULER=auto` means systemd if `/run/systemd/system` exists, else cron. `SCHEDULE` is `disabled`, a keyword
(`hourly|daily|weekly|monthly`, the same times on both), or backend-specific: an `OnCalendar` expression (checked
with `systemd-analyze calendar`) or 5 cron fields. `config set` validates SCHEDULE last, because it depends on
SCHEDULER. `RANDOM_DELAY` uses our own format (`N`, `Ns`, `Nmin`, `Nh`), which becomes `RandomizedDelaySec=` or
a sleep in `run --cron`. `apply-schedule` writes one backend and removes the other. It schedules nothing
until the config is complete.

### Packaging
- Every format calls `install.sh`, and the maintainer scripts call `certwarden-pull _post-install` /
  `_pre-remove`, so the logic lives in one place. Deb `postrm purge` is inline (the binary is gone by then).
- `_post-install` upgrades a config from the Proxmox-only package: no `TARGET=` line plus `pvenode` present
  appends `TARGET="proxmox"`.
- Don't list Essential packages (`bash`, `util-linux`, ...) in the deb's `Depends`, because lintian errors on
  that. The rpm needs `/usr/bin/flock`, and Arch needs `util-linux`.
- Removing never touches the installed certificate.

## Smoke test (mock Cert Warden)

`tests/smoke/run.sh [distro ...]` (Docker). The distros are debian, ubuntu, fedora, alma, opensuse, arch and
alpine. Arch is skipped off x86_64 unless `SMOKE_PLATFORM=linux/amd64`, which runs it emulated.
- `mock-certwarden.py` and `gen-certs.sh` are copies from the sibling repos. Keep them identical there.
- `setup.sh` (POSIX sh) runs in a fresh container of the distro. It stubs `pvenode`/`systemctl`/`systemd-analyze`,
  builds that distro's own package with `build.sh`, installs it with the distro's package manager (Alpine:
  tarball + `install.sh`), then runs `checks.sh`.
- `checks.sh` uses a local `openssl s_server` on 8443 as the service, so reload and `VERIFY_PORT` are real. It
  covers stdin keys, install, unchanged, renewal, rollback, post command, bundle/owner/mode, refused certs,
  HTTP 401/404, untrusted TLS, IP pinning, bad settings, `install-files`, the proxmox target, both schedulers,
  non-root and removal. Each distro must end `RESULT: N passed, 0 failed`.

## Checks before finishing

```bash
shellcheck build.sh install.sh .github/scripts/check-version.sh src/certwarden-pull packaging/deb/{postinst,prerm,postrm} tests/smoke/*.sh
./build.sh
tests/smoke/run.sh            # all distros; must all end "0 failed"
# lintian runs in CI (debian:trixie) with --fail-on error
```

## Git and releases

Dated versions: `YYYY.MM.DD`, then `.1`, `.2` for more releases the same day. Bump `VERSION` and add a
`changelog` entry together (CI checks they agree). `dist/` is gitignored. Push the tag `v<version>`, and
`release.yml` runs the smoke matrix, builds the deb (lintian), rpm (Fedora) and Arch packages and the tarball,
then publishes them with `SHA256SUMS`. A manual run is a dry run. Never force-push or move tags. If a release
fails, fix it and release the next `.N`. CI's shellcheck may be older than a local one, and flags
`A && B || C` (SC2015): use `if`.
