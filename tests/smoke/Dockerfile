# Image for the mock Cert Warden (python3) and the throwaway PKI (gen-certs.sh). The package itself is tested
# in each distro's own image (see run.sh and setup.sh).
FROM debian:stable-slim
RUN apt-get -qq update \
 && apt-get -qq install -y --no-install-recommends bash openssl ca-certificates python3 >/dev/null \
 && rm -rf /var/lib/apt/lists/*
