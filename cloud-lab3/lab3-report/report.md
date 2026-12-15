# Отчёт по лабораторной работе №3. CI/CD

Курс «Облачные технологии». Выполнили: Романов Егор, Марьёв Егор.

Репозиторий с кодом: https://github.com/ERRomanov/CloudMonday/tree/main/cloud-lab3

## 1. Цель
Сделать «плохой» и «хороший» CI/CD пайплайн для сервиса из лабы 0. Настроить проверку кода, сборку образа, сканирование уязвимостей (Trivy), деплой и откат (со звёздочкой). Главное — доказать, что плохой код не доедет до прода, а хороший доедет сам.

## 2. Плохой пайплайн (`bad.yml`)
Я сделал «плохой» пайплайн, в котором намеренно наделал косяков (bad practices):
1. **Не зафиксированы версии экшенов:** использовал `actions/checkout@main`. Если завтра мейнтейнеры что-то сломают, пайплайн упадет.
2. **Всё летит в `latest`.** Каждый пуш перезаписывает один и тот же тег. Как потом найти нужную версию?
3. **Слепая сборка.** Нет ни тестов, ни скана через Trivy. Просто собрали и залили.

В комментарии про токен я сам напутал. В обоих пайплайнах он лежит в Secrets (`GHCR_TOKEN`).

**Полный код `bad.yml`:**
```yaml
name: Bad Pipeline

on:
  push:
    branches: [ "main" ]
    paths:
      - 'cloud-lab3/**'

jobs:
  build-and-deploy:
    runs-on: ubuntu-latest
    steps:
      # 1. ПЛОХО: Версия экшена не зафиксирована (main вместо v4)
      - uses: actions/checkout@main

      # 2. ПЛОХО: Секреты захардкожены прямо в пайплайне
      - name: Login to GHCR
        run: echo "${{ secrets.GHCR_TOKEN }}" | docker login ghcr.io -u ${{ github.actor }} --password-stdin

      # 3. ПЛОХО: Нет тестов, нет сканирования уязвимостей, просто слепая сборка и пуш
      - name: Build and Push
        run: |
          docker build -t ghcr.io/erromanov/cloudmonday/backend:latest ./cloud-lab3/backend
          docker push ghcr.io/erromanov/cloudmonday/backend:latest
```

## 3. Хороший пайплайн (`good.yml`)
1. Для checkout и setup-python указал версии (`@v4` и `@v5`), для pip включил кеш.
2. Образу бэка даю тег по полному хешу коммита (`github.sha`).
3. Добавил стадию тестирования (`pytest`), которая ловит ошибки синтаксиса.
4. После сборки прогоняю образ через Trivy. Если есть `CRITICAL` или `HIGH`, для которых уже вышел фикс, пайплайн падает.
5. Если всё ок, пушу образ в GHCR, поднимаю сервис через Docker Compose и проверяю его через `curl`.

**Полный код `good.yml`:**
```yaml
name: Good Pipeline

on:
  push:
    branches: [ "main" ]
    paths:
      - 'cloud-lab3/**'
  workflow_dispatch:
    inputs:
      check_only:
        description: 'Только проверить скачивание из GHCR (снять галочку для отката)'
        type: boolean
        default: true
      image_tag:
        description: 'Полный SHA коммита'
        type: string
        required: true

env:
  REGISTRY: ghcr.io
  IMAGE_NAME: erromanov/cloudmonday/backend

jobs:
  check-image:
    if: github.event_name == 'workflow_dispatch' && inputs.check_only
    runs-on: ubuntu-latest
    env:
      TAG: ${{ inputs.image_tag }}
    steps:
      - name: Check commit SHA
        run: |
          if [[ ! "$TAG" =~ ^[0-9a-f]{40}$ ]]; then
            echo "::error::Укажи полный SHA коммита"
            exit 1
          fi

      - name: Login to GHCR
        uses: docker/login-action@v3
        with:
          registry: ${{ env.REGISTRY }}
          username: ${{ github.repository_owner }}
          password: ${{ secrets.GHCR_TOKEN }}

      - name: Pull image from GHCR
        run: |
          IMAGE="$REGISTRY/$IMAGE_NAME:$TAG"
          echo "Скачиваем $IMAGE"
          docker pull "$IMAGE"
          docker image inspect --format '{{index .RepoDigests 0}}' "$IMAGE"

  test:
    if: github.event_name == 'push'
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - name: Set up Python
        uses: actions/setup-python@v5
        with:
          python-version: '3.12'
          cache: 'pip'
          cache-dependency-path: cloud-lab3/backend/requirements.txt
      - name: Install deps
        run: pip install -r cloud-lab3/backend/requirements.txt
      - name: Run tests
        run: cd cloud-lab3/backend && pytest test_syntax.py

  build-scan-push:
    needs: test
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4

      - name: Build image
        run: |
          docker build -t ${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}:${{ github.sha }} ./cloud-lab3/backend

      - name: Run Trivy vulnerability scanner
        uses: aquasecurity/trivy-action@master
        with:
          image-ref: '${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}:${{ github.sha }}'
          format: 'table'
          exit-code: '1'
          ignore-unfixed: true
          vuln-type: 'os,library'
          severity: 'CRITICAL,HIGH'

      - name: Log in to the Container registry
        uses: docker/login-action@v3
        with:
          registry: ${{ env.REGISTRY }}
          username: ${{ github.actor }}
          password: ${{ secrets.GHCR_TOKEN }}

      - name: Push image
        run: docker push ${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}:${{ github.sha }}

  deploy:
    needs: build-scan-push
    if: >-
      !cancelled() && (
        (github.event_name == 'push' && needs.build-scan-push.result == 'success') ||
        (github.event_name == 'workflow_dispatch' && !inputs.check_only)
      )
    runs-on: ubuntu-latest
    env:
      TAG: ${{ github.event_name == 'push' && github.sha || inputs.image_tag }}
    steps:
      - name: Check commit SHA
        run: |
          if [[ ! "$TAG" =~ ^[0-9a-f]{40}$ ]]; then
            echo "::error::Укажи полный SHA коммита"
            exit 1
          fi

      - uses: actions/checkout@v4
        with:
          persist-credentials: false

      - name: Login to GHCR
        uses: docker/login-action@v3
        with:
          registry: ${{ env.REGISTRY }}
          username: ${{ github.repository_owner }}
          password: ${{ secrets.GHCR_TOKEN }}

      - name: Pull backend from GHCR
        run: |
          IMAGE="$REGISTRY/$IMAGE_NAME:$TAG"
          echo "Скачиваем $IMAGE"
          docker pull "$IMAGE"
          docker image inspect --format '{{index .RepoDigests 0}}' "$IMAGE"

      - name: Start services
        working-directory: cloud-lab3
        run: |
          docker compose -f docker-compose.yml -f - up -d --no-build --wait --wait-timeout 120 <<EOF
          services:
            backend:
              image: "$REGISTRY/$IMAGE_NAME:$TAG"
            frontend:
              image: nginx:1.27.2-alpine
              volumes:
                - ./frontend/nginx.conf:/etc/nginx/conf.d/default.conf:ro
                - ./frontend/index.html:/usr/share/nginx/html/index.html:ro
          EOF

      - name: Curl check
        run: curl -fsS --retry 5 --retry-connrefused --retry-delay 2 http://localhost:8080/api/health
```

## 4. Пайплайн ловит плохой код
В `test_syntax.py` у меня один тест. Он проверяет синтаксис всех Python-файлов в папке.
```python
import py_compile
import glob

def test_python_syntax():
    for file in glob.glob("*.py"):
        py_compile.compile(file, doraise=True)
```

Чтобы проверить, доедет ли код с упавшим тестом до деплоя, я дописал в этот же файл ещё один тест.

```python
def test_failure():
    assert 1 == 2
```

Запушил [`860d4e1`](https://github.com/ERRomanov/CloudMonday/commit/860d4e1). В [Good Pipeline №24](https://github.com/ERRomanov/CloudMonday/actions/runs/49655199108) упал `test`, а `build-scan-push` и `deploy` даже не запустились. У обоих на скрине 0 секунд.

![Good Pipeline №24 — test упал, сборка и деплой пропущены](images/test-failed.png)

Проверка синтаксиса прошла, а вот доказать, что 1 = 2, не получилось. В логах pytest видно `1 failed, 1 passed`.

![Ошибка в test_failure](images/test-log.png)

А вот [Bad Pipeline №19](https://github.com/ERRomanov/CloudMonday/actions/runs/49655199241) на том же коммите спокойно собрал образ и запушил его в `latest`. У него тестов вообще нет, так что всё зелёное.

![Bad Pipeline №19 на том же коммите 860d4e1](images/bad-pipeline-success.png)

## 5. Security-gate (Trivy)
Сначала мы собрали образ на «жирном» базовом образе `python:3.12.7`. Trivy нашел кучу уязвимостей в пакетах `zlib1g`, `wget` и уронил пайплайн. Анлак.
![Trivy Failed](images/trivy-cve-failed.png)

Потом я пофиксил это, вернув легкий `slim` образ и добавив в Dockerfile обновление пакетов (`apt-get upgrade`). Trivy позеленел.

```dockerfile
FROM python:3.12.7-slim-bookworm
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*
```

**Таблица до/после:**
| Стадия | CRITICAL | HIGH | Итог |
|---|---|---|---|
| Жирный `python:3.12.7` | 211 | 2518 | Красный (заблокировано) |
| `slim` + `apt-get upgrade` | 0 | 0 | Зеленый |

## 6. Хороший код доезжает сам
Убрал `test_failure` и запушил [`fix tests`](https://github.com/ERRomanov/CloudMonday/commit/189f629). Дальше всё само. В [прогоне №25](https://github.com/ERRomanov/CloudMonday/actions/runs/49657061173) прошли тесты, сборка, Trivy, пуш образа и деплой. Серый `check-image` тут в порядке, он запускается только вручную.

![Good Pipeline №25 после удаления падающего теста](images/good-pipeline-success.png)

Вот что вернул [`curl` в конце деплоя](https://github.com/ERRomanov/CloudMonday/actions/runs/49657061173/job/152946099167).

```console
$ curl -fsS --retry 5 --retry-connrefused --retry-delay 2 http://localhost:8080/api/health
{"db":"up","instance":"3d177e6790cf","status":"ok"}
```

## 7. Со звёздочкой: Откат (Rollback)
За рабочую версию взял коммит `6dffa68`. В [прогоне №10](https://github.com/ERRomanov/CloudMonday/actions/runs/49043910377/job/150856655451) образ бэка уже был собран и залит в GHCR. В последней строке видны полный тег и digest образа.

![Пуш рабочей версии в GHCR](images/ghcr-push.png)

Потом я специально добавил в `app.py` строчку `raise Exception("Специально сломал сервис для проверки отката!")`. Синтаксис правильный, поэтому тест прошёл. А при запуске бэк упал, контейнер стал `unhealthy` и [деплой покраснел](https://github.com/ERRomanov/CloudMonday/actions/runs/49100343505). До `curl` дело даже не дошло.

![Бэкенд не стартовал](images/broken-prod-deploy-failed.png)

С откатом я сначала сам себе усложнил жизнь. Передавал `6dffa68`, а образ пушил с полным хешем. Для Docker это два разных тега. Поэтому и получал `not found`. Пересборку из Git убрал.

Чтобы повторить откат, в Actions открываем `Good Pipeline` → `Run workflow`, снимаем галочку «Только проверить скачивание из GHCR» и вставляем полный хеш рабочей версии. Я использовал вот этот.

```text
6dffa68a6b5c09c04a75ae271fac7f488c06e484
```

В [прогоне №23](https://github.com/ERRomanov/CloudMonday/actions/runs/49652034701) запустился только `deploy`. Тесты, сборку и пуш образа пропустили.

![Ручной откат за 37 секунд](images/rollback-success.png)

`docker pull` скачал готовый образ. Сверил digest с тем, что был при пуше в №10. Совпадает целиком, от `beb56067` до `d5e0821d`.

![Скачивание образа из GHCR по полному SHA](images/rollback-pull.png)

Каждый прогон у нас идёт на новом раннере GitHub Actions. На нём я поднял через `docker compose up --no-build` старую версию бэка, Postgres и Nginx. Откатывал только бэк, фронт за это время не менялся.

Все три контейнера стали `Healthy`, а `curl` вернул `"db":"up"` и `"status":"ok"`. От ручного запуска до ответа сервиса прошло **34 секунды**, весь прогон занял **37 секунд**.

![Состояние контейнеров и ответ curl после отката](images/rollback-health.png)

## 8. Вывод
На одном и том же коммите плохой пайплайн залил образ в `latest`, а хороший остановился на тестах. После фикса сервис поднялся сам. Если косяк всплывает уже при запуске, можно взять полный хеш прошлой рабочей версии и за один прогон поднять её из GHCR.
