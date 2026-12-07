# Built by ./build.sh rpm (needs rpmbuild); the version comes from VERSION.
Name:           certwarden-pull
Version:        %{cwp_version}
Release:        1
Summary:        Pull this host's TLS certificate from Cert Warden
License:        GPL-3.0-or-later
URL:            https://github.com/maxandcheeses/linux-certwarden-pull
Source0:        %{name}-%{version}.tar.gz
BuildArch:      noarch
Requires:       bash curl openssl ca-certificates /usr/bin/flock

%description
Downloads the host's certificate and private key from a Cert Warden server over HTTPS (one API key
each), validates them (names, expiry, key match) and installs them only when the certificate changed:
as files for any service (validate and reload commands, with rollback), or on Proxmox VE with pvenode.
Runs on a systemd timer or cron.

%prep
%setup -q

%build

%install
./install.sh --destdir %{buildroot} --prefix /usr --no-hooks
rm -rf %{buildroot}/usr/share/doc/%{name}

%post
%{_bindir}/certwarden-pull _post-install || :

%preun
if [ "$1" -eq 0 ]; then %{_bindir}/certwarden-pull _pre-remove || :; fi

%files
%license LICENSE
%doc README.md
%{_bindir}/certwarden-pull
%{_mandir}/man8/certwarden-pull.8*
/usr/lib/systemd/system/certwarden-pull.service
/usr/lib/systemd/system/certwarden-pull.timer
