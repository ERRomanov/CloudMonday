#!/usr/bin/env bash
# Самовосстановление: гасим БД во время работы, стек поднимает её сам.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/preflight.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1

docker compose up -d --wait > /dev/null 2>&1
echo "=== До: сайт отвечает"
curl -s -o /dev/null -w "  GET /api/health -> %{http_code}\n" http://localhost:8080/api/health
echo "  перезапусков контейнера БД: $(docker inspect -f '{{.RestartCount}}' "$(docker compose ps -q db)")"

echo
echo "=== Роняем БД аварийно, как при сбое: pg_ctl stop -m immediate (без корректного завершения)"
echo "    (docker kill/stop Docker считает ручной остановкой и политику restart не применяет,"
echo "     поэтому процесс postgres завершаем изнутри: для Docker это падение контейнера)"
docker compose exec -T -u postgres db pg_ctl stop -m immediate
echo
echo "=== Наблюдаем раз в секунду (сайт, статус контейнера БД)"
ok=0
for i in $(seq 1 60); do
  code=$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://localhost:8080/api/health)
  front=$(curl -s -o /dev/null -m 3 -w '%{http_code}' http://localhost:8080/)
  st=$(docker compose ps db --format '{{.Status}}')
  printf "  t=%2dс  страница=%s  /api/health=%s  db: %s\n" "$i" "$front" "$code" "$st"
  if [ "$code" = 200 ]; then ok=$((ok+1)); else ok=0; fi
  [ "$ok" -ge 2 ] && break
  sleep 1
done

echo
echo "=== После"
echo "  перезапусков контейнера БД: $(docker inspect -f '{{.RestartCount}}' "$(docker compose ps -q db)")"
echo "  health бэкенда: $(docker inspect -f '{{.State.Health.Status}}' "$(docker compose ps -q backend)")"
resp=$(curl -s http://localhost:8080/api/health); echo "  curl /api/health -> $resp"
echo "$resp" | grep -q '"db":"up"' && echo "[PASS] БД поднялась сама, бэкенд переподключился, сайт снова отвечает" \
                                  || echo "[FAIL] стек не восстановился"
