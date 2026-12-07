#!/bin/bash
# Makes the throwaway PKI for the smoke test in /smoke (a Docker volume). Keep this file the same in all
# certwarden-pull repos.
#   pki/ca.crt                     test CA (the client's CW_CA_FILE)
#   pki/cw.crt, cw.key             the mock's TLS cert: certwarden.test + pinned.certwarden.test
#   pki/<scenario>/fullchain.pem   what the mock serves as the node's certificate
#   pki/<scenario>/privkey.pem     ... and its private key
# Scenarios: good, renewed (new key), wrongsan (other name), expiring (valid 1h), mismatch (good cert +
# renewed key). Node names: node.smoke.test alt.smoke.test
set -euo pipefail
P=/smoke/pki
mkdir -p "$P" /smoke/mock/certificates /smoke/mock/privatekeys
cd "$P"
q() { "$@" 2>/dev/null; }
q openssl req -x509 -newkey rsa:2048 -nodes -keyout ca.key -out ca.crt -days 3 -subj "/CN=Smoke Test CA"

leaf() {  # dir names days|hours:N : new key + cert for the comma-separated names, signed by the CA
  local d=$P/$1
  mkdir -p "$d"
  q openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out "$d/privkey.pem"
  q openssl req -new -key "$d/privkey.pem" -out "$d/req.csr" -subj "/CN=${2%%,*}"
  local san="DNS:${2//,/,DNS:}"
  printf 'subjectAltName=%s\n' "$san" > "$d/ext.cnf"
  case $3 in
    hours:*) q openssl x509 -req -in "$d/req.csr" -CA ca.crt -CAkey ca.key -CAcreateserial \
               -not_before "$(date -u +%Y%m%d%H%M%SZ)" -not_after "$(date -u -d "+${3#hours:} hour" +%Y%m%d%H%M%SZ)" \
               -extfile "$d/ext.cnf" -out "$d/cert.pem" ;;
    *) q openssl x509 -req -in "$d/req.csr" -CA ca.crt -CAkey ca.key -CAcreateserial -days "$3" \
         -extfile "$d/ext.cnf" -out "$d/cert.pem" ;;
  esac
  cat "$d/cert.pem" ca.crt > "$d/fullchain.pem"
  rm -f "$d/req.csr" "$d/ext.cnf"
}

leaf . certwarden.test,pinned.certwarden.test 3   # the mock's own TLS cert, in pki/ itself
mv cert.pem cw.crt; mv privkey.pem cw.key; rm -f fullchain.pem
leaf good node.smoke.test,alt.smoke.test 30
leaf renewed node.smoke.test,alt.smoke.test 30
leaf wrongsan other.smoke.test 30
leaf expiring node.smoke.test,alt.smoke.test hours:1
mkdir -p mismatch; cp good/fullchain.pem mismatch/; cp renewed/privkey.pem mismatch/

# The node's API keys in the mock (test values, not secrets).
printf 'smoke-cert-key\n' > /smoke/mock/certificates/node.apikey
printf 'smoke-privkey-key\n' > /smoke/mock/privatekeys/node.apikey
chmod -R a+rX /smoke
