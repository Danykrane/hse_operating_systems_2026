#!/usr/bin/env bash
# Source this file from the other scripts; SQL uses the local socket as root.
cd "$(dirname "${BASH_SOURCE[0]}")/.."

mysql_on() {
    local service=$1
    shift
    docker compose exec -T "$service" sh -c \
        'export MYSQL_PWD="$MYSQL_ROOT_PASSWORD"; exec mysql -uroot --batch --skip-column-names "$@"' sh "$@"
}

wait_for_sync() {
    local gtid result
    gtid=$(mysql_on source -e 'SELECT @@GLOBAL.gtid_executed')
    result=$(mysql_on replica -e "SELECT WAIT_FOR_EXECUTED_GTID_SET('$gtid', 30)")
    if [ "$result" != 0 ]; then
        echo 'ERROR: replica did not apply the source GTID set within 30 seconds.' >&2
        mysql_on replica --column-names -e 'SHOW REPLICA STATUS\G' >&2
        return 1
    fi
}

check_status() {
    local status
    # Vertical output also loses field labels with --skip-column-names.
    # Restore them for status parsing; scalar SQL results remain headerless.
    status=$(mysql_on replica --column-names -e 'SHOW REPLICA STATUS\G')
    printf '%s\n' "$status"
    for field in 'Replica_IO_Running: Yes' 'Replica_SQL_Running: Yes' \
        'Auto_Position: 1' 'Last_IO_Errno: 0' 'Last_SQL_Errno: 0'; do
        if ! printf '%s\n' "$status" | grep -Eq "^[[:space:]]*$field[[:space:]]*$"; then
            echo "ERROR: missing status: $field" >&2
            return 1
        fi
    done
}

assert_equal() {
    if [ "$1" != "$2" ]; then
        printf 'ERROR: expected <%s>, got <%s>\n' "$2" "$1" >&2
        return 1
    fi
}
