# Отчёт по лабораторной работе №2. Docker

Курс «Облачные технологии». Выполнили: Романов Егор, Марьёв Егор.

Репозиторий с кодом:

Ссылка: ____________________________________________________________

## 1. Цель

Упаковать сервис из лабы 0 в образы и поднять весь стек (фронт, бэк, БД) через `docker compose`. Сделать «плохой» и «хороший» Dockerfile, показать разницу, а в стеке показать именованный том, сетевую изоляцию и (★) самовосстановление и лимиты ресурсов.

## 2. Состав стека

| Сервис | Образ | Роль | Сети |
|--------|-------|------|------|
| `frontend` | `nginx:1.27.2-alpine` | отдаёт страницу, проксирует `/api` на бэкенд, порт `8080` | `frontnet` |
| `backend` | `notes-backend:good` (собирается из `backend/Dockerfile`) | Flask + gunicorn | `frontnet`, `backnet` |
| `db` | `postgres:16.4-alpine` | PostgreSQL, данные в томе `pgdata` | `backnet` |

## 3. Образы бэкенда

### 3.1. «Плохой» Dockerfile (`backend/Dockerfile.bad`)

```dockerfile
# ПЛОХОЙ образ. Здесь намеренно собраны типичные ошибки — разбор в README.md.

# (1) Плавающий тег: сегодня одна версия Python, завтра другая.
#     Образ огромный (полный Debian), сборка невоспроизводима.
FROM python:latest

WORKDIR /app

# (2) Копируем ВЕСЬ контекст до установки зависимостей:
#     любая правка кода сбрасывает кеш, и всё ниже пересобирается заново.
#     Вместе с кодом в образ попадает мусор (.git, venv, __pycache__, .env),
#     потому что для этого образа нет .dockerignore.
COPY . .

# (3) apt-get update отдельным слоем, без очистки списков пакетов, с лишними
#     пакетами (компилятор, редактор), которые приложению не нужны.
RUN apt-get update
RUN apt-get install -y build-essential curl vim

# (4) pip с кешем: кеш загрузок остаётся в слое и раздувает образ.
RUN pip install -r requirements.txt

# (5) Секрет зашит в образ: виден через docker history / docker inspect.
ENV DB_PASSWORD=notes_pass

EXPOSE 5000

# (6) Контейнер работает от root (пользователь по умолчанию).
# (7) Встроенный dev-сервер Flask вместо production-сервера; нет HEALTHCHECK.
CMD ["python", "app.py"]
```

### 3.2. Какие bad practices допущены и как они исправлены

| № | Bad practice в `Dockerfile.bad` | Чем плохо | Как исправлено в `Dockerfile` |
|---|---|---|---|
| 1 | `FROM python:latest` | Тег `latest` плавающий: сборка невоспроизводима, версия Python меняется сама. Полный образ Debian весит около 1,7 ГБ (см. таблицу размеров ниже) и несёт много лишнего. | Зафиксирована версия `python:3.12.7-slim-bookworm`: воспроизводимо и заметно меньше. |
| 2 | `COPY . .` до установки зависимостей; нет `.dockerignore` | Любая правка кода сбрасывает кеш, и все следующие слои (apt, pip) выполняются заново. В образ попадают `.git`, `venv`, `__pycache__`, `.env`. | Сначала копируется только `requirements.txt` и ставятся зависимости, код копируется последним. Добавлен `.dockerignore`. |
| 3 | `apt-get update` отдельным слоем, `apt-get install build-essential curl vim` без очистки | Лишние пакеты (компилятор, редактор) раздувают образ и увеличивают поверхность атаки. Отдельный `apt-get update` даёт устаревший кеш слоя. | Системные пакеты не нужны: `psycopg2-binary` ставится готовым колесом, проверка здоровья делается средствами Python. |
| 4 | `pip install` без `--no-cache-dir` | Кеш загрузок pip остаётся в слое образа. | `PIP_NO_CACHE_DIR=1`, а благодаря multi-stage в финальный образ попадает только готовое окружение `/opt/venv`. |
| 5 | `ENV DB_PASSWORD=notes_pass` | Секрет зашит в образ и виден через `docker history` и `docker inspect`. | В образе секретов нет: пароль передаётся при запуске через `environment` в compose (и `.env`). |
| 6 | Нет `USER`: процесс работает от root | Взлом приложения даёт права root внутри контейнера. | Создан пользователь `app` (uid 10001, без оболочки), `USER app`. |
| 7 | `CMD ["python", "app.py"]`: dev-сервер Flask | Встроенный сервер предназначен для разработки: однопоточный по умолчанию, нет управления воркерами. | `gunicorn` с двумя воркерами и `--preload`. |
| 8 | Нет `HEALTHCHECK` | Docker не знает, что приложение зависло или не достаёт до БД. | `HEALTHCHECK` проверяет `/api/health` (включая связь с БД). |

### 3.3. «Хороший» Dockerfile (`backend/Dockerfile`)

```dockerfile
# syntax=docker/dockerfile:1

# ============================ Стадия 1: сборка ============================
# Версия базового образа зафиксирована (не latest) и совпадает в обеих стадиях.
FROM python:3.12.7-slim-bookworm AS builder

# Не сохраняем кеш pip и не проверяем обновления pip.
ENV PIP_NO_CACHE_DIR=1 \
    PIP_DISABLE_PIP_VERSION_CHECK=1

# Зависимости ставим в виртуальное окружение, которое потом целиком
# копируем в финальный образ: pip, кеши и временные файлы остаются в builder.
RUN python -m venv /opt/venv
ENV PATH="/opt/venv/bin:$PATH"

# Порядок слоёв под кеш: сначала только список зависимостей.
# Слой с pip install пересобирается, только если изменился requirements.txt.
COPY requirements.txt .
RUN pip install -r requirements.txt

# ======================= Стадия 2: финальный образ =======================
FROM python:3.12.7-slim-bookworm

# Отдельный пользователь без прав входа и без домашнего каталога с данными.
RUN groupadd --system --gid 10001 app \
 && useradd  --system --uid 10001 --gid app --no-create-home --shell /usr/sbin/nologin app

ENV PATH="/opt/venv/bin:$PATH" \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1

WORKDIR /app

# Из builder берём только готовое окружение: без pip-кешей и инструментов сборки.
COPY --from=builder /opt/venv /opt/venv

# Код копируем в самом конце: правка кода сбрасывает кеш только этого слоя.
COPY --chown=app:app app.py .

# Дальше всё выполняется от обычного пользователя.
USER app

EXPOSE 5000

# Проверка здоровья: приложение отвечает и достаёт до базы.
# curl в образе нет, поэтому используем Python из образа.
HEALTHCHECK --interval=10s --timeout=3s --start-period=15s --retries=3 \
  CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:5000/api/health', timeout=2)"]

# Production-сервер вместо встроенного dev-сервера Flask.
# --preload: приложение (и создание таблицы) загружается один раз до форка воркеров.
CMD ["gunicorn", "--bind", "0.0.0.0:5000", "--workers", "2", "--preload", "app:app"]
```

`backend/.dockerignore`:

```
# Всё, что не нужно внутри образа и только раздувает контекст сборки.
.git
.gitignore
.env
.env.*
venv/
.venv/
__pycache__/
*.pyc
*.pyo
.pytest_cache/
.vscode/
.idea/
logs/
run/
Dockerfile*
*.dockerignore
docker-compose*.yml
*.md
```

Что есть в хорошем образе из требований задания: multi-stage build, запуск от отдельного пользователя, зафиксированная версия базового образа, `.dockerignore`, `HEALTHCHECK`, порядок слоёв под кеш.

> Примечание. Чтобы `.dockerignore` хорошего образа не действовал на плохой, у плохого есть собственный пустой файл `Dockerfile.bad.dockerignore` (BuildKit даёт ему приоритет). Поэтому плохой образ честно собирается «без игнорирования».

### 3.4. Проверка требований к хорошему образу

**Размер** (`scripts/01-images.sh`):

| Образ | Размер (`docker images`) | Размер, МБ |
|-------|--------------------------|-----------|
| плохой (`notes-backend:bad`) | 1.77GB | 1688 |
| хороший (`notes-backend:good`) | 228MB | 217 |

Хороший образ **меньше плохого в 7,8 раза**. Основная причина: полный Debian (`python:latest`) против `slim`, плюс лишние пакеты (`build-essential`, `vim`, `curl`) и кеш pip в плохом образе; в хороший образ через multi-stage попадает только готовое виртуальное окружение.

```
REPOSITORY:TAG         SIZE
notes-backend:good     228MB
notes-backend:bad      1.77GB
bad  = 1688 МБ
good = 217 МБ
[PASS] хороший образ меньше плохого в 7.8 раза
```

**Пользователь, от которого работает процесс** (`whoami` в образах и в запущенном стеке):

```
bad : root
good: app
$ docker compose exec backend whoami
app
```

В плохом образе процесс работает от `root`, в хорошем — от обычного пользователя `app` (uid 10001).

**Секрет виден в истории слоёв плохого образа** (`docker history`):

```
ENV DB_PASSWORD=notes_pass
```

**Слои и `HEALTHCHECK`:**

```
слоёв bad : 20
слоёв good: 19
HEALTHCHECK bad : нет
HEALTHCHECK good: есть
```

**Кеш: время пересборки после правки одной строки** (`scripts/02-cache.sh`, то же, что `time docker build ...`):

```
=== Подготовка: обе сборки с «тёплым» кешем
=== Правим одну строку в app.py (добавляем комментарий)

=== Пересборка образа bad:  time docker build -f Dockerfile.bad .
  real 22.884 сек
  шагов взято из кеша (CACHED): 1
  шагов выполнено заново:       9
  transferring context: 14.33kB done

=== Пересборка образа good:  time docker build -f Dockerfile .
  real 2.166 сек
  шагов взято из кеша (CACHED): 7
  шагов выполнено заново:       8
  transferring context: 327B done

Файл app.py возвращён в исходное состояние.
```

| Образ | Время пересборки | Шагов из кеша | Шагов выполнено заново | Контекст сборки |
|-------|------------------|---------------|------------------------|-----------------|
| плохой | **22,9 сек** | 1 | 9 | 14,33 kB |
| хороший | **2,2 сек** | 7 | 8 | 327 B |

Хороший образ пересобирается **примерно в 10 раз быстрее**. Счётчики шагов считают строки вывода BuildKit, включая служебные (загрузка контекста, экспорт образа), поэтому «выполнено заново» — не то же самое, что число команд Dockerfile; главный показатель здесь время.

Объяснение разницы. В плохом образе `COPY . .` стоит **до** установки зависимостей. Правка одной строки в `app.py` меняет содержимое слоя `COPY . .`, поэтому Docker объявляет кеш недействительным для этого слоя и **для всех следующих**: заново выполняются `apt-get update`, `apt-get install` (скачивание и установка компилятора и редактора) и `pip install`. Это самые долгие шаги, и они зависят от сети. В хорошем образе слои идут от редко меняющегося к часто меняющемуся: базовый образ, виртуальное окружение, `requirements.txt` и `pip install`, и только в конце `COPY app.py`. Правка кода меняет лишь последний слой, всё остальное берётся из кеша, поэтому пересборка занимает секунды. Дополнительно в плохом образе контекст сборки больше (нет `.dockerignore`), и его передача демону тоже входит в время.

## 4. docker compose

`docker-compose.yml`:

```yaml
# restart: always — контейнер поднимается заново, если процесс внутри упал или убит по OOM.
# (docker stop/kill Docker считает ручной остановкой и такой контейнер не перезапускает.)
# Весь стек одной командой:  docker compose up -d --build
# Сайт: http://localhost:8080

name: notes

services:
  # ---------------------------- База данных ----------------------------
  db:
    image: postgres:16.4-alpine
    restart: always
    environment:
      POSTGRES_USER: ${POSTGRES_USER:-notes_user}
      POSTGRES_PASSWORD: ${POSTGRES_PASSWORD:-notes_pass}
      POSTGRES_DB: ${POSTGRES_DB:-notes_db}
    volumes:
      # Именованный том: данные переживают удаление и пересоздание контейнера.
      - pgdata:/var/lib/postgresql/data
    networks:
      - backnet            # только внутренняя сеть бэкенда: фронт до БД не достучится
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U $${POSTGRES_USER} -d $${POSTGRES_DB}"]
      interval: 5s
      timeout: 3s
      retries: 10
      start_period: 10s

  # ------------------------------ Бэкенд -------------------------------
  backend:
    build:
      context: ./backend
      dockerfile: Dockerfile
    image: notes-backend:good
    restart: always
    environment:
      DB_HOST: db
      DB_PORT: "5432"
      DB_NAME: ${POSTGRES_DB:-notes_db}
      DB_USER: ${POSTGRES_USER:-notes_user}
      DB_PASSWORD: ${POSTGRES_PASSWORD:-notes_pass}
    networks:
      - frontnet           # общается с фронтом
      - backnet            # и с базой
    depends_on:
      db:
        condition: service_healthy   # стартует только когда БД готова принимать соединения
    # healthcheck берётся из HEALTHCHECK в Dockerfile

  # ------------------------------ Фронтенд -----------------------------
  frontend:
    build:
      context: ./frontend
    image: notes-frontend:good
    restart: always
    ports:
      - "8080:80"
    networks:
      - frontnet           # только сеть фронта: БД ему не видна
    depends_on:
      backend:
        condition: service_healthy

volumes:
  pgdata:

networks:
  frontnet:
  backnet:
    internal: true         # из этой сети нет выхода в интернет
```

`frontend/nginx.conf`:

```nginx
server {
    listen 80;
    server_name _;

    root /usr/share/nginx/html;
    index index.html;

    # Встроенный DNS Docker. Имя backend резолвится заново каждые 5 секунд,
    # поэтому если контейнер бэкенда пересоздан и получил новый IP, nginx это увидит.
    resolver 127.0.0.11 valid=5s ipv6=off;

    location /api/ {
        # Через переменную: nginx не падает при старте, если бэкенд ещё не поднят.
        set $backend http://backend:5000;
        proxy_pass $backend;

        proxy_set_header Host              $host;
        proxy_set_header X-Real-IP         $remote_addr;
        proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
        proxy_connect_timeout 2s;
        proxy_read_timeout    10s;
    }

    location / {
        try_files $uri /index.html;
    }
}
```

`frontend/Dockerfile`:

```dockerfile
# Версия образа зафиксирована.
FROM nginx:1.27.2-alpine

# Конфиг и статика: редко меняющийся конфиг — выше, страница — ниже (порядок под кеш).
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY index.html /usr/share/nginx/html/index.html

EXPOSE 80

# wget есть в alpine (busybox), curl не нужен.
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
  CMD wget -q --spider http://127.0.0.1/ || exit 1
```

## 5. Проверки стека (`scripts/03-stack.sh`)

**5.1. Запуск всех трёх сервисов одной командой** (`docker compose up -d --build --wait`, затем `docker compose ps`):

```
Container notes-db-1 Started 
 Container notes-db-1 Waiting 
 Container notes-db-1 Healthy 
 Container notes-backend-1 Starting 
 Container notes-backend-1 Started 
 Container notes-backend-1 Waiting 
 Container notes-backend-1 Healthy 
 Container notes-frontend-1 Starting 
 Container notes-frontend-1 Started 
 Container notes-backend-1 Waiting 
 Container notes-frontend-1 Waiting 
 Container notes-db-1 Waiting 
 Container notes-backend-1 Healthy 
 Container notes-db-1 Healthy 
 Container notes-frontend-1 Healthy 

NAME               IMAGE                  COMMAND                  SERVICE    CREATED          STATUS                    PORTS
notes-backend-1    notes-backend:good     "gunicorn --bind 0.0…"   backend    18 seconds ago   Up 10 seconds (healthy)   5000/tcp
notes-db-1         postgres:16.4-alpine   "docker-entrypoint.s…"   db         19 seconds ago   Up 16 seconds (healthy)   5432/tcp
notes-frontend-1   notes-frontend:good    "/docker-entrypoint.…"   frontend   18 seconds ago   Up 5 seconds (healthy)    0.0.0.0:8080->80/tcp, [::]:8080->80/tcp

$ curl http://localhost:8080/api/health
{"db":"up","instance":"fa44f9ccc864","status":"ok"}
```

Все три контейнера в статусе `healthy`, запрос проходит цепочку фронт → бэкенд → БД.

**5.2. Данные в именованном томе переживают пересоздание контейнера.** Записываем заметку, удаляем контейнер БД (`docker compose rm -sf db`), поднимаем заново (`docker compose up -d --wait`): запись на месте, потому что она лежит в томе `pgdata`, а не в контейнере.

```
=== 4. Данные в именованном томе переживают пересоздание контейнера БД
  записали: volume-check-161111 (POST /api/notes -> 201)
  том: notes_pgdata
  удаляем контейнер БД (docker compose rm -sf db)
     Container notes-db-1 Stopping 
     Container notes-db-1 Stopped 
    Going to remove notes-db-1
     Container notes-db-1 Removing 
     Container notes-db-1 Removed 
  контейнеров БД сейчас: 0
  поднимаем заново
     Container notes-db-1 Healthy 
     Container notes-backend-1 Healthy 
     Container notes-frontend-1 Healthy 
  [PASS] запись на месте после пересоздания контейнера
```

Запись `volume-check-161111` создана через API, контейнер БД удалён целиком (`Container notes-db-1 Removed`, контейнеров БД: 0), создан заново, и запись на месте: данные лежат в томе `notes_pgdata`.

**5.3. Сетевая изоляция.** `db` подключена только к сети `backnet`, а `frontend` только к `frontnet`; `backend` состоит в обеих и является единственным мостом. У фронта имя `db` даже не резолвится, поэтому попытка подключения завершается ошибкой, а бэкенд к БД подключается успешно. Сеть `backnet` дополнительно объявлена `internal: true` (нет выхода в интернет).

```
=== 5. Сетевая изоляция: фронт не достаёт до БД, бэкенд достаёт
  сети:
    notes_frontnet: notes-frontend-1 notes-backend-1 
    notes_backnet: notes-db-1 notes-backend-1 
  $ docker compose exec frontend nc -w 2 db 5432   (попытка подключиться к БД с фронта)
    nc: bad address 'db'
  [PASS] фронт не может подключиться к БД (ошибка соединения)
  $ docker compose exec backend python -c "socket.create_connection(('db', 5432))"
    соединение установлено
  [PASS] бэкенд подключается к БД

==============================================
Итого: PASS=5, FAIL=0
```

Фронт не может подключиться к БД (имя `db` для него не резолвится), бэкенд подключается. Итог всех проверок стека: `PASS=5, FAIL=0`.

## 6. Со звёздочкой: устойчивый стек

### 6.1. Самовосстановление

Что настроено:

- `healthcheck` у всех сервисов: `pg_isready` (БД), запрос к `/api/health` с проверкой связи с БД (бэкенд), `wget` (фронт);
- `restart: always`: упавший контейнер поднимается заново;
- `depends_on` с `condition: service_healthy`: бэкенд стартует после готовности БД, фронт после готовности бэкенда;
- бэкенд открывает соединение с БД на каждый запрос, поэтому после перезапуска БД переподключается сам; фронт заново резолвит адрес бэкенда (`resolver 127.0.0.11 valid=5s`).

Демонстрация «погасили БД → стек поднял её сам → `curl` снова отвечает» (`scripts/04-selfheal.sh`; БД роняется аварийно командой `docker compose exec -T -u postgres db pg_ctl stop -m immediate`):

```
=== До: сайт отвечает
  GET /api/health -> 200
  перезапусков контейнера БД: 0

=== Роняем БД аварийно, как при сбое: pg_ctl stop -m immediate (без корректного завершения)
    (docker kill/stop Docker считает ручной остановкой и политику restart не применяет,
     поэтому процесс postgres завершаем изнутри: для Docker это падение контейнера)
waiting for server to shut down....
=== Наблюдаем раз в секунду (сайт, статус контейнера БД)
  t= 1с  страница=200  /api/health=200  db: Up 1 second (health: starting)
  t= 2с  страница=200  /api/health=200  db: Up 2 seconds (health: starting)

=== После
  перезапусков контейнера БД: 1
  health бэкенда: healthy
  curl /api/health -> {"db":"up","instance":"d99584b6bf8d","status":"ok"}
[PASS] БД поднялась сама, бэкенд переподключился, сайт снова отвечает
```

Счётчик перезапусков контейнера БД вырос с 0 до 1: `restart: always` поднял её сам. БД вернулась меньше чем за секунду (в первом же замере `db: Up 1 second (health: starting)`, `/api/health` отвечал 200 благодаря переподключению бэкенда), поэтому в наблюдении видны только две строки.

**Почему не `docker kill`.** Сначала сбой имитировался командой `docker compose kill db`. Контейнер остался в статусе `Exited (137)` и не поднялся, а бэкенд стал `unhealthy`:

![docker compose ps -a после docker compose kill db](images/docker-kill-exited.png)

*Рис. 1. После `docker compose kill db` контейнер `notes-db-1` остаётся в статусе `Exited (137)`*

Docker считает `kill`/`stop` командой пользователя и не применяет к такому контейнеру политику `restart`. Политика срабатывает, когда контейнер падает сам, поэтому в итоговом скрипте процесс Postgres завершается изнутри контейнера: для Docker это аварийное падение.

### 6.2. Лимиты под нагрузкой

Лимиты заданы в `docker-compose.limits-tight.yml` (первые, слишком тесные) и `docker-compose.limits.yml` (рабочие):

```yaml
# Слишком тесные лимиты — для эксперимента (ловим троттлинг и OOM).
# Запуск поверх основного файла:
#   docker compose -f docker-compose.yml -f docker-compose.limits-tight.yml up -d
services:
  backend:
    deploy:
      resources:
        limits:
          cpus: "0.10"
          memory: 32M
  db:
    deploy:
      resources:
        limits:
          cpus: "0.20"
          memory: 48M
  frontend:
    deploy:
      resources:
        limits:
          cpus: "0.10"
          memory: 16M
```

```yaml
# Рабочие лимиты. Проверены скриптом scripts/05-limits.sh под нагрузкой
# (docker stats, OOMKilled, троттлинг): все ответы 200, перезапусков нет.
# Запуск поверх основного файла:
#   docker compose -f docker-compose.yml -f docker-compose.limits.yml up -d
services:
  backend:
    deploy:
      resources:
        limits:
          cpus: "0.50"
          memory: 192M
        reservations:
          memory: 96M
  db:
    deploy:
      resources:
        limits:
          cpus: "1.00"
          memory: 256M
        reservations:
          memory: 128M
  frontend:
    deploy:
      resources:
        limits:
          cpus: "0.25"
          memory: 64M
```

Нагрузка: 3000 запросов `GET /api/notes`, 30 параллельно (`scripts/05-limits.sh`), наблюдение `docker stats`.

Результаты трёх режимов на одной нагрузке (3000 запросов, 30 параллельно):

| Режим | Лимиты backend / db / frontend | Время | Коды ответов | Троттлинг backend (`nr_throttled`) | OOMKilled | Перезапуски |
|-------|--------------------------------|-------|--------------|-------------------------------------|-----------|-------------|
| без лимитов | — | 24 с | 3000 × 200 | 0 | нет | 0 |
| **normal** (рабочие) | 0,50 CPU / 192 МБ; 1,00 / 256 МБ; 0,25 / 64 МБ | 25 с | 3000 × 200 | 99 | нет | 0 |
| tight (слишком тесные) | 0,10 CPU / 32 МБ; 0,20 / 48 МБ; 0,10 / 16 МБ | 126 с | 3000 × 200 | 1348 | нет | 0 |

Потребление без лимитов под нагрузкой (`docker stats`): backend ≈ 45% CPU и ≈ 45 МБ, db ≈ 70% CPU и ≈ 22 МБ, frontend ≈ 6% CPU и ≈ 16 МБ.

**Первые лимиты (tight).** Вывод `scripts/05-limits.sh tight`:

```
=== Режим: tight. Поднимаем стек с лимитами
 Container notes-backend-1 Waiting 
 Container notes-frontend-1 Waiting 
 Container notes-db-1 Waiting 
 Container notes-db-1 Healthy 
 Container notes-backend-1 Healthy 
 Container notes-frontend-1 Healthy 

=== Выставленные лимиты (docker inspect)
  СЕРВИС CPU        ПАМЯТЬ
  db         0.20       48 МБ
  backend    0.10       32 МБ
  frontend   0.10       16 МБ

=== Готовим данные (200 записей), чтобы запросы читали из БД

=== Нагрузка: 3000 запросов GET /api/notes, параллельно 30
--- docker stats (замер 1) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   1.14%     14.95MiB / 16MiB    93.43%
notes-backend-1    9.95%     21.2MiB / 32MiB     66.26%
notes-db-1         15.41%    20.26MiB / 48MiB    42.20%
--- docker stats (замер 2) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   1.16%     11.81MiB / 16MiB    73.80%
notes-backend-1    9.85%     20.61MiB / 32MiB    64.39%
notes-db-1         15.96%    20.64MiB / 48MiB    42.99%
--- docker stats (замер 3) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   1.15%     12.11MiB / 16MiB    75.68%
notes-backend-1    10.28%    21.05MiB / 32MiB    65.80%
notes-db-1         18.72%    21.5MiB / 48MiB     44.80%
--- docker stats (замер 4) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   0.60%     12.01MiB / 16MiB    75.05%
notes-backend-1    9.94%     31.84MiB / 32MiB    99.50%
notes-db-1         6.31%     23.95MiB / 48MiB    49.89%
--- docker stats (замер 5) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   1.08%     12.07MiB / 16MiB    75.44%
notes-backend-1    10.09%    23.04MiB / 32MiB    72.00%
notes-db-1         16.60%    21.53MiB / 48MiB    44.86%
--- docker stats (замер 6) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   1.10%     11.9MiB / 16MiB     74.37%
notes-backend-1    9.97%     24.48MiB / 32MiB    76.50%
notes-db-1         16.40%    21.62MiB / 48MiB    45.05%
--- docker stats (замер 7) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   0.49%     11.81MiB / 16MiB    73.83%
notes-backend-1    10.26%    31.82MiB / 32MiB    99.43%
notes-db-1         6.77%     22.81MiB / 48MiB    47.52%
--- docker stats (замер 8) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   1.16%     11.91MiB / 16MiB    74.46%
notes-backend-1    9.81%     19.91MiB / 32MiB    62.21%
notes-db-1         18.82%    21MiB / 48MiB       43.75%
  коды ответов:    3000 200
  длительность: 126 сек

=== Итоги по контейнерам (OOM и перезапуски)
  db: OOMKilled=false  RestartCount=0  Status=running
  backend: OOMKilled=false  RestartCount=0  Status=running
  frontend: OOMKilled=false  RestartCount=0  Status=running

=== Троттлинг CPU (cgroup cpu.stat; nr_throttled > 0 — упёрлись в лимит)
  backend: nr_throttled 1348 throttled_usec 256669771 
  frontend: nr_throttled 38 throttled_usec 3978057 
  db: nr_throttled 144 throttled_usec 12929802
```

Что произошло: все 3000 запросов вернули 200, ни один контейнер не был убит по OOM и не перезапускался. Но CPU-лимит бэкенда (0,10) сильно его тормозил: `nr_throttled` = 1348, тот же объём работы занял **126 с вместо 25 с**, то есть в 5 раз дольше. Память бэкенда подходила к потолку (до 31,8 МБ из 32 МБ, 99,5%) — это граница, ниже которой его убьёт OOM-killer. У фронтенда с лимитом 16 МБ тоже пик 93% (14,95 МБ).

**Подобранные лимиты (normal).** Вывод `scripts/05-limits.sh normal`:

```
=== Режим: normal. Поднимаем стек с лимитами
 Container notes-db-1 Waiting 
 Container notes-backend-1 Waiting 
 Container notes-frontend-1 Waiting 
 Container notes-backend-1 Healthy 
 Container notes-db-1 Healthy 
 Container notes-frontend-1 Healthy 

=== Выставленные лимиты (docker inspect)
  СЕРВИС CPU        ПАМЯТЬ
  db         1.00       256 МБ
  backend    0.50       192 МБ
  frontend   0.25       64 МБ

=== Готовим данные (200 записей), чтобы запросы читали из БД

=== Нагрузка: 3000 запросов GET /api/notes, параллельно 30
--- docker stats (замер 1) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   5.67%     15.86MiB / 64MiB    24.78%
notes-backend-1    44.67%    44.97MiB / 192MiB   23.42%
notes-db-1         71.34%    22.08MiB / 256MiB   8.63%
--- docker stats (замер 2) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   5.77%     16.04MiB / 64MiB    25.06%
notes-backend-1    45.70%    45.96MiB / 192MiB   23.94%
notes-db-1         70.94%    22.42MiB / 256MiB   8.76%
--- docker stats (замер 3) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   5.54%     16.33MiB / 64MiB    25.51%
notes-backend-1    49.74%    46.08MiB / 192MiB   24.00%
notes-db-1         80.90%    22.05MiB / 256MiB   8.61%
--- docker stats (замер 4) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   5.78%     16.43MiB / 64MiB    25.68%
notes-backend-1    45.87%    46.08MiB / 192MiB   24.00%
notes-db-1         72.53%    21.89MiB / 256MiB   8.55%
--- docker stats (замер 5) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   5.75%     16.77MiB / 64MiB    26.20%
notes-backend-1    45.75%    46.28MiB / 192MiB   24.10%
notes-db-1         76.87%    20.97MiB / 256MiB   8.19%
--- docker stats (замер 6) ---
  коды ответов:    3000 200
  длительность: 25 сек
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   3.84%     16.63MiB / 64MiB    25.99%
notes-backend-1    32.79%    46.25MiB / 192MiB   24.09%
notes-db-1         81.12%    22.49MiB / 256MiB   8.78%
--- docker stats (замер 7) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   0.00%     16.34MiB / 64MiB    25.53%
notes-backend-1    0.01%     46.25MiB / 192MiB   24.09%
notes-db-1         0.02%     19.93MiB / 256MiB   7.79%
--- docker stats (замер 8) ---
NAME               CPU %     MEM USAGE / LIMIT   MEM %
notes-frontend-1   0.00%     16.18MiB / 64MiB    25.27%
notes-backend-1    0.01%     46.25MiB / 192MiB   24.09%
notes-db-1         0.01%     19.85MiB / 256MiB   7.75%

=== Итоги по контейнерам (OOM и перезапуски)
  db: OOMKilled=false  RestartCount=0  Status=running
  backend: OOMKilled=false  RestartCount=0  Status=running
  frontend: OOMKilled=false  RestartCount=0  Status=running

=== Троттлинг CPU (cgroup cpu.stat; nr_throttled > 0 — упёрлись в лимит)
  backend: nr_throttled 99 throttled_usec 9515633 
  frontend: nr_throttled 3 throttled_usec 159186 
  db: nr_throttled 3 throttled_usec 40794
```

Итоговые значения, при которых сервис стабилен (все ответы `200`, `OOMKilled=false`, перезапусков нет): **backend 0,50 CPU / 192 МБ, db 1,00 CPU / 256 МБ, frontend 0,25 CPU / 64 МБ**. Время работы почти не отличается от прогона без лимитов (25 с против 24 с), а память занимает не более 25% лимита (запас для пиков). Лимиты CPU лежат чуть выше наблюдаемого пика потребления (backend ≈ 0,45 ядра, db ≈ 0,7), поэтому троттлинг бэкенда небольшой (99 срабатываний).

Для сравнения вывод прогона без лимитов (`scripts/05-limits.sh none`; для краткости оставлены замеры 1 и 3 из 8):

```
=== Выставленные лимиты (docker inspect)
  СЕРВИС CPU        ПАМЯТЬ
  db         0.00       без-лимита
  backend    0.00       без-лимита
  frontend   0.00       без-лимита

=== Нагрузка: 3000 запросов GET /api/notes, параллельно 30
--- docker stats (замер 1) ---
NAME               CPU %     MEM USAGE / LIMIT     MEM %
notes-frontend-1   5.57%     15.7MiB / 15.58GiB    0.10%
notes-backend-1    44.47%    43.93MiB / 15.58GiB   0.28%
notes-db-1         69.71%    22.53MiB / 15.58GiB   0.14%
--- docker stats (замер 3) ---
NAME               CPU %     MEM USAGE / LIMIT     MEM %
notes-frontend-1   5.66%     15.34MiB / 15.58GiB   0.10%
notes-backend-1    44.73%    45.46MiB / 15.58GiB   0.28%
notes-db-1         70.75%    22.52MiB / 15.58GiB   0.14%
  коды ответов:    3000 200
  длительность: 24 сек

=== Итоги по контейнерам (OOM и перезапуски)
  db: OOMKilled=false  RestartCount=0  Status=running
  backend: OOMKilled=false  RestartCount=0  Status=running
  frontend: OOMKilled=false  RestartCount=0  Status=running

=== Троттлинг CPU (cgroup cpu.stat; nr_throttled > 0 — упёрлись в лимит)
  backend: nr_throttled 0 throttled_usec 0 
  frontend: nr_throttled 0 throttled_usec 0 
  db: nr_throttled 0 throttled_usec 0
```

Реального срабатывания OOM-killer в экспериментах получить не удалось: даже в режиме tight потолка памяти хватало. Граница видна по `docker stats` (бэкенд 99,5% от 32 МБ).

## 7. Вывод

Сервис упакован в два образа: плохой с типичными ошибками и хороший (multi-stage, непривилегированный пользователь, фиксированные версии, `.dockerignore`, `HEALTHCHECK`, слои под кеш). Стек из трёх сервисов поднимается одной командой, данные хранятся в именованном томе, а фронт изолирован от БД. Добавлены healthcheck, политика перезапуска и ожидание готовности зависимостей, благодаря чему стек переживает падение БД (проверено: счётчик перезапусков 0 → 1, `/api/health` снова 200). Лимиты ресурсов подобраны по нагрузочному тесту: рабочие значения не замедляют сервис (25 с против 24 с без лимитов), а слишком тесные замедляют его в 5 раз.

Итоги измерений: образ в 7,8 раза меньше, пересборка после правки кода в 10 раз быстрее (2,2 с против 22,9 с), процесс работает не от root, секреты не лежат в образе, данные переживают пересоздание контейнера БД, фронт не достаёт до БД.
