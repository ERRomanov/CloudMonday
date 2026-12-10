#!/usr/bin/env bash
# Время пересборки после правки ОДНОЙ строки кода: плохой образ против хорошего.
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/preflight.sh" || exit 1
cd "$(dirname "$0")/../backend" || exit 1
cp app.py /tmp/app.py.lab2.bak
trap 'mv /tmp/app.py.lab2.bak app.py' EXIT

echo "=== Подготовка: обе сборки с тёплым кешем"
docker build -q -f Dockerfile.bad -t notes-backend:bad  . > /dev/null
docker build -q -f Dockerfile     -t notes-backend:good . > /dev/null

echo "=== Правим одну строку в app.py (добавляем комментарий)"
echo "# правка для проверки кеша: $(date +%s)" >> app.py

TIMEFORMAT='  real %R сек'
for kind in bad good; do
  file=Dockerfile; [ "$kind" = bad ] && file=Dockerfile.bad
  echo
  echo "=== Пересборка образа $kind:  time docker build -f $file ."
  time docker build --progress=plain -f "$file" -t "notes-backend:$kind" . > "/tmp/build_$kind.log" 2>&1
  echo "  шагов взято из кеша (CACHED): $(grep -c -E '^#[0-9]+ CACHED' /tmp/build_$kind.log)"
  echo "  шагов выполнено заново:       $(grep -c -E '^#[0-9]+ DONE' /tmp/build_$kind.log)"
  grep -m1 'transferring context' /tmp/build_$kind.log | sed 's/^#[0-9]* /  /'
done

echo
echo "Файл app.py возвращён в исходное состояние."
