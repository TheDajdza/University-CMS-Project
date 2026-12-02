#!/bin/sh
# Copies the TLS certificate and key from the read-only bind mount into a
# location owned by the postgres user with the permissions PostgreSQL requires
# (the private key must be 0600), then hands over to the official entrypoint.
set -eu

src=/tls-src
dst=/var/lib/postgresql/tls

for f in server.crt server.key; do
  if [ ! -s "$src/$f" ]; then
    echo "entrypoint-tls: missing $src/$f - run scripts/setup_secrets.sh first" >&2
    exit 1
  fi
done

install -d -o postgres -g postgres -m 700 "$dst"
install -o postgres -g postgres -m 644 "$src/server.crt" "$dst/server.crt"
install -o postgres -g postgres -m 600 "$src/server.key" "$dst/server.key"
if [ -s "$src/ca.crt" ]; then
  install -o postgres -g postgres -m 644 "$src/ca.crt" "$dst/ca.crt"
fi

exec docker-entrypoint.sh "$@"
