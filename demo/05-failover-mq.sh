#!/usr/bin/env bash
# Демо Этапа 5.2: отказоустойчивость кластера RabbitMQ (3 узла, quorum-очередь chat.jobs).
set -euo pipefail

echo "=== 1. Узлы кластера и лидер очереди chat.jobs до сбоя ==="
docker compose exec -T rabbitmq-1 rabbitmqctl list_queues name type leader members online

LEADER="$(docker compose exec -T rabbitmq-1 rabbitmqctl list_queues -q --no-table-headers name leader | awk '$1=="chat.jobs"{print $2}' | sed 's/rabbit@//')"
LEADER="${LEADER:-rabbitmq-1}"
SURVIVOR="rabbitmq-2"
[ "$LEADER" = "rabbitmq-2" ] && SURVIVOR="rabbitmq-3"

echo ""
echo "=== 2. Аварийно убиваем лидера очереди: $LEADER ==="
docker compose kill "$LEADER"
sleep 4

echo ""
echo "=== 3. Новый лидер выбран на оставшихся 2 узлах из 3 (кворум сохраняется) ==="
docker compose exec -T "$SURVIVOR" rabbitmqctl list_queues name type leader members online

echo ""
echo "=== 4. Возвращаем узел $LEADER в кластер ==="
docker compose start "$LEADER" >/dev/null
sleep 6
docker compose exec -T "$SURVIVOR" rabbitmqctl list_queues name type leader members online
