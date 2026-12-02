#!/usr/bin/env bash
# Generates every secret the deployment needs, outside version control:
#   secrets/postgres_password    superuser password (Docker secret)
#   secrets/pgcrypto_pii_key     column-encryption key for personal data (users.phone)
#   secrets/pgcrypto_audit_key   column-encryption key for audit-log snapshots
#   secrets/backup_passphrase    passphrase for encrypted dumps, base backups and WAL
#   tls/ca.crt, tls/ca.key       demonstration certificate authority
#   tls/server.crt, server.key   server certificate (SAN: localhost, postgres, 127.0.0.1)
# Existing files are kept, so rerunning never rotates a key by accident.
set -euo pipefail
export MSYS_NO_PATHCONV=1   # stop Git Bash rewriting "/CN=..." into a Windows path
cd "$(dirname "$0")/.."

umask 077
mkdir -p secrets tls backups

gen_secret() {
  local f="secrets/$1"
  if [[ -s $f ]]; then
    echo "kept      $f"
  else
    # Strip CR as well as LF: OpenSSL on Windows (Git Bash) ends its output with CRLF.
    openssl rand -base64 48 | tr -d '\r\n' > "$f"
    echo "generated $f"
  fi
}

gen_secret postgres_password
gen_secret pgcrypto_pii_key
gen_secret pgcrypto_audit_key
gen_secret backup_passphrase

if [[ -s tls/server.key && -s tls/server.crt && -s tls/ca.crt ]]; then
  echo "kept      tls/ server certificate and CA"
else
  openssl req -x509 -newkey rsa:3072 -sha256 -nodes -days 825 \
    -subj "/CN=University CMS demo CA" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" \
    -keyout tls/ca.key -out tls/ca.crt 2>/dev/null
  openssl req -newkey rsa:3072 -sha256 -nodes \
    -subj "/CN=localhost" \
    -keyout tls/server.key -out tls/server.csr 2>/dev/null
  cat > tls/server.ext <<'EOF'
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature,keyEncipherment
extendedKeyUsage=serverAuth
subjectAltName=DNS:localhost,DNS:postgres,IP:127.0.0.1
EOF
  openssl x509 -req -sha256 -days 397 -in tls/server.csr \
    -CA tls/ca.crt -CAkey tls/ca.key -CAcreateserial \
    -extfile tls/server.ext -out tls/server.crt 2>/dev/null
  rm -f tls/server.csr tls/server.ext tls/ca.srl
  echo "generated tls/ca.crt tls/ca.key tls/server.crt tls/server.key"
fi

openssl x509 -in tls/server.crt -noout -subject -enddate -ext subjectAltName
echo "Keep secrets/ and tls/ca.key out of git and store a copy of secrets/ in the key escrow"
echo "(see evidence/encryption_and_backup.md). Without the keys, encrypted columns and backups cannot be recovered."
