"""chat-api: REST API чата. Три одинаковые реплики за HAProxy.

PostgreSQL хранит пользователей и сообщения, Redis хранит сессии и кеш,
RabbitMQ получает задания для worker.
"""

import hashlib
import json
import logging
import os
import secrets
import time
from contextlib import asynccontextmanager

import pika
import psycopg
import redis
from fastapi import Depends, FastAPI, HTTPException, Request
from fastapi.encoders import jsonable_encoder
from fastapi.responses import JSONResponse, Response
from prometheus_client import CONTENT_TYPE_LATEST, Counter, Histogram, generate_latest
from psycopg.rows import dict_row
from psycopg_pool import ConnectionPool
from pydantic import BaseModel, ConfigDict, Field

INSTANCE = os.environ.get("INSTANCE", "chat-api")
MODEL = os.environ.get("CHAT_MODEL", "openai/gpt-4o-mini")
ADMIN_PASSWORD = os.environ.get("ADMIN_PASSWORD", "123")
RABBIT_HOSTS = os.environ.get("RABBIT_HOSTS", "rabbitmq-1").split(",")
QUEUE = "chat.jobs"
CACHE_KEY = "chat:messages"
SESSION_TTL = 8 * 3600

logging.basicConfig(level=logging.INFO, format="%(levelname)s %(name)s %(message)s")
log = logging.getLogger("chat-api")

# Два адреса базы: libpq сам выберет тот, что принимает запись (target_session_attrs).
db_pool = ConnectionPool(
    os.environ["DATABASE_URL"],
    min_size=1,
    max_size=10,
    timeout=5,
    open=False,
    check=ConnectionPool.check_connection,
    kwargs={"row_factory": dict_row},
)
cache = redis.Redis.from_url(os.environ["REDIS_URL"], decode_responses=True, socket_timeout=2)

# Метрики приложения для Prometheus.
REQUESTS = Counter("chat_http_requests_total", "HTTP-запросы к API", ["method", "route", "status"])
LATENCY = Histogram("chat_http_request_seconds", "Время ответа API", ["route"])
MESSAGES = Counter("chat_messages_created_total", "Созданные сообщения пользователей")
AUTH_FAILURES = Counter("chat_auth_failures_total", "Отказы: неверный пароль, нет токена, нет права", ["reason"])


def sql(query, params=(), one=False):
    """Выполнить запрос в одной транзакции и вернуть строки."""
    with db_pool.connection() as conn:
        cur = conn.execute(query, params)
        if cur.description is None:
            return None
        return cur.fetchone() if one else cur.fetchall()


# ---------- пароли и сессии ----------

def hash_password(password, salt=None):
    salt = salt or secrets.token_hex(16)
    digest = hashlib.pbkdf2_hmac("sha256", password.encode(), salt.encode(), 200_000).hex()
    return f"pbkdf2${salt}${digest}"


def check_password(password, stored):
    _, salt, _ = stored.split("$")
    return secrets.compare_digest(hash_password(password, salt), stored)


def client_ip(request):
    return request.headers.get("x-real-ip", request.client.host if request.client else "-")


def current_user(request: Request):
    """Достаёт пользователя по токену из заголовка Authorization: Bearer <токен>."""
    token = request.headers.get("authorization", "").removeprefix("Bearer ").strip()
    user_id = cache.get(f"session:{token}") if token else None
    if not user_id:
        AUTH_FAILURES.labels("no_session").inc()
        raise HTTPException(401, "нужно войти")
    user = sql(
        """SELECT u.id, u.username, u.role,
                  coalesce(array_agg(rp.permission) FILTER (WHERE rp.permission IS NOT NULL), '{}') AS permissions
           FROM users u LEFT JOIN role_permissions rp ON rp.role = u.role
           WHERE u.id = %s GROUP BY u.id""",
        (int(user_id),),
        one=True,
    )
    if user is None:
        raise HTTPException(401, "пользователь удалён")
    return user


def need(permission):
    """Зависимость FastAPI: пропускает, только если у роли есть право permission."""

    def check(request: Request, user=Depends(current_user)):
        if permission not in user["permissions"]:
            AUTH_FAILURES.labels("forbidden").inc()
            log.warning("forbidden user=%s perm=%s ip=%s", user["username"], permission, client_ip(request))
            raise HTTPException(403, f"нет права {permission}")
        return user

    return check


# ---------- кеш и брокер ----------

def drop_cache():
    try:
        cache.delete(CACHE_KEY)
    except redis.RedisError:
        pass


def publish(message_id):
    """Отправить задание в очередь. Пробует узлы RabbitMQ по очереди."""
    creds = pika.PlainCredentials(os.environ["RABBIT_USER"], os.environ["RABBIT_PASSWORD"])
    error = None
    for host in RABBIT_HOSTS:
        try:
            conn = pika.BlockingConnection(
                pika.ConnectionParameters(host=host, credentials=creds, socket_timeout=3, connection_attempts=1)
            )
        except Exception as exc:
            error = exc
            continue
        try:
            ch = conn.channel()
            ch.queue_declare(QUEUE, durable=True, arguments={"x-queue-type": "quorum"})
            ch.basic_publish("", QUEUE, json.dumps({"message_id": message_id}),
                             pika.BasicProperties(delivery_mode=2))
            return
        finally:
            conn.close()
    raise error


# ---------- приложение ----------

@asynccontextmanager
async def lifespan(_app):
    db_pool.open()
    # Стартовые пользователи (admin / user / reader, пароль из .env — по умолчанию 123).
    for uname, urole in (("admin", "admin"), ("user", "user"), ("reader", "reader")):
        sql("INSERT INTO users (username, password_hash, role) VALUES (%s, %s, %s) "
            "ON CONFLICT (username) DO NOTHING", (uname, hash_password(ADMIN_PASSWORD), urole))
    yield
    db_pool.close()


app = FastAPI(lifespan=lifespan, docs_url=None, redoc_url=None, openapi_url=None)


@app.middleware("http")
async def metrics_middleware(request: Request, call_next):
    start = time.perf_counter()
    try:
        response = await call_next(request)
    except Exception:
        log.exception("error path=%s", request.url.path)
        response = JSONResponse({"detail": "сервис недоступен"}, status_code=503)
    route = request.scope.get("route")
    path = route.path if route else "other"
    REQUESTS.labels(request.method, path, response.status_code).inc()
    LATENCY.labels(path).observe(time.perf_counter() - start)
    response.headers["X-Instance"] = INSTANCE
    return response


@app.get("/metrics")
def metrics():
    return Response(generate_latest(), media_type=CONTENT_TYPE_LATEST)


@app.get("/api/hello")
def hello():
    return {"message": "hello-world", "instance": INSTANCE}


@app.get("/api/health")
def health():
    state = {}
    for name, probe in (("db", lambda: sql("SELECT 1")), ("redis", cache.ping)):
        try:
            probe()
            state[name] = "up"
        except Exception:
            state[name] = "down"
    return {"instance": INSTANCE, "model": MODEL, **state}


# ---------- вход ----------

class Login(BaseModel):
    username: str = Field(max_length=32)
    password: str = Field(max_length=128)


@app.post("/api/login")
def login(body: Login, request: Request):
    user = sql("SELECT id, password_hash FROM users WHERE username = %s", (body.username,), one=True)
    if user is None or not check_password(body.password, user["password_hash"]):
        AUTH_FAILURES.labels("bad_password").inc()
        log.warning("login_failed user=%s ip=%s", body.username, client_ip(request))
        raise HTTPException(401, "неверный логин или пароль")
    token = secrets.token_urlsafe(32)
    cache.set(f"session:{token}", user["id"], ex=SESSION_TTL)
    log.info("login_ok user=%s ip=%s", body.username, client_ip(request))
    return {"token": token}


@app.post("/api/logout")
def logout(request: Request):
    token = request.headers.get("authorization", "").removeprefix("Bearer ").strip()
    cache.delete(f"session:{token}")
    return Response(status_code=204)


@app.get("/api/me")
def me(user=Depends(current_user)):
    return user


# ---------- сообщения ----------

class MessageIn(BaseModel):
    model_config = ConfigDict(str_strip_whitespace=True)
    content: str = Field(min_length=1, max_length=4000)


MESSAGE_FIELDS = """m.id, m.role, m.content, m.reply_to, m.created_at, u.username AS author"""


@app.get("/api/messages")
def list_messages(user=Depends(need("messages.read"))):
    cached = cache.get(CACHE_KEY)
    if cached:
        return {"messages": json.loads(cached), "cache": "hit"}
    rows = jsonable_encoder(sql(
        f"SELECT {MESSAGE_FIELDS} FROM messages m LEFT JOIN users u ON u.id = m.user_id ORDER BY m.id"))
    cache.set(CACHE_KEY, json.dumps(rows), ex=30)
    return {"messages": rows, "cache": "miss"}


@app.post("/api/messages", status_code=201)
def create_message(body: MessageIn, user=Depends(need("messages.write"))):
    row = sql("INSERT INTO messages (user_id, role, content) VALUES (%s, 'user', %s) RETURNING id",
              (user["id"], body.content), one=True)
    try:
        publish(row["id"])
    except Exception:
        sql("DELETE FROM messages WHERE id = %s", (row["id"],))
        raise HTTPException(503, "очередь недоступна")
    drop_cache()
    MESSAGES.inc()
    return row


@app.patch("/api/messages/{message_id}")
def edit_message(message_id: int, body: MessageIn, user=Depends(need("messages.write"))):
    row = sql("UPDATE messages SET content = %s WHERE id = %s RETURNING id", (body.content, message_id), one=True)
    if row is None:
        raise HTTPException(404, "нет сообщения")
    drop_cache()
    return row


@app.delete("/api/messages/{message_id}", status_code=204)
def delete_message(message_id: int, user=Depends(need("messages.delete"))):
    if sql("DELETE FROM messages WHERE id = %s RETURNING id", (message_id,), one=True) is None:
        raise HTTPException(404, "нет сообщения")
    drop_cache()


# ---------- администрирование (RBAC) ----------

class NewUser(BaseModel):
    username: str = Field(pattern=r"^[a-z0-9_]{3,32}$")
    password: str = Field(min_length=3, max_length=128)
    role: str


class RoleChange(BaseModel):
    role: str


class RolePermissions(BaseModel):
    permissions: list[str]


@app.get("/api/admin/users")
def list_users(admin=Depends(need("users.manage"))):
    return sql("SELECT id, username, role, created_at FROM users ORDER BY id")


@app.post("/api/admin/users", status_code=201)
def create_user(body: NewUser, admin=Depends(need("users.manage"))):
    row = sql(
        """INSERT INTO users (username, password_hash, role)
           SELECT %s, %s, name FROM roles WHERE name = %s
           ON CONFLICT (username) DO NOTHING RETURNING id, username, role""",
        (body.username, hash_password(body.password), body.role),
        one=True,
    )
    if row is None:
        raise HTTPException(409, "логин занят или нет такой роли")
    log.info("user_created by=%s user=%s role=%s", admin["username"], body.username, body.role)
    return row


@app.patch("/api/admin/users/{user_id}")
def change_role(user_id: int, body: RoleChange, admin=Depends(need("users.manage"))):
    row = sql("UPDATE users SET role = r.name FROM roles r WHERE r.name = %s AND users.id = %s "
              "RETURNING users.id, users.username, users.role", (body.role, user_id), one=True)
    if row is None:
        raise HTTPException(404, "нет пользователя или роли")
    log.info("role_changed by=%s user=%s role=%s", admin["username"], row["username"], body.role)
    return row


@app.delete("/api/admin/users/{user_id}", status_code=204)
def delete_user(user_id: int, admin=Depends(need("users.manage"))):
    if user_id == admin["id"]:
        raise HTTPException(400, "нельзя удалить себя")
    row = sql("DELETE FROM users WHERE id = %s RETURNING username", (user_id,), one=True)
    if row is None:
        raise HTTPException(404, "нет пользователя")
    log.info("user_deleted by=%s user=%s", admin["username"], row["username"])


@app.get("/api/admin/roles")
def list_roles(admin=Depends(need("users.manage"))):
    return sql("""SELECT r.name, coalesce(array_agg(rp.permission ORDER BY rp.permission)
                           FILTER (WHERE rp.permission IS NOT NULL), '{}') AS permissions
                  FROM roles r LEFT JOIN role_permissions rp ON rp.role = r.name
                  GROUP BY r.name ORDER BY r.name""")


@app.put("/api/admin/roles/{name}")
def set_role(name: str, body: RolePermissions, admin=Depends(need("users.manage"))):
    """Создать роль или заменить её набор прав."""
    try:
        with db_pool.connection() as conn:
            conn.execute("INSERT INTO roles (name) VALUES (%s) ON CONFLICT DO NOTHING", (name,))
            conn.execute("DELETE FROM role_permissions WHERE role = %s", (name,))
            for perm in body.permissions:
                conn.execute("INSERT INTO role_permissions (role, permission) VALUES (%s, %s)", (name, perm))
    except psycopg.errors.CheckViolation:
        raise HTTPException(400, "недопустимое имя роли или право")
    log.info("role_set by=%s role=%s perms=%s", admin["username"], name, ",".join(body.permissions))
    return {"name": name, "permissions": body.permissions}
