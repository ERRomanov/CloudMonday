# Общая проверка перед запуском скриптов (подключается командой source).
if ! command -v docker > /dev/null 2>&1; then
  echo "ОШИБКА: команда docker не найдена."
  echo "  1) Установите Docker Desktop и запустите его;"
  echo "  2) откройте НОВОЕ окно терминала (PATH обновляется только в новых окнах);"
  echo "  3) проверьте:  docker --version"
  echo "  Если в PowerShell docker работает, а в Git Bash нет, добавьте путь:"
  echo "     export PATH=\"\$PATH:/c/Program Files/Docker/Docker/resources/bin\""
  exit 1
fi
if ! docker info > /dev/null 2>&1; then
  echo "ОШИБКА: Docker установлен, но не запущен (или нет доступа к демону)."
  echo "  Запустите Docker Desktop, дождитесь статуса «Engine running» и повторите."
  exit 1
fi
if ! docker compose version > /dev/null 2>&1; then
  echo "ОШИБКА: не найден плагин docker compose (нужен Docker Compose v2)."
  exit 1
fi
