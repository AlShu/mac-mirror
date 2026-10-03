#!/bin/bash
# One-time setup: create a stable self-signed code-signing certificate so macOS
# can remember ScreenPeek's Screen Recording permission across launches/rebuilds.
# Ad-hoc signing (codesign -s -) is NOT a stable identity and causes the endless
# "grant permission -> quit -> reopen -> asks again" loop.
set -euo pipefail

IDENTITY="ScreenPeek Local"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$IDENTITY"; then
    echo "Code-signing identity '$IDENTITY' already exists. Nothing to do."
    exit 0
fi

# Leftover from an earlier run whose trust step didn't finish: trust it instead of making a duplicate.
if security find-certificate -c "$IDENTITY" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "==> '$IDENTITY' exists but is not trusted for code signing; trusting it (macOS asks for your password)"
    security find-certificate -c "$IDENTITY" -p "$KEYCHAIN" > "${TMPDIR:-/tmp}/screenpeek-cert.pem"
    security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "${TMPDIR:-/tmp}/screenpeek-cert.pem"
    rm -f "${TMPDIR:-/tmp}/screenpeek-cert.pem"
    exit 0
fi

# macOS `security import` only reads PKCS#12 with the old SHA1/3DES algorithms. The system
# /usr/bin/openssl (LibreSSL) writes those by default; Homebrew's OpenSSL 3 needs -legacy.
OPENSSL=/usr/bin/openssl
[[ -x $OPENSSL ]] || OPENSSL=openssl
P12_FLAGS=()
if "$OPENSSL" version | grep -q '^OpenSSL 3'; then P12_FLAGS=(-legacy); fi

echo "==> Creating self-signed code-signing certificate '$IDENTITY'"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat > "$TMP/openssl.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = v3
prompt = no
[dn]
CN = $IDENTITY
[v3]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
EOF

"$OPENSSL" req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$TMP/key.pem" -out "$TMP/cert.pem" -config "$TMP/openssl.cnf"

"$OPENSSL" pkcs12 -export ${P12_FLAGS[@]+"${P12_FLAGS[@]}"} -out "$TMP/id.p12" -name "$IDENTITY" \
    -inkey "$TMP/key.pem" -in "$TMP/cert.pem" -passout pass:screenpeek

# Import cert + key into the login keychain and let codesign use it without prompts.
security import "$TMP/id.p12" -k "$KEYCHAIN" -P screenpeek -T /usr/bin/codesign

# Without trust, `find-identity -v` doesn't list it and every run would create a duplicate.
echo "==> Trusting it for code signing (macOS asks for your password)"
security add-trusted-cert -r trustRoot -p codeSign -k "$KEYCHAIN" "$TMP/cert.pem"

echo ""
echo "Done. Created '$IDENTITY' in your login keychain."
echo "Now rebuild:  ./build.sh"
echo ""
echo "The FIRST time you build, macOS may ask to allow 'codesign' to use the key —"
echo "click \"Always Allow\"."
