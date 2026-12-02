#!/bin/sh
# PostgreSQL archive_command: archive_wal.sh %p %f
# Encrypts each completed WAL segment with AES-256 (GnuPG symmetric mode) before it
# reaches the archive, so continuous-archiving files are never stored in plaintext.
#
# Segments go to /backups/wal/<database system identifier>/. Every initdb produces a new
# identifier, so a re-initialised cluster (docker compose down -v) never collides with,
# or overwrites, the archive of an earlier cluster.
set -eu

src=$1
name=$2

sysid=$(pg_controldata "${PGDATA:-/var/lib/postgresql/data}" | awk -F': *' '/Database system identifier/ {print $2}')
[ -n "$sysid" ] || { echo "archive_wal: cannot read the database system identifier" >&2; exit 1; }
dir=/backups/wal/$sysid
out="$dir/$name.gpg"

mkdir -p "$dir"
# Never overwrite an archived segment (PostgreSQL documentation requirement).
if [ -f "$out" ]; then
  echo "archive_wal: $out already exists" >&2
  exit 1
fi

export GNUPGHOME=/tmp/gnupg-wal
mkdir -p "$GNUPGHOME"
chmod 700 "$GNUPGHOME"

gpg --batch --yes --quiet --no-symkey-cache --pinentry-mode loopback \
    --passphrase-file /run/secrets/backup_passphrase \
    --symmetric --cipher-algo AES256 \
    -o "$out.tmp" "$src"
mv "$out.tmp" "$out"
