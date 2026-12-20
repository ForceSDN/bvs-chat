#!/bin/bash
# Единый скрипт запуска узла RabbitMQ:
# rabbitmq-1 поднимается первым; rabbitmq-2 и rabbitmq-3 автоматически присоединяются к кластеру.
set -euo pipefail

# Записываем общий Erlang cookie с правами пользователя rabbitmq до старта узла
printf '%s' "${RABBITMQ_ERLANG_COOKIE:-bvschatcookie}" > /var/lib/rabbitmq/.erlang.cookie
chown rabbitmq:rabbitmq /var/lib/rabbitmq/.erlang.cookie
chmod 400 /var/lib/rabbitmq/.erlang.cookie

if [ "$HOSTNAME" = "rabbitmq-1" ]; then
  exec docker-entrypoint.sh rabbitmq-server
fi

# Запускаем узел в фоне, ждём rabbitmq-1 и входим в кластер
docker-entrypoint.sh rabbitmq-server &
PID=$!

until rabbitmqctl status >/dev/null 2>&1; do sleep 2; done

if ! rabbitmqctl cluster_status 2>/dev/null | grep -q "rabbit@rabbitmq-1"; then
  until rabbitmqctl -n rabbit@rabbitmq-1 ping >/dev/null 2>&1; do sleep 2; done
  rabbitmqctl stop_app
  rabbitmqctl reset
  rabbitmqctl join_cluster rabbit@rabbitmq-1
  rabbitmqctl start_app
fi

wait "$PID"
