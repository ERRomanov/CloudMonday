#!/usr/bin/env bash
# Сборка «плохого» и «хорошего» образов, сравнение размера и пользователя.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/preflight.sh" || exit 1
cd "$(dirname "$0")/../backend" || exit 1

echo "=== Сборка образов"
docker build -q -f Dockerfile.bad -t notes-backend:bad  . > /dev/null && echo "notes-backend:bad  собран"
docker build -q -f Dockerfile     -t notes-backend:good . > /dev/null && echo "notes-backend:good собран"

echo
echo "=== 1. Размер образов"
docker images --format 'table {{.Repository}}:{{.Tag}}\t{{.Size}}' | grep -E 'REPOSITORY|notes-backend'
bad=$(docker image inspect -f '{{.Size}}' notes-backend:bad)
good=$(docker image inspect -f '{{.Size}}' notes-backend:good)
echo "bad  = $((bad  / 1024 / 1024)) МБ"
echo "good = $((good / 1024 / 1024)) МБ"
[ "$good" -lt "$bad" ] && echo "[PASS] хороший образ меньше плохого в $(awk "BEGIN{printf \"%.1f\", $bad/$good}") раза" \
                       || echo "[FAIL] хороший образ не меньше плохого"

echo
echo "=== 2. Пользователь, от которого работает процесс"
echo -n "bad : "; docker run --rm --entrypoint whoami notes-backend:bad
echo -n "good: "; docker run --rm --entrypoint whoami notes-backend:good
echo "(для запущенного стека: docker compose exec backend whoami — см. 03-stack.sh)"

echo
echo "=== 3. Секрет в плохом образе виден в истории слоёв"
docker history --no-trunc --format '{{.CreatedBy}}' notes-backend:bad | grep -m1 DB_PASSWORD || echo "(не найден)"

echo
echo "=== 4. Количество слоёв и HEALTHCHECK"
echo "слоёв bad : $(docker history -q notes-backend:bad  | wc -l)"
echo "слоёв good: $(docker history -q notes-backend:good | wc -l)"
echo -n "HEALTHCHECK bad : "; docker image inspect -f '{{if .Config.Healthcheck}}есть{{else}}нет{{end}}' notes-backend:bad
echo -n "HEALTHCHECK good: "; docker image inspect -f '{{if .Config.Healthcheck}}есть{{else}}нет{{end}}' notes-backend:good
