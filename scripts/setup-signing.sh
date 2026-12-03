#!/usr/bin/env bash
set -euo pipefail

identity="Alternative Tab Local Signing"
if security find-identity -v -p codesigning | awk -F '"' -v name="$identity" '
    $2 == name { found = 1 }
    END { exit !found }
'; then
    printf '%s already exists.\n' "$identity"
    exit 0
fi

keychain="$(security login-keychain | sed -E 's/^[[:space:]]*"([^"]*)"[[:space:]]*$/\1/')"
umask 077
temp_dir="$(mktemp -d)"
certificate_hash=""
cleanup() {
    if [[ -n "$certificate_hash" ]]; then
        security delete-identity -Z "$certificate_hash" -t "$keychain" 2>/dev/null ||
            security delete-certificate -Z "$certificate_hash" -t "$keychain" 2>/dev/null ||
            true
    fi
    rm -rf "$temp_dir"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

cat > "$temp_dir/openssl.cnf" <<EOF
[req]
distinguished_name = subject
x509_extensions = code_signing
prompt = no

[subject]
CN = $identity

[code_signing]
basicConstraints = critical,CA:FALSE
keyUsage = critical,digitalSignature
extendedKeyUsage = codeSigning
EOF

/usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 3650 \
    -config "$temp_dir/openssl.cnf" \
    -keyout "$temp_dir/key.pem" -out "$temp_dir/cert.pem"
cat "$temp_dir/cert.pem" "$temp_dir/key.pem" > "$temp_dir/identity.pem"
certificate_hash="$(/usr/bin/openssl x509 -in "$temp_dir/cert.pem" -noout -fingerprint -sha1 |
    cut -d = -f 2 | tr -d :)"

security import "$temp_dir/identity.pem" -k "$keychain" -f pemseq -T /usr/bin/codesign
security add-trusted-cert -r trustRoot -p codeSign -k "$keychain" "$temp_dir/cert.pem"
security find-identity -v -p codesigning "$keychain" | awk -v hash="$certificate_hash" '
    $2 == hash { found = 1 }
    END { exit !found }
'

certificate_hash=""
printf 'Created %s in the login keychain.\n' "$identity"
