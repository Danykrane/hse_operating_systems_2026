#!/usr/bin/env bash
set -euo pipefail
source "$(dirname "$0")/common.sh"
docker compose config --quiet
docker compose up -d --wait --wait-timeout 300
# Do this after first-time initialization so Docker can create its local users.
# SET PERSIST retains the setting in the replica's data volume across restarts.
mysql_on replica -e 'SET PERSIST super_read_only = ON'
if [ -n "$(mysql_on replica -e 'SHOW REPLICA STATUS')" ]; then
    mysql_on replica -e 'STOP REPLICA'
fi
mysql_on replica < sql/replication.sql
mysql_on source < sql/demo.sql
wait_for_sync
check_status
echo 'SETUP=PASS'
