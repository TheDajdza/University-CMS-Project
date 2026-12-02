# Backup scripts

Four standalone scripts that keep a simple backup cycle for the university CMS
database. They run manually — there are no cron jobs and nothing else to install.
Each script is self-contained and does not use the older scripts in `scripts/`.
Run them from anywhere; every script `cd`s to the repository root itself and
talks to the running `postgres` container through `docker compose`.

| Script | Frequency | Type | Output | Retention |
|---|---|---|---|---|
| `yearly_backup.sh` | Once a year | Full (whole cluster) | `backups/yearly/year_<year>.tar.gz` | Never deleted |
| `wal_backup.sh` | Any time | WAL tracking | Report on stdout | Archive never pruned |
| `weekly_backup.sh` | Once a week | Full (whole cluster) | `backups/weekly/week_<date>.tar.gz` | Newest 4 |
| `daily_backup.sh` | Once a day | Differential | `backups/daily/diff_<date>.tar` | Newest 7 |

## What the scripts do

- **Yearly full backup.** `pg_basebackup` streams a compressed tar of the entire
  cluster to `backups/yearly/`. It is the long-term archive: no script ever
  deletes it. It also writes a sidecar file (`year_<year>.startwal`) holding the
  first WAL segment at backup time, which is the point the WAL tracking starts from.

- **WAL tracking.** The cluster already archives every completed WAL segment
  continuously (`archive_command`, with `archive_timeout=300` forcing a segment
  at least every 5 minutes). `wal_backup.sh` forces the current segment to be
  archived so everything up to now is on disk, then reports how many archived
  segments cover the period since the yearly backup. Those segments are never
  removed, so the yearly archive stays recoverable up to the present.

- **Weekly full backup.** The same full backup as the yearly one, kept in
  `backups/weekly/`. Only the newest 4 are kept, each with its own `.startwal`
  sidecar.

- **Daily differential.** PostgreSQL 16 has no incremental base backups, so the
  differential is built from the WAL archive: `daily_backup.sh` bundles every
  archived WAL segment newer than the first segment of the newest full backup
  (weekly or yearly) into `backups/daily/`. Each bundle is cumulative — it
  covers everything since the last full backup, not just the last day. Only the
  newest 7 bundles are kept.

## Run order

```bash
bash scripts/backup/yearly_backup.sh   # first, once a year
bash scripts/backup/wal_backup.sh      # whenever, to keep track of changes
bash scripts/backup/weekly_backup.sh   # once a week
bash scripts/backup/daily_backup.sh    # once a day
```

`wal_backup.sh` and `daily_backup.sh` need a yearly (or weekly) backup to exist
first and say so if it does not. The database container must be running.

## Restoring

- **Full backup.** `backups/yearly/*.tar.gz` and `backups/weekly/*.tar.gz` are
  plain tarballs of a PostgreSQL data directory. Stop the server, empty its data
  directory, unpack the tarball into it, and start the server; the tarball
  contains the WAL needed to make the cluster consistent.
- **To a specific day.** Restore the newest full backup as above, then replay
  the WAL from the matching daily bundle: the bundle holds the encrypted
  segment files as archived by the cluster (`<segment>.gpg`), which are decrypted
  with the backup passphrase.
- The archived segments live in `backups/wal/<cluster system identifier>/` and
  are only readable by the database user inside the container, which is why
  `wal_backup.sh` and `daily_backup.sh` list and bundle them through the container.

## Notes

- These scripts produce plain `tar.gz` files, not GnuPG-encrypted ones; only the
  archived WAL they bundle is encrypted (by the cluster's `archive_command`).
- They never prune the WAL archive, because the yearly backup depends on it.
- [`scripts/restore.sh`](../restore.sh) is independent: it restores a logical
  dump into a database and is used by the restore drill in the test suite.
