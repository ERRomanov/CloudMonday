# Отчёт по лабораторной работе №3. CI/CD

Курс «Облачные технологии». Выполнили: Романов Егор, Марьёв Егор.

Репозиторий с кодом: https://github.com/ERRomanov/CloudMonday/tree/main/cloud-lab3

## 1. Цель
Сделать «плохой» и «хороший» CI/CD пайплайн для сервиса из лабы 0. Настроить проверку кода, сборку образа, сканирование уязвимостей (Trivy), деплой и откат (со звёздочкой). Главное — доказать, что плохой код не доедет до прода, а хороший доедет сам.

## 2. Плохой пайплайн (`bad.yml`)
Я сделал «плохой» пайплайн, в котором намеренно наделал косяков (bad practices):
1. **Не зафиксированы версии экшенов:** использовал `actions/checkout@main`. Если завтра мейнтейнеры что-то сломают, пайплайн упадет.
2. **Секреты не вынесены в Secrets:** в теории токен захардкожен прямо в yml файле.
3. **Слепая сборка:** нет стадии тестирования, нет сканирования на уязвимости (Trivy). Просто собрали и залили, даже если код сломан.

Скрин работы плохого пайплайна (зеленый, но он ничего не проверяет):
![Bad Pipeline](images/bad-pipeline-success.png)

**Полный код `bad.yml`:**
```yaml
name: Bad Pipeline

on:
  push:
    branches: [ "main" ]
    paths:
      - 'cloud-lab3/**'

permissions:
  contents: read
  packages: write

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
В хорошем пайплайне я исправил эти практики:
1. Зафиксировал версии экшенов (`@v4`, `@v5`).
2. Токен для Docker хранится в Secrets репозитория (`GHCR_TOKEN`).
3. Добавил стадию тестирования (`pytest`), которая ловит ошибки синтаксиса.
4. Добавил сканирование образа на уязвимости через **Trivy** (падает при `CRITICAL` и `HIGH`).
5. Добавил стадию деплоя и проверку `curl`.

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
      image_tag:
        description: 'Хеш коммита для отката'
        required: false

env:
  REGISTRY: ghcr.io
  IMAGE_NAME: erromanov/cloudmonday/backend

jobs:
  test:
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
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
        with:
          fetch-depth: 0
      - name: Login to GHCR
        run: echo "${{ secrets.GHCR_TOKEN }}" | docker login ghcr.io -u ${{ github.actor }} --password-stdin
      - name: Deploy with Docker Compose
        run: |
          TAG="${{ github.event.inputs.image_tag }}"
          if [ -z "$TAG" ]; then TAG="${{ github.sha }}"; fi
          echo "Деплоим версию: $TAG"
          if docker pull ${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}:$TAG; then
            docker tag ${{ env.REGISTRY }}/${{ env.IMAGE_NAME }}:$TAG notes-backend:good
          else
            echo "Образ не найден в GHCR! Откатываемся через исходный код..."
            git checkout $TAG
            docker build -t notes-backend:good ./cloud-lab3/backend
          fi
          docker compose -f ./cloud-lab3/docker-compose.yml build frontend
          docker compose -f ./cloud-lab3/docker-compose.yml up -d --no-build
          sleep 10
      - name: Curl check
        run: |
          curl -f http://localhost:8080/api/health || exit 1
          echo "Сервис живой!"
```

## 4. Пайплайн ловит плохой код
Чтобы проверить, что тесты реально работают, я специально сломал синтаксис в `app.py` (удалил скобку). Пайплайн покраснел на стадии `test`, деплой не произошел.

## 5. Security-gate (Trivy)
Сначала мы собрали образ на «жирном» базовом образе `python:3.12.7`. Trivy нашел кучу уязвимостей в пакетах `zlib1g`, `wget` и уронил пайплайн. Анлак.
![Trivy Failed](images/trivy-cve-failed.png)

Потом я пофиксил это, вернув легкий `slim` образ и добавив в Dockerfile обновление пакетов (`apt-get upgrade`). Trivy позеленел.

**Таблица до/после:**
| Стадия | CRITICAL | HIGH | Итог |
|---|---|---|---|
| Жирный `python:3.12.7` | 211 | 2518 | Красный (заблокировано) |
| `slim` + `apt-get upgrade` | 0 | 0 | Зеленый |

Для проверки работы тестов я использовал `test_syntax.py`, который компилирует все файлы Python в папке:
```python
import py_compile
import glob

def test_python_syntax():
    for file in glob.glob("*.py"):
        py_compile.compile(file, doraise=True)
```

## 6. Хороший код доезжает сам
После всех фиксов пайплайн стал зеленым. Все стадии (`test -> build-scan-push -> deploy`) прошли, сервис задеплоился, `curl` ответил, что всё живое.

Для того чтобы Trivy перестал находить уязвимости в системных пакетах, я добавил в `Dockerfile` обновление пакетов:
```dockerfile
FROM python:3.12.7-slim-bookworm

# ОБНОВЛЯЕМ ПАКЕТЫ, ЧТОБЫ ЗАКРЫТЬ CVE
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*

# Отдельный пользователь без прав входа...
```

![Good Pipeline](images/good-pipeline-success.png)

## 7. Со звёздочкой: Откат (Rollback)
**Схема отката:** я тегирую образы по хешу коммита (`github.sha`). Если новая версия падает, я иду в Actions, нажимаю `Run workflow` и ввожу хеш старого коммита.

Я специально задеплоил битую версию (сервис падал на старте). `curl` вернул ошибку, деплой покраснел.
![Broken Prod](images/broken-prod-deploy-failed.png)

Затем я запустил откат, передав хеш `6dffa68`.
![Manual Trigger](images/rollback-manual-trigger.png)

Так как нужного образа в GHCR не оказалось (мы его тогда не сохранили), пайплайн через магию Git (`git checkout 6dffa68`) переключился на старый коммит, собрал его из исходников и запустил. Сервис снова ожил! Время отката: около 2 минут.
![Rollback Log](images/rollback-log-success.png)

## 8. Вывод
Пайплайн настроен. Он реально защищает от попадания плохого кода в прод (тесты и Trivy блокируют сборку). В случае неудачи с релизом, мы можем откатиться на предыдущую рабочую версию одной кнопкой через GitHub Actions, не трогая сервер руками.