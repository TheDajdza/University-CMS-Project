#!/usr/bin/env bash
# Nightly logical backup: encrypted custom-format pg_dump of the university database.
#
#   bash scripts/backup.sh            -> backups/logical/university_cms_<UTC>.dump.gpg
#
# The dump is streamed from the container straight into GnuPG (AES-256), so no
# plaintext copy is ever written to disk. A SHA-256 checksum is stored next to it and
# dumps older than BACKUP_RETENTION_DAYS (default 14) are deleted.
source "$(dirname "$0")/lib.sh"
require_secrets

RETENTION_DAYS=${BACKUP_RETENTION_DAYS:-14}
dir=backups/logical
mkdir -p "$dir"
out="$dir/${DB_NAME}_$(stamp).dump.gpg"

su_exec pg_dump -U postgres -d "$DB_NAME" -Fc | gpg_encrypt "$out.tmp"
mv "$out.tmp" "$out"
(cd "$dir" && sha256sum "$(basename "$out")" > "$(basename "$out").sha256")

echo "Encrypted backup: $out ($(wc -c < "$out") bytes)"

# Retention: remove encrypted dumps (and their checksums) older than the window.
find "$dir" -name "${DB_NAME}_*.dump.gpg" -mtime +"$RETENTION_DAYS" -print -delete | sed 's/^/Expired: /'
find "$dir" -name "${DB_NAME}_*.dump.gpg.sha256" -mtime +"$RETENTION_DAYS" -delete
