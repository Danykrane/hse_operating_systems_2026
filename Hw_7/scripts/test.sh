#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
mkdir -p logs
if [ "${1:-}" != '--run' ]; then
    LOG="logs/$(date +%Y%m%d-%H%M%S)-$$.log"
    bash scripts/test.sh --run 2>&1 | tee "$LOG"
    exit "${PIPESTATUS[0]}"
fi
paused=0
finish() {
    local code=$?
    trap - EXIT
    if [ "$paused" = 1 ]; then
        mysql_on replica -e 'START REPLICA' || true
    fi
    if [ "$code" != 0 ]; then
        echo 'RESULT=FAIL'
    fi
    echo "EXIT_CODE=$code"
    exit "$code"
}
trap finish EXIT
echo "Homework 7.1 — $(date '+%Y-%m-%d %H:%M:%S %Z')"
docker version
docker compose version
bash scripts/setup.sh
docker compose ps
for service in source replica; do
    echo "SERVER=$service"
    mysql_on "$service" -e 'SELECT VERSION(), @@server_id, @@server_uuid, @@gtid_mode, @@enforce_gtid_consistency, @@read_only, @@super_read_only'
    assert_equal "$(mysql_on "$service" -e 'SELECT @@gtid_mode')" ON
    assert_equal "$(mysql_on "$service" -e 'SELECT @@enforce_gtid_consistency')" ON
done
assert_equal "$(mysql_on source -e 'SELECT @@server_id')" 1
assert_equal "$(mysql_on replica -e 'SELECT @@server_id')" 2
assert_equal "$(mysql_on replica -e 'SELECT @@super_read_only')" 1

id=$(mysql_on source -e "INSERT INTO hw71.messages(message) VALUES ('Hello from source'); SELECT LAST_INSERT_ID()")
wait_for_sync
assert_equal "$(mysql_on replica -e "SELECT message FROM hw71.messages WHERE id=$id")" 'Hello from source'
echo 'CHECK insert=PASS'

mysql_on source -e "UPDATE hw71.messages SET message='Updated on source' WHERE id=$id"
wait_for_sync
assert_equal "$(mysql_on replica -e "SELECT message FROM hw71.messages WHERE id=$id")" 'Updated on source'
echo 'CHECK update=PASS'

mysql_on source -e "DELETE FROM hw71.messages WHERE id=$id"
wait_for_sync
assert_equal "$(mysql_on replica -e "SELECT COUNT(*) FROM hw71.messages WHERE id=$id")" 0
echo 'CHECK delete=PASS'

if error=$(mysql_on replica -e "INSERT INTO hw71.messages(message) VALUES ('Must be rejected')" 2>&1); then
    echo 'ERROR: direct write to replica unexpectedly succeeded.' >&2
    exit 1
fi
printf '%s\n' "$error"
printf '%s\n' "$error" | grep -q 'ERROR 1290'
echo 'CHECK replica_write_protection=PASS'

paused=1
mysql_on replica -e 'STOP REPLICA'
id=$(mysql_on source -e "INSERT INTO hw71.messages(message) VALUES ('Written while replication was stopped'); SELECT LAST_INSERT_ID()")
assert_equal "$(mysql_on replica -e "SELECT COUNT(*) FROM hw71.messages WHERE id=$id")" 0
echo 'CHECK paused_replica_has_no_new_row=PASS'
mysql_on replica -e 'START REPLICA'
paused=0
wait_for_sync
assert_equal "$(mysql_on replica -e "SELECT message FROM hw71.messages WHERE id=$id")" 'Written while replication was stopped'
echo 'CHECK gtid_catch_up=PASS'

docker compose restart replica
docker compose up -d --wait --wait-timeout 180
id=$(mysql_on source -e "INSERT INTO hw71.messages(message) VALUES ('Replication works after restart'); SELECT LAST_INSERT_ID()")
wait_for_sync
assert_equal "$(mysql_on replica -e "SELECT message FROM hw71.messages WHERE id=$id")" 'Replication works after restart'
assert_equal "$(mysql_on replica -e 'SELECT @@super_read_only')" 1
echo 'CHECK replica_restart=PASS'

assert_equal "$(mysql_on replica -e 'SELECT id, message FROM hw71.messages ORDER BY id')" \
    "$(mysql_on source -e 'SELECT id, message FROM hw71.messages ORDER BY id')"
echo 'CHECK all_rows_equal=PASS'
check_status
echo 'DATA ON SOURCE:'
mysql_on source --table --column-names -e 'SELECT * FROM hw71.messages ORDER BY id; SELECT @@GLOBAL.gtid_executed'
echo 'DATA ON REPLICA:'
mysql_on replica --table --column-names -e 'SELECT * FROM hw71.messages ORDER BY id; SELECT @@GLOBAL.gtid_executed'
echo 'RESULT=PASS'
