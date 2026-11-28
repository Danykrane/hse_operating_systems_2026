-- This local service account must not be copied to the replica.
SET SESSION sql_log_bin = 0;
CREATE USER 'repl'@'%' IDENTIFIED BY 'hw71_repl_demo' REQUIRE SSL;
GRANT REPLICATION SLAVE ON *.* TO 'repl'@'%';
