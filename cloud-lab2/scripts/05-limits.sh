#!/usr/bin/env bash
# Лимиты CPU и памяти под нагрузкой.
#   ./05-limits.sh tight    — слишком тесные лимиты (docker-compose.limits-tight.yml)
#   ./05-limits.sh normal   — рабочие лимиты      (docker-compose.limits.yml)
#   ./05-limits.sh none     — без лимитов (для сравнения)
# Переменные: REQUESTS (по умолчанию 3000), PARALLEL (по умолчанию 30)
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/preflight.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
MODE=${1:-tight}; REQUESTS=${REQUESTS:-3000}; PARALLEL=${PARALLEL:-30}

FILES="-f docker-compose.yml"
case "$MODE" in
  tight)  FILES="$FILES -f docker-compose.limits-tight.yml" ;;
  normal) FILES="$FILES -f docker-compose.limits.yml" ;;
  none)   ;;
  *) echo "режим: tight | normal | none"; exit 1 ;;
esac

echo "=== Режим: $MODE. Поднимаем стек с лимитами"
docker compose $FILES up -d --force-recreate --wait --wait-timeout 90 2>&1 | tail -6
echo
echo "=== Выставленные лимиты (docker inspect)"
printf "  %-10s %-10s %s\n" СЕРВИС CPU ПАМЯТЬ
for s in db backend frontend; do
  id=$(docker compose $FILES ps -q $s)
  [ -z "$id" ] && { echo "  $s: контейнер не запущен"; continue; }
  nano=$(docker inspect -f '{{.HostConfig.NanoCpus}}' "$id"); mem=$(docker inspect -f '{{.HostConfig.Memory}}' "$id")
  printf "  %-10s %-10s %s\n" "$s" "$(awk "BEGIN{printf \"%.2f\", $nano/1e9}")" "$([ "$mem" -gt 0 ] && echo "$((mem/1024/1024)) МБ" || echo без-лимита)"
done

echo
echo "=== Готовим данные (200 записей), чтобы запросы читали из БД"
for i in $(seq 1 200); do
  curl -s -o /dev/null -X POST -H 'Content-Type: application/json' -d "{\"text\":\"нагрузка $i\"}" http://localhost:8080/api/notes
done

echo
echo "=== Нагрузка: $REQUESTS запросов GET /api/notes, параллельно $PARALLEL"
( for i in $(seq 1 8); do
    sleep 2
    echo "--- docker stats (замер $i) ---"
    docker stats --no-stream --format 'table {{.Name}}\t{{.CPUPerc}}\t{{.MemUsage}}\t{{.MemPerc}}' 2>/dev/null
  done ) &
STATS=$!
start=$(date +%s)
seq 1 "$REQUESTS" | xargs -P "$PARALLEL" -I{} curl -s -m 10 -o /dev/null -w '%{http_code}\n' http://localhost:8080/api/notes \
  | sort | uniq -c | sed 's/^/  коды ответов: /'
echo "  длительность: $(( $(date +%s) - start )) сек"
wait $STATS 2>/dev/null

echo
echo "=== Итоги по контейнерам (OOM и перезапуски)"
for s in db backend frontend; do
  id=$(docker compose $FILES ps -q $s); [ -z "$id" ] && continue
  echo "  $s: OOMKilled=$(docker inspect -f '{{.State.OOMKilled}}' "$id")  RestartCount=$(docker inspect -f '{{.RestartCount}}' "$id")  Status=$(docker inspect -f '{{.State.Status}}' "$id")"
done

echo
echo "=== Троттлинг CPU (cgroup cpu.stat; nr_throttled > 0 — упёрлись в лимит)"
for s in backend frontend db; do
  echo "  $s: $(docker compose $FILES exec -T $s sh -c 'grep -E "nr_throttled|throttled_usec" /sys/fs/cgroup/cpu.stat 2>/dev/null | tr "\n" " "' 2>/dev/null || echo "недоступно")"
done
