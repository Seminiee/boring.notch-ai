#!/bin/bash
# Create a self-signed code-signing certificate for local builds of this fork (run once).
#
#   scripts/setup-signing.sh
#
# Why: an ad hoc signature ("Sign to Run Locally") is identified by the build's hash, so every
# rebuild looks like a new app to macOS and Calendar / Accessibility permissions are asked again.
# Signing every build with the same certificate makes the app's identity "this bundle id + this
# certificate", and permissions survive rebuilds. scripts/install.sh uses it automatically.
#
# - The certificate and its private key live only in your login keychain. Nothing is uploaded.
# - No Apple ID or developer account is involved. Valid for 10 years.
# - The first build that uses it may show "codesign wants to use key …": click "Always Allow".
set -euo pipefail
umask 077

NAME="Boring Notch AI Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"
OPENSSL=/usr/bin/openssl   # macOS LibreSSL: its .p12 files are readable by `security import`

if security find-certificate -c "$NAME" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "Certificate \"$NAME\" already exists in the login keychain. Nothing to do."
    exit 0
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/bn-signing-XXXXXX")
cleanup() {
    rm -f "$WORK/key.pem" "$WORK/cert.pem" "$WORK/cert.p12" "$WORK/req.cnf"
    rmdir "$WORK" 2>/dev/null || true
}
trap cleanup EXIT

cat > "$WORK/req.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $NAME
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
subjectKeyIdentifier = hash
EOF

echo "==> Creating the certificate…"
"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 -sha256 \
    -config "$WORK/req.cnf" -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null

# A throwaway password only protects the .p12 between these two commands.
P12PASS=$("$OPENSSL" rand -hex 16)
"$OPENSSL" pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$NAME" \
    -out "$WORK/cert.p12" -passout "pass:$P12PASS"

echo "==> Adding it to the login keychain (codesign may use the key)…"
security import "$WORK/cert.p12" -k "$KEYCHAIN" -P "$P12PASS" -f pkcs12 \
    -T /usr/bin/codesign -T /usr/bin/security >/dev/null

echo "==> Trusting it for code signing (macOS asks for your password once)…"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$WORK/cert.pem"

if security find-identity -v -p codesigning | grep -q "\"$NAME\""; then
    echo "==> Done. scripts/install.sh will now sign with \"$NAME\"."
else
    echo "The certificate was added but is not listed as a valid signing identity." >&2
    echo "Open Keychain Access, find \"$NAME\", and set Trust → Code Signing to Always Trust." >&2
    exit 1
fi
