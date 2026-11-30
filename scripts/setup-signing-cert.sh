#!/usr/bin/env bash
set -euo pipefail

CERT_NAME="${SIGNING_IDENTITY:-Imperial AI Chancellor Local Dev}"
LOGIN_KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "$LOGIN_KEYCHAIN" 2>/dev/null | grep -Fq "\"$CERT_NAME\""; then
  echo "✅ Signing certificate already exists: $CERT_NAME"
  exit 0
fi

TMP_DIR="$(mktemp -d /tmp/iac-cert.XXXXXX)"
trap 'rm -rf "$TMP_DIR"' EXIT

CNF="$TMP_DIR/cert.cnf"
KEY="$TMP_DIR/key.pem"
CRT="$TMP_DIR/cert.pem"
P12="$TMP_DIR/cert.p12"
P12_PASS="imperial-local-dev"

cat > "$CNF" <<EOF
[ req ]
default_bits       = 2048
distinguished_name = req_dn
x509_extensions    = v3_codesign
prompt             = no

[ req_dn ]
CN = $CERT_NAME
O  = Imperial AI Chancellor

[ v3_codesign ]
basicConstraints       = critical, CA:false
keyUsage               = critical, digitalSignature
extendedKeyUsage       = critical, codeSigning
subjectKeyIdentifier   = hash
EOF

echo "==> Generating 10-year local macOS Code Signing certificate ($CERT_NAME)..."
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$KEY" \
  -out "$CRT" \
  -days 3650 \
  -config "$CNF" >/dev/null 2>&1

openssl pkcs12 -export \
  -inkey "$KEY" \
  -in "$CRT" \
  -out "$P12" \
  -passout "pass:$P12_PASS" >/dev/null 2>&1

echo "==> Importing certificate into your Login Keychain..."
security import "$P12" \
  -f pkcs12 \
  -k "$LOGIN_KEYCHAIN" \
  -P "$P12_PASS" \
  -T /usr/bin/codesign \
  -T /usr/bin/security >/dev/null

echo "==> Trusting certificate for macOS Code Signing (may prompt Touch ID / password once)..."
security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KEYCHAIN" "$CRT"

echo ""
echo "✅ Local signing identity ready:"
security find-identity -v -p codesigning "$LOGIN_KEYCHAIN" | grep -F "$CERT_NAME" || true
echo ""
echo "Next: run ./scripts/build-app.sh — it will automatically sign local builds with \"$CERT_NAME\""
echo "so macOS Accessibility permission typically persists across future local rebuilds using this certificate."
