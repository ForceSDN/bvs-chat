#!/usr/bin/env bash
# Единый скрипт проверки этапов 2, 3, 6, 7, 8, 9, 10 (удобно показывать на защите).
# Использование: ./demo/verify-stages.sh [stage]  (например: 3 | 6 | 7 | 8 | 9 | 10 | all)
set -euo pipefail

STAGE="${1:-all}"
ADMIN_PASS="${ADMIN_PASSWORD:-123}"
NET="bvs-chat_dmz"

# Хелпер: запрос к WAF из отдельного IP в dmz-сети (чтобы тесты не мешали друг другу лимитом 10r/m)
waf_curl() {
  local ip="$1"; shift
  docker run --rm --network "$NET" --ip "$ip" curlimages/curl:latest -sk "$@"
}

run_stage2_3() {
  echo "================ ЭТАП 2–3: HELLO, CRUD (PG), REDIS, RABBITMQ ================"
  echo -n "GET /api/hello -> "
  waf_curl 10.10.0.21 https://10.10.0.10:8443/api/hello; echo ""

  TOKEN="$(waf_curl 10.10.0.21 -X POST https://10.10.0.10:8443/api/login \
    -H 'Content-Type: application/json' \
    -d "{\"username\":\"admin\",\"password\":\"$ADMIN_PASS\"}" | jq -r .token)"

  echo -n "POST /api/messages (INSERT + RabbitMQ publish) -> "
  CREATED="$(waf_curl 10.10.0.21 -X POST https://10.10.0.10:8443/api/messages \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d '{"content":"Привет, проверка CRUD, кеша и очереди!"}')"
  echo "$CREATED"
  MSG_ID="$(echo "$CREATED" | jq -r .id)"

  sleep 3
  echo -n "GET /api/messages #1 (Redis MISS -> DB SELECT) -> "
  waf_curl 10.10.0.21 https://10.10.0.10:8443/api/messages -H "Authorization: Bearer $TOKEN" \
    | jq '{cache, count: (.messages | length), roles: [.messages[].role]}'
  echo -n "GET /api/messages #2 (Redis HIT) -> "
  waf_curl 10.10.0.21 https://10.10.0.10:8443/api/messages -H "Authorization: Bearer $TOKEN" \
    | jq '{cache, count: (.messages | length)}'

  echo -n "PATCH /api/messages/$MSG_ID (UPDATE) -> "
  waf_curl 10.10.0.21 -X PATCH "https://10.10.0.10:8443/api/messages/$MSG_ID" \
    -H "Authorization: Bearer $TOKEN" -H 'Content-Type: application/json' \
    -d '{"content":"Сообщение обновлено (UPDATE)"}'; echo ""

  echo -n "DELETE /api/messages/$MSG_ID (DELETE, HTTP code) -> "
  waf_curl 10.10.0.21 -o /dev/null -w "%{http_code}\n" -X DELETE \
    "https://10.10.0.10:8443/api/messages/$MSG_ID" -H "Authorization: Bearer $TOKEN"
}

run_stage6() {
  echo "================ ЭТАП 6: БАЛАНСИРОВКА HAPROXY + НАГРУЗКА K6 ================"
  echo "6 запросов через HAProxy (roundrobin по 3 репликам chat-api):"
  for i in 1 2 3 4 5 6; do
    docker compose exec -T haproxy sh -c 'wget -qS -O- http://127.0.0.1:80/api/hello 2>&1 | grep -iE "X-Served-By|hello-world"' | tr '\n' ' '
    echo ""
  done
  echo ""
  echo "Запуск нагрузочного теста k6 (15 VU, 15s):"
  docker compose --profile loadtest run --rm k6
}

run_stage7() {
  echo "================ ЭТАП 7: RBAC + IP ACL + TLS ================"
  echo "--- 7.1 RBAC: admin создаёт reader и user, проверяем права ---"
  ADMIN_TOK="$(waf_curl 10.10.0.77 -X POST https://10.10.0.10:8443/api/login \
    -H 'Content-Type: application/json' \
    -d "{\"username\":\"admin\",\"password\":\"$ADMIN_PASS\"}" | jq -r .token)"

  waf_curl 10.10.0.77 -X POST https://10.10.0.10:8443/api/admin/users \
    -H "Authorization: Bearer $ADMIN_TOK" -H 'Content-Type: application/json' \
    -d '{"username":"demo_reader","password":"123","role":"reader"}' >/dev/null || true

  READER_TOK="$(waf_curl 10.10.0.22 -X POST https://10.10.0.10:8443/api/login \
    -H 'Content-Type: application/json' \
    -d '{"username":"demo_reader","password":"123"}' | jq -r .token)"

  echo -n "reader GET /api/messages (разрешено messages.read): HTTP "
  waf_curl 10.10.0.22 -o /dev/null -w "%{http_code}\n" https://10.10.0.10:8443/api/messages -H "Authorization: Bearer $READER_TOK"
  echo -n "reader POST /api/messages (запрещено, нет messages.write): HTTP "
  waf_curl 10.10.0.22 -o /dev/null -w "%{http_code}\n" -X POST https://10.10.0.10:8443/api/messages \
    -H "Authorization: Bearer $READER_TOK" -H 'Content-Type: application/json' -d '{"content":"test"}'
  echo -n "admin GET /api/admin/users с разрешённого IP 10.10.0.77: HTTP "
  waf_curl 10.10.0.77 -o /dev/null -w "%{http_code}\n" https://10.10.0.10:8443/api/admin/users -H "Authorization: Bearer $ADMIN_TOK"

  echo ""
  echo "--- 7.2 IP ACL: чёрный список и белый список /api/admin/ ---"
  echo -n "Запрос с запрещённого IP 10.10.0.66 (blocklist.conf): HTTP "
  waf_curl 10.10.0.66 -o /dev/null -w "%{http_code}\n" https://10.10.0.10:8443/api/hello
  echo -n "Запрос к /api/admin/users с неадминского IP 10.10.0.88 (admin-allow.conf): HTTP "
  waf_curl 10.10.0.88 -o /dev/null -w "%{http_code}\n" https://10.10.0.10:8443/api/admin/users -H "Authorization: Bearer $ADMIN_TOK"
  echo -n "Запрос к /api/hello с обычного IP 10.10.0.88: HTTP "
  waf_curl 10.10.0.88 -o /dev/null -w "%{http_code}\n" https://10.10.0.10:8443/api/hello

  echo ""
  echo "--- 7.3 TLS: редирект HTTP -> HTTPS + TLS 1.3 + HSTS ---"
  curl -sI http://localhost:8080/ | grep -iE "HTTP/|Location:"
  curl -skI https://localhost:8443/api/hello | grep -iE "HTTP/|Strict-Transport-Security"
  openssl s_client -connect localhost:8443 -servername localhost </dev/null 2>/dev/null \
    | grep -E "subject=|issuer=|Protocol|Cipher" | head -n 4
}

run_stage8() {
  echo "================ ЭТАП 8: WAF (RATE LIMIT 10/МИН + ПРАВИЛА MODSECURITY) ================"
  echo "--- 8.1 Лимит 10 запросов в минуту с одного IP (10.10.0.31) ---"
  for i in $(seq 1 12); do
    code="$(waf_curl 10.10.0.31 -o /dev/null -w "%{http_code}" https://10.10.0.10:8443/api/hello)"
    printf "req #%02d -> HTTP %s\n" "$i" "$code"
  done

  echo ""
  echo "--- 8.2 Практические правила WAF (ModSecurity OWASP CRS + bvs-rules.conf) ---"
  echo -n "SQL-инъекция (?q=' OR 1=1--): HTTP "
  waf_curl 10.10.0.32 -o /dev/null -w "%{http_code}\n" -G --data-urlencode "q=' OR 1=1--" https://10.10.0.10:8443/api/hello
  echo -n "XSS (<script>alert(1)</script>): HTTP "
  waf_curl 10.10.0.32 -o /dev/null -w "%{http_code}\n" -G --data-urlencode "q=<script>alert(1)</script>" https://10.10.0.10:8443/api/hello
  echo -n "Сканер уязвимостей (User-Agent: sqlmap/1.7): HTTP "
  waf_curl 10.10.0.32 -o /dev/null -w "%{http_code}\n" -A "sqlmap/1.7" https://10.10.0.10:8443/api/hello
  echo -n "Доступ к служебному файлу (/.env): HTTP "
  waf_curl 10.10.0.32 -o /dev/null -w "%{http_code}\n" https://10.10.0.10:8443/.env
}

run_stage9() {
  echo "================ ЭТАП 9: PROMETHEUS + GRAFANA ================"
  echo "Активные таргеты Prometheus (все встроенные + приложение):"
  curl -sf "http://127.0.0.1:${PROMETHEUS_PORT:-9099}/api/v1/targets" \
    | jq -r '.data.activeTargets[] | "\(.labels.job)\t\(.labels.instance)\t\(.health)"' | column -t
  echo ""
  echo "Собственные метрики приложения chat-api:"
  curl -sf "http://127.0.0.1:${PROMETHEUS_PORT:-9099}/api/v1/query?query=chat_http_requests_total" \
    | jq -r '.data.result[:6][] | "\(.metric.instance) \(.metric.method) \(.metric.route) [\(.metric.status)] = \(.value[1])"'
}

run_stage10() {
  echo "================ ЭТАП 10: МОНИТОРИНГ ИБ (ELK + ALERT / WARNING) ================"
  # Генерируем 1 неверный вход (WARNING) для проверки свежего события в ELK
  waf_curl 10.10.0.35 -o /dev/null -X POST https://10.10.0.10:8443/api/login \
    -H 'Content-Type: application/json' -d '{"username":"admin","password":"wrongpass"}'
  sleep 4
  echo "Логи в Elasticsearch по сервисам (bvs-logs-*):"
  curl -sf "http://127.0.0.1:${ES_PORT:-9209}/bvs-logs-*/_search?size=0" -H 'Content-Type: application/json' \
    -d '{"aggs":{"services":{"terms":{"field":"service.keyword","size":30}}}}' \
    | jq -r '.aggregations.services.buckets[] | "\(.key)\t\(.doc_count)"' | column -t
  echo ""
  echo "Уведомления ИБ и сбои (bvs-alerts-*):"
  curl -sf "http://127.0.0.1:${ES_PORT:-9209}/bvs-alerts-*/_search?size=0" -H 'Content-Type: application/json' \
    -d '{"aggs":{"levels":{"terms":{"field":"event_level.keyword"}}}}' \
    | jq -r '.aggregations.levels.buckets[] | "\(.key)\t\(.doc_count)"' | column -t
}

case "$STAGE" in
  2|3) run_stage2_3 ;;
  6)   run_stage6 ;;
  7)   run_stage7 ;;
  8)   run_stage8 ;;
  9)   run_stage9 ;;
  10)  run_stage10 ;;
  all)
    run_stage2_3
    run_stage6
    run_stage7
    run_stage8
    run_stage9
    run_stage10
    ;;
  *) echo "Использование: $0 [2|3|6|7|8|9|10|all]"; exit 1 ;;
esac
