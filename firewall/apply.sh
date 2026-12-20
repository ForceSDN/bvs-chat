#!/bin/sh
# Применяет правила iptables из rules.conf для роли контейнера (web / chat-api / worker).
# Базовая политика: DROP на INPUT, OUTPUT и FORWARD (запрещено всё, что явно не разрешено).
set -eu

ROLE="${1:?Укажите роль: web | chat-api | worker}"
RULES_FILE="$(dirname "$0")/rules.conf"

# 1. Сбрасываем старые правила и временно открываем политики, чтобы не потерять контекст.
iptables -P INPUT ACCEPT
iptables -P OUTPUT ACCEPT
iptables -P FORWARD ACCEPT
iptables -F
iptables -X

# 2. Разрешаем loopback и уже установленные соединения (ответы на разрешённые запросы).
iptables -A INPUT  -i lo -j ACCEPT
iptables -A OUTPUT -o lo -j ACCEPT
iptables -A INPUT  -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT
iptables -A OUTPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT

# 3. Разрешаем только порты, описанные для данной роли в rules.conf.
while read -r r dir proto port _comment; do
  case "$r" in ""|\#*) continue ;; esac
  [ "$r" = "$ROLE" ] || continue
  if [ "$dir" = "IN" ]; then
    iptables -A INPUT -p "$proto" --dport "$port" -j ACCEPT
  elif [ "$dir" = "OUT" ]; then
    iptables -A OUTPUT -p "$proto" --dport "$port" -j ACCEPT
  fi
done < "$RULES_FILE"

# 4. Всё остальное запрещаем.
iptables -P INPUT DROP
iptables -P OUTPUT DROP
iptables -P FORWARD DROP

# 5. IPv6 полностью закрываем, чтобы не было обхода правил.
if command -v ip6tables >/dev/null 2>&1; then
  ip6tables -F || true
  ip6tables -P INPUT DROP || true
  ip6tables -P OUTPUT DROP || true
  ip6tables -P FORWARD DROP || true
fi

echo "firewall applied for role=$ROLE"
