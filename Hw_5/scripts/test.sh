#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p logs shared
if [ "${1:-}" != "--run" ]; then
    LOG="logs/$(date +%Y%m%d-%H%M%S)-$$.log"
    bash scripts/test.sh --run 2>&1 | tee "$LOG"
    exit "${PIPESTATUS[0]}"
fi
trap 'code=$?; echo "EXIT_CODE=$code"' EXIT
echo "Homework 5.1 — $(date '+%Y-%m-%d %H:%M:%S %Z')"
docker version
docker compose version
docker compose config --quiet
docker compose up -d --build --wait --wait-timeout 120
docker compose ps
docker compose exec -T nginx nginx -t
URL="http://127.0.0.1:${PORT:-8080}"
HEADERS=$(mktemp)
trap 'code=$?; rm -f "$HEADERS"; echo "EXIT_CODE=$code"' EXIT
BODY=$(curl --fail --silent --show-error --max-time 10 -D "$HEADERS" "$URL/")
cat "$HEADERS"
printf '%s\n' "$BODY"
test "$BODY" = 'Hello World!'
grep -qi '^Server: nginx' "$HEADERS"
grep -qi '^X-App: hw51-python' "$HEADERS"
echo 'CHECK nginx_to_app=PASS'
test "$(curl -fsS --max-time 10 "$URL/health")" = 'OK'
test "$(curl -sS --max-time 10 -o /dev/null -w '%{http_code}' "$URL/missing")" = '404'
echo 'CHECK health_and_404=PASS'
docker compose --profile extra run --rm volume-demo
test "$(cat shared/hello.txt)" = 'Hello from a container!'
echo 'CHECK container_file_on_host=PASS'
# Контейнер volume-demo уже удален флагом --rm, но файл остался.
cat shared/hello.txt
echo 'CHECK file_survives_container_removal=PASS'
docker compose logs --no-color --tail 15 app nginx
echo 'RESULT=PASS'
echo "Open: $URL"
