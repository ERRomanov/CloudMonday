# Лаба 2. Docker: образы и стек в docker compose

Сервис «Заметки» из лабы 0, упакованный в Docker. Три сервиса: **frontend** (nginx), **backend** (Flask + gunicorn), **db** (PostgreSQL).

```
 браузер ──▶ :8080 ┌──────────┐   frontnet   ┌──────────┐   backnet   ┌──────┐
                   │ frontend │ ───────────▶ │ backend  │ ──────────▶ │  db  │──▶ том pgdata
                   │  nginx   │              │ gunicorn │             │ PG16 │
                   └──────────┘              └──────────┘             └──────┘
                   фронт не подключён к backnet, поэтому до БД не достучится
```

## Структура

```
lab2/
├── backend/
│   ├── app.py
│   ├── requirements.txt
│   ├── Dockerfile                 «хороший» образ
│   ├── Dockerfile.bad             «плохой» образ (намеренно с ошибками)
│   ├── .dockerignore              для хорошего образа
│   └── Dockerfile.bad.dockerignore  пустой: у плохого образа игнорирования нет
├── frontend/
│   ├── Dockerfile
│   ├── nginx.conf
│   └── index.html
├── docker-compose.yml             основной стек (+ healthcheck, restart, depends_on)
├── docker-compose.limits-tight.yml  слишком тесные лимиты (для эксперимента)
├── docker-compose.limits.yml        рабочие лимиты (стартовые значения)
├── .env.example
├── scripts/                       проверки и замеры для отчёта
└── REPORT.md                      заготовка отчёта
```

## Требования

- Docker Desktop (Windows/macOS) или Docker Engine + плагин compose (Linux)
- Скрипты `.sh` запускаются в **Git Bash** (Windows) или обычном терминале (Linux/macOS)
- Свободные порты: `8080`

## Быстрый старт

```bash
docker compose up -d --build
```

Сайт: http://localhost:8080. Остановить: `docker compose down` (данные в томе сохранятся; `docker compose down -v` удалит и том).

Пароли по умолчанию учебные. Чтобы поменять, скопируйте `.env.example` в `.env`.

## Сборка «плохого» и «хорошего» образа

```bash
cd backend
docker build -f Dockerfile.bad -t notes-backend:bad  .
docker build -f Dockerfile     -t notes-backend:good .
docker images | grep notes-backend
```

Список ошибок «плохого» образа и их исправлений — в [REPORT.md](REPORT.md) (раздел 3).

## Проверки для отчёта

Каждый пункт задания проверяется отдельным скриптом:

| Скрипт | Что делает |
|--------|-----------|
| `scripts/01-images.sh` | сборка обоих образов, сравнение размеров, `whoami`, секрет в истории слоёв, HEALTHCHECK |
| `scripts/02-cache.sh` | время пересборки после правки одной строки кода (плохой и хороший образ) |
| `scripts/03-stack.sh` | запуск стека, общение сервисов, том переживает пересоздание БД, сетевая изоляция |
| `scripts/04-selfheal.sh` | ★ гасим БД во время работы: стек поднимает её сам, сайт снова отвечает |
| `scripts/05-limits.sh tight\|normal\|none` | ★ нагрузка под лимитами: `docker stats`, OOMKilled, троттлинг |
| `scripts/run-all.sh` | всё подряд, вывод сохраняется в папку `evidence/` |

Запуск (из папки `lab2`):

```bash
bash scripts/run-all.sh
```

или по одному, например `bash scripts/03-stack.sh`. Вывод скриптов приложите к отчёту, а скриншоты сделайте с терминала при запуске.

Команды, которые просит задание, в ручном виде:

```bash
docker compose exec backend whoami              # обычный пользователь, не root
docker compose ps                               # все три контейнера, статус healthy
docker compose exec frontend nc -w 2 db 5432    # с фронта до БД: ошибка (bad address 'db')
docker compose rm -sf db && docker compose up -d --wait   # пересоздали БД, данные на месте
docker compose kill db                          # ★ погасили БД, compose поднимет её сам
docker stats                                    # ★ потребление под нагрузкой
```

## Как устроена устойчивость (★)

- **healthcheck** у каждого сервиса: `pg_isready` у БД, запрос к `/api/health` у бэкенда (он проверяет и связь с БД), `wget` у фронта.
- **restart: always**: упавший контейнер поднимается заново. (`unless-stopped` не подошёл бы для демонстрации: Docker может считать `kill` ручной остановкой.)
- **depends_on с `condition: service_healthy`**: бэкенд стартует после готовности БД, фронт — после готовности бэкенда.
- **Переподключение**: бэкенд открывает соединение с БД на каждый запрос, поэтому после перезапуска БД он снова работает без перезапуска. Фронт резолвит имя `backend` заново (`resolver 127.0.0.11 valid=5s`), поэтому не держит устаревший IP.

## Лимиты ресурсов (★)

Лимиты задаются через `deploy.resources.limits` в отдельных compose-файлах и накладываются поверх основного:

```bash
# слишком тесные: ожидаем троттлинг CPU и OOM
docker compose -f docker-compose.yml -f docker-compose.limits-tight.yml up -d --force-recreate

# рабочие
docker compose -f docker-compose.yml -f docker-compose.limits.yml up -d --force-recreate
```

Значения в `docker-compose.limits.yml` — стартовые. Подберите их под свою машину по выводу `scripts/05-limits.sh normal`: если там есть `OOMKilled=true`, `nr_throttled` растёт, а часть ответов не `200`, поднимайте лимиты ступенями и повторяйте.

## Частые проблемы

| Проблема | Решение |
|----------|---------|
| `port is already allocated` (8080) | Порт занят: поменяйте `"8080:80"` в `docker-compose.yml`. |
| Бэкенд `unhealthy` | `docker compose logs backend db`. Обычно БД ещё стартует или неверный пароль в `.env` (после смены пароля удалите том: `docker compose down -v`). |
| Скрипты `.sh` не запускаются в PowerShell | Откройте Git Bash и запускайте `bash scripts/...`. |
| `docker build` на плохом образе долго качает пакеты | Это нормально: `apt-get update/install` выполняется заново при каждой правке кода (смысл замера кеша). |
| `nr_throttled: недоступно` | cgroup v1 или Docker Desktop без доступа к `cpu.stat`. Ориентируйтесь на `docker stats`. |
