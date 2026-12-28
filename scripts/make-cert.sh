#!/bin/bash
# Creates the self-signed code-signing certificate that scripts/sign.sh looks for, in your login
# keychain. An app signed with it is the same app to macOS after every rebuild, so Microphone and
# Accessibility are granted once. The certificate is only good for that: nobody else trusts it.
# Usage: scripts/make-cert.sh      Name: $SIGN_IDENTITY (default "Musita Dev")
#                                  Keychain: $KEYCHAIN (default the login one)
set -euo pipefail

IDENTITY="${SIGN_IDENTITY:-Musita Dev}"
if [[ "$IDENTITY" == "Musita Dev" ]] && security find-certificate -c "Susurro Dev" >/dev/null 2>&1; then
    echo "using 'Susurro Dev', made when the app was called Susurro"
    exit 0
fi
if security find-certificate -c "$IDENTITY" >/dev/null 2>&1; then
    echo "'$IDENTITY' is already in the keychain"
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
CN = $IDENTITY
[ext]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
CNF

# The system's openssl (LibreSSL) writes a PKCS#12 file the keychain can read; OpenSSL 3 from
# Homebrew doesn't without -legacy. The passphrase only protects the file on its way in.
PASS="$(/usr/bin/openssl rand -hex 16)"
/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -config "$WORK/cert.cnf" \
    -keyout "$WORK/key.pem" -out "$WORK/cert.pem" 2>/dev/null
/usr/bin/openssl pkcs12 -export -inkey "$WORK/key.pem" -in "$WORK/cert.pem" -name "$IDENTITY" \
    -out "$WORK/dev.p12" -passout "pass:$PASS"
# -x: the key can't be exported again. -T: codesign may use it without asking each time.
security import "$WORK/dev.p12" -k "${KEYCHAIN:-$HOME/Library/Keychains/login.keychain-db}" -P "$PASS" -x -T /usr/bin/codesign
echo "created '$IDENTITY'. Rebuild with scripts/build-app.sh --install and grant the permissions one last time."
