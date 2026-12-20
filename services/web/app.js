// Простой фронтенд BVS Chat: вход, чат (CRUD), панель управления RBAC.
(() => {
  const $ = (id) => document.getElementById(id);
  let token = localStorage.getItem("bvs_token") || "";
  let me = null;

  function showError(text) {
    $("error").textContent = text || "";
    $("error").hidden = !text;
  }

  async function api(path, opts = {}) {
    showError("");
    const headers = { ...(opts.headers || {}) };
    if (token) headers["Authorization"] = "Bearer " + token;
    if (opts.body) headers["Content-Type"] = "application/json";
    const res = await fetch(path, { ...opts, headers });
    const replica = res.headers.get("X-Served-By") || res.headers.get("X-Instance");
    if (replica) $("replica").textContent = replica;
    if (res.status === 204) return null;
    const data = await res.json().catch(() => ({}));
    if (!res.ok) {
      throw new Error(data.detail || `Ошибка HTTP ${res.status}`);
    }
    return data;
  }

  function hasPerm(perm) {
    return me && Array.isArray(me.permissions) && me.permissions.includes(perm);
  }

  function renderMessages(list) {
    const box = $("messages");
    box.innerHTML = "";
    if (!list.length) {
      box.innerHTML = '<p class="muted">Сообщений пока нет.</p>';
      return;
    }
    list.forEach((m) => {
      const div = document.createElement("div");
      div.className = "message " + (m.role === "assistant" ? "assistant" : "user");
      const author = m.role === "assistant" ? "Ассистент" : (m.author || "Пользователь");

      const head = document.createElement("div");
      head.className = "msg-head";
      head.textContent = `#${m.id} · ${author}`;

      const body = document.createElement("div");
      body.className = "text";
      body.textContent = m.content;

      const actions = document.createElement("div");
      actions.className = "actions";

      if (hasPerm("messages.write")) {
        const editBtn = document.createElement("button");
        editBtn.type = "button";
        editBtn.className = "small secondary";
        editBtn.textContent = "Изменить";
        editBtn.onclick = async () => {
          const next = prompt("Новый текст сообщения:", m.content);
          if (!next || next.trim() === m.content) return;
          try {
            await api(`/api/messages/${m.id}`, {
              method: "PATCH",
              body: JSON.stringify({ content: next.trim() }),
            });
            await loadMessages();
          } catch (e) { showError(e.message); }
        };
        actions.appendChild(editBtn);
      }

      if (hasPerm("messages.delete")) {
        const delBtn = document.createElement("button");
        delBtn.type = "button";
        delBtn.className = "small danger";
        delBtn.textContent = "Удалить";
        delBtn.onclick = async () => {
          try {
            await api(`/api/messages/${m.id}`, { method: "DELETE" });
            await loadMessages();
          } catch (e) { showError(e.message); }
        };
        actions.appendChild(delBtn);
      }

      div.append(head, body, actions);
      box.appendChild(div);
    });
  }

  async function loadMessages() {
    const data = await api("/api/messages");
    renderMessages(data.messages || []);
    return data.messages || [];
  }

  async function loadUsers() {
    if (!hasPerm("users.manage")) return;
    const users = await api("/api/admin/users");
    const list = $("users-list");
    list.innerHTML = "";
    users.forEach((u) => {
      const row = document.createElement("div");
      row.className = "user-row";
      row.innerHTML = `<span><b>${u.username}</b> <span class="badge">${u.role}</span></span>`;
      if (u.id !== me.id) {
        const del = document.createElement("button");
        del.type = "button";
        del.className = "small danger";
        del.textContent = "Удалить";
        del.onclick = async () => {
          try {
            await api(`/api/admin/users/${u.id}`, { method: "DELETE" });
            await loadUsers();
          } catch (e) { showError(e.message); }
        };
        row.appendChild(del);
      }
      list.appendChild(row);
    });
  }

  async function enterApp() {
    try {
      me = await api("/api/me");
    } catch {
      token = "";
      localStorage.removeItem("bvs_token");
      $("login-card").hidden = false;
      $("chat-section").hidden = true;
      $("user-box").hidden = true;
      return;
    }
    $("login-card").hidden = true;
    $("chat-section").hidden = false;
    $("user-box").hidden = false;
    $("user-info").textContent = `${me.username} (${me.role})`;
    $("msg-form").hidden = !hasPerm("messages.write");
    $("admin-card").hidden = !hasPerm("users.manage");
    await loadMessages();
    if (hasPerm("users.manage")) await loadUsers();
  }

  $("login-form").onsubmit = async (e) => {
    e.preventDefault();
    try {
      const data = await api("/api/login", {
        method: "POST",
        body: JSON.stringify({
          username: $("login-user").value.trim(),
          password: $("login-pass").value,
        }),
      });
      token = data.token;
      localStorage.setItem("bvs_token", token);
      $("login-pass").value = "";
      await enterApp();
    } catch (err) { showError(err.message); }
  };

  $("btn-logout").onclick = async () => {
    await api("/api/logout", { method: "POST" }).catch(() => {});
    token = "";
    me = null;
    localStorage.removeItem("bvs_token");
    $("login-card").hidden = false;
    $("chat-section").hidden = true;
    $("user-box").hidden = true;
  };

  $("btn-refresh").onclick = () => loadMessages().catch((e) => showError(e.message));

  $("msg-form").onsubmit = async (e) => {
    e.preventDefault();
    const content = $("msg-input").value.trim();
    if (!content) return;
    try {
      const created = await api("/api/messages", {
        method: "POST",
        body: JSON.stringify({ content }),
      });
      $("msg-input").value = "";
      $("thinking").hidden = false;
      await loadMessages();
      // 3 бережных опроса ответа от worker, чтобы не упираться в лимит WAF 10 req/min
      for (const delay of [2000, 3000, 5000]) {
        await new Promise((r) => setTimeout(r, delay));
        const msgs = await loadMessages();
        if (msgs.some((m) => m.reply_to === created.id)) break;
      }
      $("thinking").hidden = true;
    } catch (err) {
      $("thinking").hidden = true;
      showError(err.message);
    }
  };

  $("create-user-form").onsubmit = async (e) => {
    e.preventDefault();
    try {
      await api("/api/admin/users", {
        method: "POST",
        body: JSON.stringify({
          username: $("new-user").value.trim(),
          password: $("new-pass").value,
          role: $("new-role").value,
        }),
      });
      $("new-user").value = "";
      $("new-pass").value = "";
      await loadUsers();
    } catch (err) { showError(err.message); }
  };

  // Загружаем модель при старте (один запрос /api/health)
  fetch("/api/health")
    .then((r) => r.ok ? r.json() : null)
    .then((d) => { if (d && d.model) $("model").textContent = d.model; })
    .catch(() => {});

  if (token) enterApp();
})();
