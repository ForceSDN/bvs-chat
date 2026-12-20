#!/usr/bin/env bash
# Демо Этапа 5.3: резервное копирование (pg_dump) и восстановление СУБД в проверочную базу.
set -euo pipefail

mkdir -p backups
DUMP="backups/chat.sql"

# Определяем активный primary (работает даже после failover на standby)
DB_SVC="postgres-primary"
if ! docker compose exec -T postgres-primary pg_isready -U chat >/dev/null 2>&1; then
  DB_SVC="postgres-standby"
fi

echo "=== 1. Делаем резервную копию базы chat из $DB_SVC -> $DUMP ==="
docker compose exec -T "$DB_SVC" pg_dump -U chat -d chat > "$DUMP"
ls -lh "$DUMP"

echo ""
echo "=== 2. Создаём чистую базу chat_restore и восстанавливаем дамп ==="
docker compose exec -T "$DB_SVC" psql -U chat -d postgres -c "DROP DATABASE IF EXISTS chat_restore;"
docker compose exec -T "$DB_SVC" psql -U chat -d postgres -c "CREATE DATABASE chat_restore;"
docker compose exec -T "$DB_SVC" psql -U chat -d chat_restore < "$DUMP" >/dev/null

echo ""
echo "=== 3. Сравниваем данные в рабочей и восстановленной базах ==="
docker compose exec -T "$DB_SVC" psql -U chat -d chat_restore -c \
  "SELECT 'users' AS tbl, count(*) FROM users UNION ALL SELECT 'messages', count(*) FROM messages;"
docker compose exec -T "$DB_SVC" psql -U chat -d chat_restore -c \
  "SELECT id, role, left(content, 50) AS content FROM messages ORDER BY id LIMIT 5;"
