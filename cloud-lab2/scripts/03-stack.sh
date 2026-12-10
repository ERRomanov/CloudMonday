#!/usr/bin/env bash
# Весь стек в compose: запуск, общение сервисов, том, сетевая изоляция.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/preflight.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
PASS=0; FAIL=0
ok()  { echo "  [PASS] $1"; PASS=$((PASS+1)); }
bad() { echo "  [FAIL] $1"; FAIL=$((FAIL+1)); }

echo "=== 1. docker compose up: все три сервиса одной командой"
docker compose up -d --build --wait 2>&1 | tail -15
echo
docker compose ps

echo
echo "=== 2. Сервисы общаются между собой (фронт -> бэкенд -> БД)"
resp=$(curl -s http://localhost:8080/api/health); echo "  GET /api/health через фронт: $resp"
echo "$resp" | grep -q '"db":"up"' && ok "запрос прошёл через все три сервиса" || bad "стек не отвечает"

echo
echo "=== 3. Пользователь внутри контейнера"
user=$(docker compose exec -T backend whoami 2>/dev/null | tr -d '\r')
echo "  docker compose exec backend whoami -> ${user:-<нет ответа>}"
if   [ -z "$user" ];       then bad "не удалось выполнить whoami в контейнере бэкенда"
elif [ "$user" = "root" ]; then bad "процесс работает от root"
else                            ok  "бэкенд работает от обычного пользователя ($user)"; fi

echo
echo "=== 4. Данные в именованном томе переживают пересоздание контейнера БД"
marker="volume-check-$(date +%H%M%S)"   # латиница: JSON отдаёт кириллицу как \uXXXX, grep её не найдёт
wcode=$(printf '{"text":"%s"}' "$marker" | curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' --data-binary @- http://localhost:8080/api/notes)
echo "  записали: $marker (POST /api/notes -> $wcode)"
[ "$wcode" = 201 ] || bad "запись не создалась (HTTP $wcode), проверка тома невозможна"
echo "  том: $(docker volume ls --format '{{.Name}}' | grep pgdata)"
echo "  удаляем контейнер БД (docker compose rm -sf db)"
docker compose rm -sf db 2>&1 | sed 's/^/    /'
echo "  контейнеров БД сейчас: $(docker compose ps -a -q db | wc -l)"
echo "  поднимаем заново"
docker compose up -d --wait 2>&1 | tail -3 | sed 's/^/    /'
curl -s http://localhost:8080/api/notes | grep -q "$marker" && ok "запись на месте после пересоздания контейнера" \
                                                              || bad "запись потеряна"

echo
echo "=== 5. Сетевая изоляция: фронт не достаёт до БД, бэкенд достаёт"
echo "  сети:"
for n in frontnet backnet; do
  echo "    notes_$n: $(docker network inspect notes_$n -f '{{range .Containers}}{{.Name}} {{end}}')"
done
echo "  \$ docker compose exec frontend nc -w 2 db 5432   (попытка подключиться к БД с фронта)"
out=$(docker compose exec -T frontend sh -c 'nc -w 2 db 5432 < /dev/null' 2>&1); rc=$?
echo "$out" | sed 's/^/    /'
if [ -z "$(docker compose ps --status running -q frontend)" ]; then
  bad "контейнер frontend не запущен, проверка невозможна"
elif [ "$rc" -eq 0 ]; then
  bad "фронт смог подключиться к БД"
elif echo "$out" | grep -qi -E "bad address|timed out|refused|unreachable|resolve"; then
  ok "фронт не может подключиться к БД (ошибка соединения)"
else
  bad "неожиданный результат проверки: $out"
fi
echo "  \$ docker compose exec backend python -c \"socket.create_connection(('db', 5432))\""
if docker compose exec -T backend python -c "import socket; socket.create_connection(('db',5432),3); print('    соединение установлено')"; then
  ok "бэкенд подключается к БД"
else
  bad "бэкенд не достаёт до БД"
fi

echo
echo "=============================================="
echo "Итого: PASS=$PASS, FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
