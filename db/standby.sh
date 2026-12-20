#!/bin/bash
# Точка входа postgres-standby. Если папка данных пустая,
# снимает полную копию с postgres-primary и запускается как реплика.
set -euo pipefail

if [ ! -s "$PGDATA/PG_VERSION" ]; then
  until pg_isready -h postgres-primary -U chat; do sleep 2; done
  pg_basebackup -d "host=postgres-primary user=replicator password=replpass" \
    -D "$PGDATA" -X stream -R
  chown -R postgres:postgres "$PGDATA"
  chmod 700 "$PGDATA"
fi

exec docker-entrypoint.sh postgres
