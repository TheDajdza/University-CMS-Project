#!/usr/bin/env bash
# Shared helpers for the backup, restore and test scripts. Source it; do not run it.
set -euo pipefail

# Git Bash on Windows would otherwise rewrite container paths such as /backups.
export MSYS_NO_PATHCONV=1

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
cd "$ROOT"

DB_NAME=${DB_NAME:-university_cms}
SERVICE=postgres
CA_IN_CONTAINER=/var/lib/postgresql/tls/ca.crt
BACKUP_PASSPHRASE_FILE=${BACKUP_PASSPHRASE_FILE:-secrets/backup_passphrase}

if docker compose version >/dev/null 2>&1; then
  compose() { docker compose "$@"; }
elif command -v docker-compose >/dev/null 2>&1; then
  compose() { docker-compose "$@"; }
else
  echo 'Docker Compose is required' >&2
  exit 1
fi

stamp() { date -u +%Y%m%dT%H%M%SZ; }

# Absolute host path in a form the Docker CLI accepts (C:/... under Git Bash).
host_path() {
  local p=$1 d b
  d=$(cd "$(dirname "$p")" && { pwd -W 2>/dev/null || pwd; })
  b=$(basename "$p")
  printf '%s/%s\n' "$d" "$b"
}

# Run a command inside the database container as the superuser over the Unix socket.
# The password comes from the Docker secret, so it never appears on the host.
su_exec() {
  compose exec -T "$SERVICE" sh -c 'PGPASSWORD="$(cat /run/secrets/postgres_password)"; export PGPASSWORD; exec "$@"' sh "$@"
}

# psql as the superuser (socket). Extra arguments are passed to psql.
psql_su() {
  su_exec psql -X -v ON_ERROR_STOP=1 -U postgres "$@"
}

# psql as an application login over TCP with TLS and full certificate verification.
#   psql_tls <user> <password> [database] [sslmode]
psql_tls() {
  local user=$1 pass=$2 db=${3:-$DB_NAME} mode=${4:-verify-full}
  compose exec -T -e PGPASSWORD="$pass" "$SERVICE" psql -X -v ON_ERROR_STOP=1 \
    "host=localhost port=5432 dbname=$db user=$user sslmode=$mode sslrootcert=$CA_IN_CONTAINER"
}

gpg_encrypt() {  # stdin -> $1
  gpg --batch --yes --quiet --no-symkey-cache --pinentry-mode loopback \
      --passphrase-file "$BACKUP_PASSPHRASE_FILE" \
      --symmetric --cipher-algo AES256 --compress-algo none -o "$1"
}

gpg_decrypt() {  # $1 -> stdout
  gpg --batch --quiet --no-symkey-cache --pinentry-mode loopback \
      --passphrase-file "$BACKUP_PASSPHRASE_FILE" --decrypt "$1"
}

# WAL archive folder of the running cluster (docker/archive_wal.sh keys it by the
# database system identifier). Prints the path relative to the repository root.
wal_dir() {
  local sysid
  sysid=$(psql_su -d postgres -Atc "SELECT system_identifier FROM pg_control_system()" | tr -d '\r')
  printf 'backups/wal/%s\n' "$sysid"
}

require_secrets() {
  local f
  for f in secrets/postgres_password secrets/backup_passphrase tls/server.crt; do
    [[ -s $f ]] || { echo "Missing $f - run scripts/setup_secrets.sh" >&2; exit 1; }
  done
}

wait_ready() {
  local i
  for i in $(seq 1 60); do
    if [[ $(docker inspect -f '{{.State.Health.Status}}' "$(compose ps -q "$SERVICE")" 2>/dev/null) == healthy ]]; then
      return 0
    fi
    sleep 2
  done
  echo 'Database did not become healthy' >&2
  return 1
}

# ---------------------------------------------------------------------------
# Test helpers: each check prints the command output and a PASS/FAIL line.
# ---------------------------------------------------------------------------
PASS_COUNT=0
FAIL_COUNT=0
FAILED_TESTS=()

_record() {
  if [[ $1 == pass ]]; then
    PASS_COUNT=$((PASS_COUNT + 1)); echo "PASS: $2"
  else
    FAIL_COUNT=$((FAIL_COUNT + 1)); FAILED_TESTS+=("$2"); echo "FAIL: $2"
  fi
  echo
}

# check <name> <expect: ok|denied> <regex> <command...>
# ok     : command must succeed and its output must match <regex>
# denied : command must fail and its output must match <regex> (the error message)
check() {
  local name=$1 expect=$2 regex=$3 out status
  shift 3
  echo "== $name =="
  set +e
  out=$("$@" 2>&1)
  status=$?
  set -e
  printf '%s\n' "$out"
  if [[ $expect == ok && $status -eq 0 ]] && grep -Eq -- "$regex" <<<"$out"; then
    _record pass "$name"
  elif [[ $expect == denied && $status -ne 0 ]] && grep -Eq -- "$regex" <<<"$out"; then
    _record pass "$name (denied as expected)"
  else
    _record fail "$name (exit $status, expected $expect matching /$regex/)"
  fi
}

# sql_as <user> <password> <sql>  - helper for check
sql_as() { printf '%s\n' "$3" | psql_tls "$1" "$2"; }
# sql_as_db <user> <password> <database> <sql>
sql_as_db() { printf '%s\n' "$4" | psql_tls "$1" "$2" "$3"; }
# sql_su <sql> [database]
sql_su() { printf '%s\n' "$1" | psql_su -d "${2:-$DB_NAME}"; }

summary() {
  echo "== Summary: $PASS_COUNT passed, $FAIL_COUNT failed =="
  local t
  for t in "${FAILED_TESTS[@]+"${FAILED_TESTS[@]}"}"; do echo "  failed: $t"; done
  [[ $FAIL_COUNT -eq 0 ]]
}
