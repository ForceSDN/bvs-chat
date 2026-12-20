#!/usr/bin/env bash
# Демо Этапа 4: сегментация сетей + правила iptables + блокировка и восстановление легитимного трафика.
set -euo pipefail

echo "=== 1. Сегменты Docker-сетей ==="
docker network ls --filter name=bvs-chat --format 'table {{.Name}}\t{{.Driver}}\t{{.Internal}}'

echo ""
echo "=== 2. Активные правила iptables в web, chat-api-1, worker ==="
for svc in web chat-api-1 worker; do
  echo "--- $svc ---"
  docker compose exec -T "$svc" iptables -S
done

echo ""
echo "=== 3. Проверка: разрешённый трафик проходит, запрещённый блокируется ==="
echo -n "chat-api-1 -> postgres-primary:5432 (РАЗРЕШЕНО): "
docker compose exec -T chat-api-1 python3 -c "import socket; s=socket.create_connection(('postgres-primary',5432),2); s.close(); print('OK')"
echo -n "web -> postgres-primary:5432 (ЗАПРЕЩЕНО сетью и iptables): "
docker compose exec -T web sh -c "nc -z -w 2 postgres-primary 5432 2>/dev/null && echo ALLOWED || echo BLOCKED"
echo -n "chat-api-1 -> 1.1.1.1:443 интернет (ЗАПРЕЩЕНО сетью и iptables): "
docker compose exec -T chat-api-1 python3 -c "import socket
try:
    socket.create_connection(('1.1.1.1',443),2); print('ALLOWED')
except Exception as e:
    print('BLOCKED:', type(e).__name__)"

echo ""
echo "=== 4. Запрещаем легитимное правило (chat-api-1 -> postgres:5432) -> ждём ошибку ==="
docker compose exec -T chat-api-1 iptables -I OUTPUT 1 -p tcp --dport 5432 -j REJECT --reject-with tcp-reset
echo -n "health на chat-api-1 при запрете БД: "
docker compose exec -T chat-api-1 python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8000/api/health', timeout=10).read().decode())"

echo ""
echo "=== 5. Снимаем запрет -> работоспособность восстановлена ==="
docker compose exec -T chat-api-1 iptables -D OUTPUT -p tcp --dport 5432 -j REJECT --reject-with tcp-reset
echo -n "health на chat-api-1 после снятия запрета: "
docker compose exec -T chat-api-1 python3 -c "import urllib.request; print(urllib.request.urlopen('http://127.0.0.1:8000/api/health', timeout=10).read().decode())"
