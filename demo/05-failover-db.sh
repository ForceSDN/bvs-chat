#!/usr/bin/env bash
# Демо Этапа 5.1: аварийное завершение postgres-primary и переключение на postgres-standby.
set -euo pipefail

echo "=== 1. Статус репликации до сбоя ==="
docker compose exec -T postgres-primary psql -U chat -d chat -c \
  "SELECT application_name, state, sync_state, pg_is_in_recovery() AS primary_in_recovery FROM pg_stat_replication;"
echo -n "postgres-standby in_recovery: "
docker compose exec -T postgres-standby psql -U chat -d chat -tAc "SELECT pg_is_in_recovery();"

echo ""
echo "=== 2. Аварийно убиваем postgres-primary (SIGKILL) ==="
docker compose kill postgres-primary

echo ""
echo "=== 3. Повышаем postgres-standby до нового primary (pg_ctl promote) ==="
docker compose exec -T -u postgres postgres-standby pg_ctl -D /var/lib/postgresql/data promote
for _ in $(seq 1 15); do
  if [ "$(docker compose exec -T postgres-standby psql -U chat -d chat -tAc 'SELECT pg_is_in_recovery();')" = "f" ]; then
    break
  fi
  sleep 1
done
echo -n "postgres-standby in_recovery после promote: "
docker compose exec -T postgres-standby psql -U chat -d chat -tAc "SELECT pg_is_in_recovery();"

echo ""
echo "=== 4. Проверяем, что chat-api автоматически пишет в новый primary (target_session_attrs=read-write) ==="
docker compose exec -T chat-api-1 python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8000/api/health', timeout=5).read().decode())"

echo ""
echo "=== 5. Возвращаем postgres-primary (для повторных тестов) ==="
docker compose start postgres-primary >/dev/null
echo "Готово! Для чистого сброса репликации выполните: docker compose down -v && docker compose up -d"
