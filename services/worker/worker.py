"""worker: берёт задания из очереди chat.jobs, спрашивает модель и пишет ответ в базу.

Без ключа OpenRouter работает в демо-режиме: отвечает эхом.
"""

import json
import logging
import os
import time
import urllib.request

import pika
import psycopg
import redis
from prometheus_client import Counter, Histogram, start_http_server
from psycopg.rows import dict_row

API_KEY = os.environ.get("OPENROUTER_API_KEY", "").strip()
MODEL = os.environ.get("CHAT_MODEL", "openai/gpt-4o-mini")
RABBIT_HOSTS = os.environ.get("RABBIT_HOSTS", "rabbitmq-1").split(",")
QUEUE = "chat.jobs"
SYSTEM_PROMPT = "Ты краткий помощник в учебном чате. Отвечай на языке человека."

logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s %(message)s")
logging.getLogger("pika").setLevel(logging.WARNING)
log = logging.getLogger("worker")

cache = redis.Redis.from_url(os.environ["REDIS_URL"], decode_responses=True, socket_timeout=2)

JOBS = Counter("chat_worker_jobs_total", "Обработанные задания", ["result"])
LLM_SECONDS = Histogram("chat_llm_request_seconds", "Время ответа модели", buckets=(0.5, 1, 2, 5, 10, 20, 60))


def sql(query, params=(), one=False):
    with psycopg.connect(os.environ["DATABASE_URL"], row_factory=dict_row) as conn:
        cur = conn.execute(query, params)
        if cur.description is None:
            return None
        return cur.fetchone() if one else cur.fetchall()


def ask_model(history):
    """Запрос к OpenRouter. Возвращает текст ответа."""
    if not API_KEY:
        return "Демо-режим: получил сообщение \"%s\"" % history[-1]["content"][:200]
    body = {"model": MODEL, "messages": [{"role": "system", "content": SYSTEM_PROMPT}] + history}
    req = urllib.request.Request(
        "https://openrouter.ai/api/v1/chat/completions",
        data=json.dumps(body).encode(),
        headers={"Authorization": f"Bearer {API_KEY}", "Content-Type": "application/json"},
    )
    with LLM_SECONDS.time(), urllib.request.urlopen(req, timeout=60) as resp:
        answer = json.load(resp)["choices"][0]["message"]["content"]
    return answer.strip()[:4000] or "Пустой ответ модели."


def handle(message_id):
    question = sql("SELECT id FROM messages WHERE id = %s AND role = 'user'", (message_id,), one=True)
    already = sql("SELECT 1 FROM messages WHERE reply_to = %s", (message_id,), one=True)
    if question is None or already:
        JOBS.labels("skipped").inc()
        return
    rows = sql("SELECT role, content FROM messages WHERE id <= %s ORDER BY id DESC LIMIT 20", (message_id,))
    history = list(reversed(rows))
    try:
        answer = ask_model(history)
        JOBS.labels("ok").inc()
    except Exception as exc:
        log.warning("llm_error %s", type(exc).__name__)
        answer = "Модель сейчас не ответила. Попробуй ещё раз."
        JOBS.labels("llm_error").inc()
    sql("INSERT INTO messages (role, content, reply_to) VALUES ('assistant', %s, %s) "
        "ON CONFLICT (reply_to) DO NOTHING", (answer, message_id))
    cache.delete("chat:messages")
    log.info("answered message_id=%s", message_id)


def on_message(channel, method, _props, body):
    try:
        handle(int(json.loads(body)["message_id"]))
        channel.basic_ack(method.delivery_tag)
    except Exception:
        log.exception("job_failed, вернул в очередь")
        time.sleep(1)
        channel.basic_nack(method.delivery_tag, requeue=True)


def main():
    start_http_server(9100)  # метрики для Prometheus
    creds = pika.PlainCredentials(os.environ["RABBIT_USER"], os.environ["RABBIT_PASSWORD"])
    while True:
        for host in RABBIT_HOSTS:  # при отказе узла переходим на следующий
            try:
                conn = pika.BlockingConnection(pika.ConnectionParameters(host=host, credentials=creds))
                ch = conn.channel()
                ch.queue_declare(QUEUE, durable=True, arguments={"x-queue-type": "quorum"})
                ch.basic_qos(prefetch_count=1)
                ch.basic_consume(QUEUE, on_message)
                log.info("consuming from %s", host)
                ch.start_consuming()
            except Exception as exc:
                log.warning("broker %s unavailable: %s", host, type(exc).__name__)
                time.sleep(2)


if __name__ == "__main__":
    main()
