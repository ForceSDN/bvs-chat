-- Схема базы chat. Выполняется один раз при первом запуске postgres-primary.

-- RBAC: роль = набор прав, пользователь = одна роль.
CREATE TABLE roles (
  name TEXT PRIMARY KEY CHECK (name ~ '^[a-z_]{3,32}$')
);

CREATE TABLE role_permissions (
  role       TEXT NOT NULL REFERENCES roles (name) ON DELETE CASCADE,
  permission TEXT NOT NULL CHECK (permission IN (
               'messages.read', 'messages.write', 'messages.delete', 'users.manage')),
  PRIMARY KEY (role, permission)
);

CREATE TABLE users (
  id            BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  username      TEXT NOT NULL UNIQUE CHECK (username ~ '^[a-z0-9_]{3,32}$'),
  password_hash TEXT NOT NULL,
  role          TEXT NOT NULL REFERENCES roles (name),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- Сообщения чата. reply_to связывает ответ модели с вопросом.
CREATE TABLE messages (
  id         BIGINT GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
  user_id    BIGINT REFERENCES users (id) ON DELETE SET NULL,
  role       TEXT NOT NULL CHECK (role IN ('user', 'assistant')),
  content    TEXT NOT NULL CHECK (char_length(content) BETWEEN 1 AND 4000),
  reply_to   BIGINT UNIQUE REFERENCES messages (id) ON DELETE CASCADE,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

INSERT INTO roles (name) VALUES ('admin'), ('user'), ('reader');

INSERT INTO role_permissions (role, permission) VALUES
  ('admin',  'messages.read'),
  ('admin',  'messages.write'),
  ('admin',  'messages.delete'),
  ('admin',  'users.manage'),
  ('user',   'messages.read'),
  ('user',   'messages.write'),
  ('reader', 'messages.read');
