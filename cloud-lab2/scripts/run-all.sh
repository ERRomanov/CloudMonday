#!/usr/bin/env bash
# Запускает все проверки и сохраняет вывод в evidence/ (его нужно приложить к отчёту).
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/preflight.sh" || exit 1
cd "$(dirname "$0")/.." || exit 1
mkdir -p evidence
bash scripts/01-images.sh   2>&1 | tee evidence/01-images.txt
bash scripts/02-cache.sh    2>&1 | tee evidence/02-cache.txt
bash scripts/03-stack.sh    2>&1 | tee evidence/03-stack.txt
bash scripts/04-selfheal.sh 2>&1 | tee evidence/04-selfheal.txt
bash scripts/05-limits.sh tight  2>&1 | tee evidence/05-limits-tight.txt
bash scripts/05-limits.sh normal 2>&1 | tee evidence/05-limits-normal.txt
docker compose ps 2>&1 | tee evidence/99-compose-ps.txt
