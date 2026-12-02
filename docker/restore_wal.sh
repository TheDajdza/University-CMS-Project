#!/bin/sh
# PostgreSQL restore_command for point-in-time recovery: restore_wal.sh %f %p
# Decrypts an archived WAL segment produced by archive_wal.sh. A cluster restored from a
# base backup keeps the original system identifier, so it reads its own archive folder.
set -eu

name=$1
dest=$2

sysid=$(pg_controldata "${PGDATA:-/var/lib/postgresql/data}" | awk -F': *' '/Database system identifier/ {print $2}')
src="/backups/wal/$sysid/$name.gpg"

# A missing file is normal at the end of the archive; PostgreSQL expects a non-zero exit.
[ -f "$src" ] || exit 1

export GNUPGHOME=/tmp/gnupg-wal
mkdir -p "$GNUPGHOME"
chmod 700 "$GNUPGHOME"

gpg --batch --yes --quiet --no-symkey-cache --pinentry-mode loopback \
    --passphrase-file /run/secrets/backup_passphrase \
    --decrypt -o "$dest" "$src"
