#!/usr/bin/env bash
# Генерирует учебный центр сертификации (CA), серверный сертификат TLS и список отзыва (CRL).
set -euo pipefail

DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"

# Конфигурация CA для выпуска и отзыва сертификатов (CRL)
cat > openssl-ca.cnf <<'EOF'
[ ca ]
default_ca = CA_default

[ CA_default ]
dir               = .
database          = $dir/index.txt
serial            = $dir/serial
crlnumber         = $dir/crlnumber
new_certs_dir     = $dir/newcerts
certificate       = $dir/ca.crt
private_key       = $dir/ca.key
default_md        = sha256
default_days      = 365
default_crl_days  = 30
policy            = policy_any

[ policy_any ]
commonName        = supplied

[ server_ext ]
basicConstraints  = CA:FALSE
keyUsage          = digitalSignature, keyEncipherment
extendedKeyUsage  = serverAuth
subjectAltName    = DNS:localhost,DNS:waf,IP:127.0.0.1,IP:10.10.0.10
EOF

rm -rf newcerts index.txt* serial* crlnumber* ca.key ca.crt ca.crl server.key server.csr server.crt
mkdir -p newcerts
: > index.txt
echo "1000" > serial
echo "1000" > crlnumber

# 1. Корневой CA
openssl req -x509 -newkey rsa:2048 -nodes \
  -keyout ca.key -out ca.crt -days 3650 \
  -subj "/CN=BVS Chat Local CA" 2>/dev/null

# 2. Ключ и запрос серверного сертификата WAF
openssl req -newkey rsa:2048 -nodes \
  -keyout server.key -out server.csr \
  -subj "/CN=localhost" 2>/dev/null

# 3. Подпись серверного сертификата нашим CA
openssl ca -batch -config openssl-ca.cnf -extensions server_ext \
  -in server.csr -out server.crt 2>/dev/null

# 4. Начальный (пустой) список отозванных сертификатов CRL
openssl ca -batch -config openssl-ca.cnf -gencrl -out ca.crl 2>/dev/null

chmod 644 ca.crt ca.crl server.crt server.key
echo "TLS-сертификаты готовы в $DIR (serial: $(openssl x509 -in server.crt -noout -serial))"
