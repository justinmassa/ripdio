#!/bin/bash
# One-time: creates "RIPdio Dev Signing", a private code-signing certificate for development
# builds (see scripts/dev-build.sh). Nothing leaves this Mac.
#
# The key lives in its own Keychain file, ~/Library/Keychains/ripdio-signing.keychain-db, never
# the login Keychain: macOS asks the person to approve each use of a login-Keychain key by
# codesign, and approving needs their Mac password. This Keychain has its own random password,
# kept at ~/.config/ripdio/signing-keychain-password (mode 600), so the build unlocks it without
# asking. It holds only this one development key, which can sign nothing but local builds.
set -euo pipefail
NAME="RIPdio Dev Signing"
KC="$HOME/Library/Keychains/ripdio-signing.keychain-db"
PASSFILE="$HOME/.config/ripdio/signing-keychain-password"
if [[ -f "$KC" && -f "$PASSFILE" ]]; then echo "Already installed."; exit 0; fi

mkdir -p "$(dirname "$PASSFILE")"; chmod 700 "$(dirname "$PASSFILE")"
umask 077
openssl rand -hex 24 > "$PASSFILE"
KCPASS=$(cat "$PASSFILE")
security create-keychain -p "$KCPASS" "$KC"
security set-keychain-settings "$KC"   # no auto-lock timer; the build unlocks it each run

WORK=$(mktemp -d)
cat > "$WORK/cert.cnf" <<CNF
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=$NAME
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
CNF
openssl req -x509 -newkey rsa:2048 -nodes -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -days 3650 -config "$WORK/cert.cnf" 2>/dev/null
P12PASS=$(openssl rand -hex 16)
openssl pkcs12 -export -legacy -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" -out "$WORK/id.p12" -passout "pass:$P12PASS" 2>/dev/null \
  || openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" -out "$WORK/id.p12" -passout "pass:$P12PASS"
security import "$WORK/id.p12" -k "$KC" -P "$P12PASS" -T /usr/bin/codesign
# Lets codesign use the key without a prompt; needs this Keychain's password, which we hold.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KCPASS" "$KC" >/dev/null
rm -P "$WORK/key.pem" "$WORK/id.p12"
# codesign only finds identities in Keychains on the user's search list: append ours, keep the rest.
CURRENT=$(security list-keychains -d user | tr -d '"' | xargs)
security list-keychains -d user -s $CURRENT "$KC"
echo "Installed \"$NAME\" in $KC"
