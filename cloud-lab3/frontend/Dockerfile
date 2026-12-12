# Версия образа зафиксирована.
FROM nginx:1.27.2-alpine

# Конфиг и статика: редко меняющийся конфиг — выше, страница — ниже (порядок под кеш).
COPY nginx.conf /etc/nginx/conf.d/default.conf
COPY index.html /usr/share/nginx/html/index.html

EXPOSE 80

# wget есть в alpine (busybox), curl не нужен.
HEALTHCHECK --interval=10s --timeout=3s --start-period=5s --retries=3 \
  CMD wget -q --spider http://127.0.0.1/ || exit 1
