#!/usr/bin/env bash
# Creates a self-signed code-signing identity named "AltSpaces Local Signing" in the
# login keychain, so scripts/bundle.sh signs every build the same way and macOS
# keeps AltSpaces' Accessibility permission across rebuilds.
# Run once. macOS may ask for your login password when trusting the certificate.
set -euo pipefail

NAME="AltSpaces Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning | grep -q "\"$NAME\""; then
    echo "\"$NAME\" already exists; nothing to do."
    exit 0
fi

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/cert.cnf" <<CNF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CNF

openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" -config "$WORK/cert.cnf"

# Throwaway password just for moving the key into the keychain.
P12_PASS="altspaces-$RANDOM$RANDOM"
# -legacy keeps the p12 readable by `security` when openssl is 3.x.
LEGACY=""
openssl pkcs12 -help 2>&1 | grep -q -- "-legacy" && LEGACY="-legacy"
openssl pkcs12 -export $LEGACY -inkey "$WORK/key.pem" -in "$WORK/cert.pem" \
    -name "$NAME" -out "$WORK/id.p12" -passout "pass:$P12_PASS"

security import "$WORK/id.p12" -k "$KEYCHAIN" -P "$P12_PASS" -T /usr/bin/codesign

# Trust the certificate for code signing (user trust settings; macOS shows a
# password / Touch ID prompt for this step).
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

echo
security find-identity -v -p codesigning | grep "\"$NAME\"" && echo "Created \"$NAME\"."
echo "Next: scripts/bundle.sh, then allow AltSpaces in Accessibility one last time;"
echo "later rebuilds keep the permission."
