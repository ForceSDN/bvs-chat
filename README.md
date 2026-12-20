# BVS Chat — защищённый микросервисный веб-чат

Учебный проект по курсу **«Безопасность вычислительных систем» (НИУ ВШЭ)**, реализующий все 10 этапов итоговой защиты в максимально простой и прозрачной структуре.

![Архитектура BVS Chat](docs/architecture.png)

## 1. Быстрый старт (2 команды)

```bash
cp .env.example .env          # при желании добавьте OPENROUTER_API_KEY (без него работает демо-режим)
./tls/gen-certs.sh            # выпуск локального ЦС, TLS-сертификата и CRL
docker compose up -d --build  # сборка и запуск всех 23 сервисов
```

### Веб-интерфейсы после запуска
| Сервис | Адрес | Вход |
|---|---|---|
| **Веб-чат (через WAF + TLS)** | `https://localhost:8443` | `admin` / `123`, `user` / `123`, `reader` / `123` |
| **HAProxy Stats** | `http://127.0.0.1:8404` | без пароля |
| **Grafana (дашборд BVS Chat)** | `http://127.0.0.1:3000` | `admin` / `123` |
| **Prometheus (таргеты и алерты)** | `http://127.0.0.1:9099` | без пароля |
| **Kibana (ELK: логи и алерты ИБ)** | `http://127.0.0.1:5601` | без пароля |
| **RabbitMQ Management** | `http://127.0.0.1:15672` | `chat` / `rabbitpass` |

---

## 2. Структура проекта (всё максимально просто)

```text
bvs-chat/
├── docker-compose.yml            # Весь стенд в одном файле (6 пронумерованных слоёв)
├── db/
│   ├── init.sql                  # Схема БД: roles, role_permissions, users, messages (38 строк)
│   ├── replication.sh            # Включение потоковой WAL-репликации на primary (19 строк)
│   └── standby.sh                # Автоклонирование standby через pg_basebackup (14 строк)
├── broker/
│   ├── enabled_plugins           # Плагины RabbitMQ: management + prometheus
│   └── start.sh                  # Автосборка кластера из 3 узлов (rabbitmq-1..3)
├── services/
│   ├── web/                      # Статический фронтенд: логин, чат (CRUD), панель RBAC
│   ├── chat-api/app.py           # Весь бэкенд в одном файле: CRUD, Redis, RabbitMQ, RBAC, /metrics
│   └── worker/worker.py          # Обработчик очереди chat.jobs -> OpenRouter (или демо-эхо) + /metrics
├── edge/
│   ├── haproxy/haproxy.cfg       # L7 roundrobin балансировка на chat-api-1..3 + /metrics :8404
│   └── waf/                      # Nginx + ModSecurity OWASP CRS: TLS, IP ACL, 10 req/min, 4 правила
├── tls/
│   ├── gen-certs.sh              # Выпуск CA + server.crt + ca.crl
│   ├── revoke-rotate.sh          # Отзыв (CRL) + выпуск нового сертификата + reload без простоя
│   └── README.md                 # Регламент отзыва и замены сертификатов
├── firewall/
│   ├── rules.conf                # Таблица всех разрешённых портов для web, chat-api, worker
│   └── apply.sh                  # Применение iptables (policy DROP) + блокировка IPv6
├── loadtest/load.js              # Нагрузочный тест k6 (15 VU, 15 с)
├── monitoring/
│   ├── prometheus/               # prometheus.yml (11 таргетов) + alerts.yml (ALERT + WARNING)
│   ├── grafana/                  # Автоподключение Prometheus + готовый дашборд bvs-chat.json
│   ├── logstash/logstash.conf    # Классификация логов (bvs-logs-* и bvs-alerts-*)
│   └── log-shipper/shipper.py    # Сбор логов всех контейнеров в Logstash (55 строк)
└── demo/                         # Готовые скрипты для демонстрации каждого этапа на защите
```

---

## 3. Демонстрация этапов на защите (copy-paste)

| Этап | Что показываем | Команда |
|---|---|---|
| **2–3** | `hello-world`, CRUD в PostgreSQL, Redis `miss → hit`, RabbitMQ → `worker` | `./demo/verify-stages.sh 3` |
| **4** | 5 сетей, `iptables -S`, запрещённые пакеты, поломка и починка правила БД | `./demo/04-firewall.sh` |
| **5.1** | Отказ `postgres-primary` → `promote` `postgres-standby` → чат работает | `./demo/05-failover-db.sh` |
| **5.2** | Отказ лидера RabbitMQ → новый лидер на 2 из 3 узлах → возврат узла | `./demo/05-failover-mq.sh` |
| **5.3** | Бэкап `pg_dump` → восстановление в `chat_restore` → сверка данных | `./demo/05-backup.sh` |
| **6** | HAProxy `roundrobin` (3 реплики `chat-api`) + нагрузочный тест `k6` | `./demo/verify-stages.sh 6` |
| **7.1–7.3** | RBAC (`admin`/`user`/`reader`), IP ACL, TLS 1.3 + HSTS, отзыв CRL + замена | `./demo/verify-stages.sh 7 && ./tls/revoke-rotate.sh` |
| **8** | WAF: лимит `10 req/min` (`429`) + SQLi / XSS / `sqlmap` / `/.env` (`403`) | `./demo/verify-stages.sh 8` |
| **9** | Prometheus (11/11 таргетов UP + метрики `chat-api`/`worker`) + Grafana | `./demo/verify-stages.sh 9` |
| **10** | ELK (логи 20 сервисов в `bvs-logs-*` + `ALERT`/`WARNING` в `bvs-alerts-*`) | `./demo/verify-stages.sh 10` |

---

## 4. Параметры обслуживания и надёжности (Этап 5.3)

| Параметр | Значение | Обоснование |
|---|---|---|
| **MTBF** | ≥ 720 ч | Учебный ориентир: не более 1 отказа в месяц на локальном стенде |
| **MTTR** | ≤ 60 с | Фактически 2–5 с на `pg_ctl promote` / переизбрание лидера RabbitMQ + проверка |
| **SLO** | 99,5% | Доля успешных ответов API быстрее 2 с (на тесте `k6`: `p95 = 4,4 мс`, `0%` ошибок) |
| **RPO** | ≈ 0 с / 24 ч | Потоковая WAL-репликация при отказе узла; суточный дамп `pg_dump` при аварии площадки |
| **RTO** | ≤ 30 с | Переключение клиентов через `target_session_attrs=read-write` или восстановление дампа |
