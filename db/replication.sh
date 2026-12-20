#!/bin/bash
# Выполняется один раз на postgres-primary: разрешает потоковую репликацию.
set -euo pipefail

cat >> "$PGDATA/pg_hba.conf" <<'EOF'
host replication replicator all scram-sha-256
host all all all scram-sha-256
EOF

cat >> "$PGDATA/postgresql.conf" <<'EOF'
listen_addresses = '*'
wal_level = replica
max_wal_senders = 10
wal_keep_size = 64MB
hot_standby = on
EOF

psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" \
  -c "CREATE ROLE replicator WITH REPLICATION LOGIN PASSWORD 'replpass';"
