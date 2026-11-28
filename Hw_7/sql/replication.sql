-- setup.sh stops an existing channel before applying these settings.
CHANGE REPLICATION SOURCE TO
    SOURCE_HOST = 'source',
    SOURCE_PORT = 3306,
    SOURCE_USER = 'repl',
    SOURCE_PASSWORD = 'hw71_repl_demo',
    SOURCE_AUTO_POSITION = 1,
    SOURCE_SSL = 1,
    SOURCE_CONNECT_RETRY = 2;
START REPLICA;
