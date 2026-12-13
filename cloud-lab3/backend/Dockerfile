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

# ОБНОВЛЯЕМ ПАКЕТЫ, ЧТОБЫ ЗАКРЫТЬ CVE (как требует лаба)
RUN apt-get update && apt-get upgrade -y && rm -rf /var/lib/apt/lists/*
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
