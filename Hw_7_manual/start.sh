#!/usr/bin/env bash
set -e
cd "$(dirname "$0")"
docker compose down -v
docker compose up -d --wait
docker compose ps
for s in source replica; do
    echo "== $s"
    docker compose exec -T $s mysql -uroot -proot -e \
        "SELECT @@server_id, @@gtid_mode, @@enforce_gtid_consistency, @@log_bin" 2>/dev/null
done
