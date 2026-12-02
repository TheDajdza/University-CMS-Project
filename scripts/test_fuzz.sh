#!/usr/bin/env bash
# Grammar-based fuzzing of the website and the database with Fandango.
#
#   python -m pip install fandango-fuzzer        (once; Python 3.10 or newer)
#   bash scripts/test_fuzz.sh                    10 selected rules, about 2 minutes
#   (PYTHON=/path/to/python chooses the Python; on Windows use Git Bash, not WSL)
#
# Starts a disposable copy of the stack (project cms-fuzz, its own volume, port 18080),
# fuzzes it and removes it. The demo database and the backups folder are not touched.
export COMPOSE_PROJECT_NAME=cms-fuzz COMPOSE_PATH_SEPARATOR=, COMPOSE_FILE=docker-compose.yml,fuzz/compose.yml
source "$(dirname "$0")/lib.sh"
require_secrets

PYTHON=${PYTHON:-python}
if ! command -v "$PYTHON" >/dev/null; then
  echo "No '$PYTHON' command in this shell. In PowerShell, 'bash' opens WSL; run instead:" >&2
  echo '  & "C:\Program Files\Git\bin\bash.exe" scripts/test_fuzz.sh' >&2
  exit 1
fi
"$PYTHON" -c 'import fandango' 2>/dev/null || { echo "Fandango is missing for $(command -v "$PYTHON"): $PYTHON -m pip install fandango-fuzzer" >&2; exit 1; }

if [ -n "$(docker ps -q --filter label=com.docker.compose.project=cms-fuzz)" ]; then
  echo 'A fuzzing run is already in progress. If it was killed, remove it: docker compose -p cms-fuzz down -v' >&2
  exit 1
fi

cleanup() { compose down -v --remove-orphans >/dev/null 2>&1 || true; }
trap cleanup EXIT
cleanup
echo 'Starting the disposable copy (project cms-fuzz, port 18080) ...'
if ! out=$(compose up -d --build --quiet-pull 2>&1); then
  echo "$out" >&2
  exit 1
fi
wait_ready
for _ in $(seq 1 30); do
  curl -s -o /dev/null http://127.0.0.1:18080/login && break
  sleep 1
done

PYTHONUTF8=1 PYTHONHASHSEED=0 "$PYTHON" fuzz/fuzz.py
