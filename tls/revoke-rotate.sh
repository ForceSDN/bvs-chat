#!/usr/bin/env bash
# Демонстрация отзыва старого сертификата (CRL) и бесшовной замены на новый (Этап 7.3).
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$DIR/.." && pwd)"
cd "$DIR"

cp server.crt server.old.crt
OLD_SERIAL="$(openssl x509 -in server.old.crt -noout -serial)"
echo "1. Текущий сертификат: $OLD_SERIAL"

# Отзываем текущий сертификат и обновляем CRL
openssl ca -batch -config openssl-ca.cnf -revoke server.old.crt 2>/dev/null
openssl ca -batch -config openssl-ca.cnf -gencrl -out ca.crl 2>/dev/null
echo "2. Сертификат отозван, проверка по CRL:"
openssl verify -crl_check -CAfile ca.crt -CRLfile ca.crl server.old.crt 2>&1 || true

# Выпускаем новый ключ и сертификат
openssl req -newkey rsa:2048 -nodes -keyout server.key -out server.csr -subj "/CN=localhost" 2>/dev/null
openssl ca -batch -config openssl-ca.cnf -extensions server_ext -in server.csr -out server.crt 2>/dev/null
chmod 644 server.crt server.key
NEW_SERIAL="$(openssl x509 -in server.crt -noout -serial)"
echo "3. Выпущен новый сертификат: $NEW_SERIAL"
openssl verify -crl_check -CAfile ca.crt -CRLfile ca.crl server.crt

# Перечитываем конфигурацию Nginx в WAF без остановки контейнера
if docker ps --format '{{.Names}}' | grep -q 'bvs-chat-waf'; then
  (cd "$ROOT" && docker compose exec -T waf nginx -s reload)
  echo "4. WAF перечитал новый сертификат без простоя."
fi
