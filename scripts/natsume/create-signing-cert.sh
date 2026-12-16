#!/usr/bin/env bash
# Create the stable self-signed code signing certificate for the Natsume AIRI app, on macOS.
#
# Why: macOS keeps the Accessibility, Microphone, and Screen Recording grants of an app by its code signature.
# A new ad-hoc signature at each build drops the grants. The same certificate at each build keeps them.
#
# The key and the certificate go to the login keychain only. The script writes the PKCS#12 file with a random
# password to a private temporary directory, imports it, and deletes it. It never prints the password.
# Nothing about the certificate enters the repository, a card, or a PR.
#
# Usage: create-signing-cert.sh [--name <identity name>]
# Exit code: 0 when the identity exists after the run, 1 for a failure, 2 for a usage error.
set -euo pipefail

name="${NATSUME_SIGN_IDENTITY:-Natsume AIRI Local Signing}"
while [ $# -gt 0 ]; do
  case "$1" in
    --name) name="${2:?--name needs a value}"; shift 2 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

if [ "$(uname -s)" != Darwin ]; then
  echo "create-signing-cert: this script runs on macOS only" >&2
  exit 1
fi

keychain="$HOME/Library/Keychains/login.keychain-db"

# No pipe here: with `pipefail`, a `grep` that exits at the first match can kill the writer with SIGPIPE.
has_identity() {
  local identities
  identities="$(security find-identity -v -p codesigning "$keychain" 2>/dev/null)" || return 1
  [[ "$identities" == *"\"$name\""* ]]
}

if has_identity; then
  echo "create-signing-cert: identity already exists: $name"
  exit 0
fi

# The system openssl is LibreSSL. Its PKCS#12 format imports into the keychain without the legacy flag.
openssl_bin=/usr/bin/openssl
work="$(mktemp -d)"
chmod 700 "$work"
trap 'rm -rf "$work"' EXIT

cat >"$work/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $name
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF

password="$("$openssl_bin" rand -hex 24)"
"$openssl_bin" req -x509 -newkey rsa:2048 -nodes -days 3650 \
  -keyout "$work/key.pem" -out "$work/cert.pem" -config "$work/cert.cnf" 2>/dev/null
PKCS12_PASSWORD="$password" "$openssl_bin" pkcs12 -export \
  -inkey "$work/key.pem" -in "$work/cert.pem" -out "$work/identity.p12" -passout env:PKCS12_PASSWORD
# The password is random and lives for this run only. `security import` has no way to read it from a file.
security import "$work/identity.p12" -k "$keychain" -f pkcs12 -P "$password" -T /usr/bin/codesign >/dev/null
unset password PKCS12_PASSWORD

# NOTICE:
# A self-signed certificate is valid for code signing only after the user trusts it.
# This command shows a macOS password dialog. A person must type the login password.
# Source: `security add-trusted-cert` man page.
# Removal condition: when the build uses a certificate from a real certificate authority.
echo "create-signing-cert: waiting for permission, macOS asks you to trust the certificate"
security add-trusted-cert -p codeSign -k "$keychain" "$work/cert.pem"

if has_identity; then
  echo "create-signing-cert: created identity: $name"
else
  echo "create-signing-cert: the identity is not valid for code signing: $name" >&2
  exit 1
fi
