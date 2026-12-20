"""Простой сборщик логов всех контейнеров проекта в Logstash (Этап 10.2).

Читает stdout/stderr всех сервисов bvs-chat через Docker API (/var/run/docker.sock)
и отправляет JSON-строки по TCP на logstash:5000.
"""

import http.client
import json
import os
import socket
import struct
import threading
import time
from datetime import datetime, timezone

LOGSTASH_HOST = os.environ.get("LOGSTASH_HOST", "logstash")
LOGSTASH_PORT = int(os.environ.get("LOGSTASH_PORT", "5000"))
PROJECT = os.environ.get("COMPOSE_PROJECT", "bvs-chat")
SKIP = {"elasticsearch", "logstash", "kibana", "log-shipper"}


class UnixHTTP(http.client.HTTPConnection):
    def connect(self):
        self.sock = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        self.sock.connect("/var/run/docker.sock")


send_lock = threading.Lock()
sock_ref = [None]


def send_event(event):
    line = (json.dumps(event, ensure_ascii=False) + "\n").encode()
    with send_lock:
        for _ in range(2):
            try:
                if sock_ref[0] is None:
                    sock_ref[0] = socket.create_connection((LOGSTASH_HOST, LOGSTASH_PORT), timeout=5)
                sock_ref[0].sendall(line)
                return
            except OSError:
                try:
                    if sock_ref[0]:
                        sock_ref[0].close()
                except OSError:
                    pass
                sock_ref[0] = None
                time.sleep(0.5)


def tail_container(cid, service, name):
    """Читает поток логов одного контейнера и шлёт каждую строку в Logstash."""
    since = int(time.time()) - 300  # захватить последние 5 минут при старте
    while True:
        try:
            conn = UnixHTTP("localhost")
            conn.request("GET", f"/containers/{cid}/logs?stdout=1&stderr=1&follow=1&since={since}")
            resp = conn.getresponse()
            if resp.status != 200:
                return
            while True:
                header = resp.read(8)
                if len(header) < 8:
                    break
                stream_type, size = struct.unpack(">BxxxI", header)
                payload = resp.read(size)
                if not payload:
                    break
                text = payload.decode("utf-8", errors="replace").strip()
                if not text:
                    continue
                for line in text.splitlines():
                    send_event({
                        "@timestamp": datetime.now(timezone.utc).isoformat(),
                        "service": service,
                        "container": name.lstrip("/"),
                        "stream": "stderr" if stream_type == 2 else "stdout",
                        "message": line[:4000],
                    })
            return
        except Exception:
            time.sleep(3)
            since = int(time.time())


def list_containers():
    conn = UnixHTTP("localhost")
    conn.request("GET", "/containers/json")
    resp = conn.getresponse()
    return json.loads(resp.read().decode())


def main():
    seen = set()
    print(f"log-shipper started -> {LOGSTASH_HOST}:{LOGSTASH_PORT}", flush=True)
    while True:
        try:
            for c in list_containers():
                labels = c.get("Labels") or {}
                if labels.get("com.docker.compose.project") != PROJECT:
                    continue
                service = labels.get("com.docker.compose.service", "unknown")
                if service in SKIP:
                    continue
                cid = c["Id"]
                if cid in seen:
                    continue
                seen.add(cid)
                name = (c.get("Names") or [service])[0]
                threading.Thread(target=tail_container, args=(cid, service, name), daemon=True).start()
                print(f"watching {service} ({name})", flush=True)
        except Exception as exc:
            print(f"discovery error: {exc}", flush=True)
        time.sleep(5)


if __name__ == "__main__":
    main()
