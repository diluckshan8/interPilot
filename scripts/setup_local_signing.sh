#!/usr/bin/env bash
set -euo pipefail

# Creates a persistent self-signed local code-signing certificate so macOS TCC permissions
# (Microphone, System Audio Recording, Accessibility) do NOT reset on every local rebuild.

CERT_NAME="${1:-interPilot Local Dev}"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning "$KEYCHAIN" 2>/dev/null | grep -q "\"${CERT_NAME}\""; then
  echo "Certificate '${CERT_NAME}' already exists in login keychain."
  exit 0
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "$TMP_DIR/cert.cfg" <<EOF
[req]
distinguished_name = req_distinguished_name
x509_extensions = v3_req
prompt = no

[req_distinguished_name]
CN = ${CERT_NAME}

[v3_req]
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
basicConstraints = critical, CA:false
subjectKeyIdentifier = hash
EOF

echo "Generating persistent self-signed certificate '${CERT_NAME}'..."
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout "$TMP_DIR/key.pem" \
  -out "$TMP_DIR/cert.pem" \
  -days 3650 \
  -config "$TMP_DIR/cert.cfg" >/dev/null 2>&1

openssl pkcs12 -export \
  -inkey "$TMP_DIR/key.pem" \
  -in "$TMP_DIR/cert.pem" \
  -out "$TMP_DIR/cert.p12" \
  -passout pass:interpilot >/dev/null 2>&1

echo "Importing certificate into login keychain ($KEYCHAIN)..."
security import "$TMP_DIR/cert.p12" -k "$KEYCHAIN" -P interpilot -T /usr/bin/codesign -A

echo "Marking certificate trusted for code signing (macOS may prompt for your login password)..."
security add-trusted-cert -d -r trustRoot -k "$KEYCHAIN" "$TMP_DIR/cert.pem" || true

echo ""
echo "Done! Verify with:"
echo "  security find-identity -v -p codesigning"
echo "Then build with:"
echo "  CODESIGN_IDENTITY=\"${CERT_NAME}\" ./scripts/build_dmg.sh"
