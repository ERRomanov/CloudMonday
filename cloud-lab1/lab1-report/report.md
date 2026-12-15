# Отчёт по лабораторной работе №1

Курс «Облачные технологии». Выполнили: Романов Егор, Марьёв Егор.

**nginx как точка входа и балансировщик перед сервисом «Заметки»**

## 1. Цель

Сделать из nginx точку входа и балансировщик перед сервисом из лабы 0 и добиться отказоустойчивости: сайт должен продолжать отвечать, когда один из двух бэкендов упал.

## 2. Репозиторий с кодом

Ссылка: https://github.com/ERRomanov/CloudMonday/tree/main/cloud-lab1
## 3. Архитектура

```
                       +--------------+      +--------------+
 браузер --HTTPS-->    |              | ---> | backend-1    | :5001 -+
 (80 -> 301 -> 443)    |    nginx     |      +--------------+        +--> PostgreSQL
                       | статика, TLS | ---> +--------------+        |
                       | балансировка |      | backend-2    | :5002 -+
                       +--------------+      +--------------+
```

Бэкенд - Flask-приложение из лабы 0. Его две копии запускаются на портах 5001 и 5002 с разными идентификаторами (`INSTANCE_ID`). Каждый ответ содержит заголовок `X-Instance-Id`, а `/api/health` возвращает поле `instance`, поэтому видно, какая копия ответила.

| Требование | Как выполнено в `nginx.conf` |
|------------|------------------------------|
| HTTPS с самоподписанным сертификатом | `listen 443 ssl`, `ssl_certificate`, `ssl_certificate_key` |
| HTTP (80) → HTTPS (443) | `return 301 https://$host$request_uri;` |
| Статику отдаёт nginx, `/api` проксируется | `root frontend;`, `location /api/ { proxy_pass http://backend_pool; }` |
| Балансировка между двумя копиями | `upstream backend_pool` с серверами :5001 и :5002 |
| Отказоустойчивость | `max_fails=1 fail_timeout=5s`, `proxy_next_upstream`, `proxy_connect_timeout 1s` |
| `alias` | `location /docs/ { alias docs/; }` |
| Виртуальные хосты | `server_name lab.local`, `second.local`, `default_server` для чужих имён |
| Ограничение частоты | `limit_req_zone ... rate=5r/s`, `limit_req zone=api burst=10 nodelay`, статус 429 |
| Своя 404 (и 50x) | `error_page 404 /404.html;`, `error_page 500 502 503 504 /50x.html;` |
| `/admin` под паролем | `auth_basic` + `auth_basic_user_file htpasswd` |

## 4. Конфигурация nginx

Файл `nginx/nginx.conf` целиком:

```nginx
# Лаба 1. nginx как точка входа и балансировщик перед сервисом «Заметки».
#
# Запуск (из корня лабы):
#   nginx -p "$PWD/" -c nginx/nginx.conf -e logs/error.log
#
# Относительные пути:
#   root / alias / error_page / логи  - от каталога, заданного ключом -p (корень лабы);
#   ssl_certificate / htpasswd / include - от каталога этого файла (nginx/).

worker_processes 1;
pid run/nginx.pid;
error_log logs/error.log warn;

events {
    worker_connections 1024;
}

http {
    include       mime.types;
    default_type  application/octet-stream;
    charset       utf-8;
    sendfile      on;
    server_tokens off;

    # Временные файлы держим внутри проекта (так конфиг переносим между ОС).
    client_body_temp_path run/client_body;
    proxy_temp_path       run/proxy;
    fastcgi_temp_path     run/fastcgi;
    uwsgi_temp_path       run/uwsgi;
    scgi_temp_path        run/scgi;

    # В лог пишем, какой бэкенд обработал запрос: видно балансировку.
    log_format main '$remote_addr [$time_local] $host "$request" $status '
                    'upstream=$upstream_addr instance=$upstream_http_x_instance_id';
    access_log logs/access.log main;

    # ---------------------------------------------------------------
    # Ограничение частоты запросов: 5 запросов/сек с одного IP,
    # всплеск до 10 запросов, дальше - ответ 429.
    # ---------------------------------------------------------------
    limit_req_zone $binary_remote_addr zone=api:10m rate=5r/s;
    limit_req_status 429;

    # ---------------------------------------------------------------
    # Балансировка: два экземпляра бэкенда на разных портах.
    # Если экземпляр не отвечает, nginx 5 секунд не шлёт ему запросы.
    # ---------------------------------------------------------------
    upstream backend_pool {
        server 127.0.0.1:5001 max_fails=1 fail_timeout=5s;
        server 127.0.0.1:5002 max_fails=1 fail_timeout=5s;
    }

    # ---------------------------------------------------------------
    # HTTP (80): всё перенаправляем на HTTPS.
    # ---------------------------------------------------------------
    server {
        listen 80 default_server;
        server_name _;
        return 301 https://$host$request_uri;
    }

    # ---------------------------------------------------------------
    # HTTPS: сервер по умолчанию. Сюда попадают запросы с чужим Host:
    # ничего из наших проектов он не отдаёт.
    # ---------------------------------------------------------------
    server {
        listen 443 ssl default_server;
        server_name _;

        ssl_certificate     certs/server.crt;
        ssl_certificate_key certs/server.key;

        default_type text/plain;
        return 404 "Unknown host\n";
    }

    # ---------------------------------------------------------------
    # Виртуальный хост 1: основной проект (фронт + API).
    # ---------------------------------------------------------------
    server {
        listen 443 ssl;
        server_name lab.local;

        ssl_certificate     certs/server.crt;
        ssl_certificate_key certs/server.key;
        ssl_protocols       TLSv1.2 TLSv1.3;

        add_header X-Content-Type-Options nosniff always;

        # Статику фронтенда отдаёт сам nginx.
        root  frontend;
        index index.html;

        # Свои страницы ошибок.
        error_page 404 /404.html;
        error_page 500 502 503 504 /50x.html;
        location = /404.html { root errors; internal; }
        location = /50x.html { root errors; internal; }

        location / {
            try_files $uri $uri/ =404;
        }

        # /api -> один из двух бэкендов.
        location /api/ {
            limit_req zone=api burst=10 nodelay;

            proxy_pass http://backend_pool;
            proxy_set_header Host              $host;
            proxy_set_header X-Real-IP         $remote_addr;
            proxy_set_header X-Forwarded-For   $proxy_add_x_forwarded_for;
            proxy_set_header X-Forwarded-Proto $scheme;

            # Отказоустойчивость: упавший экземпляр быстро отсекается,
            # запрос повторяется на соседнем.
            proxy_connect_timeout 1s;
            proxy_next_upstream error timeout http_502 http_503 http_504;
            proxy_next_upstream_tries 2;

            add_header X-Upstream $upstream_addr always;
        }

        # alias: URL /docs/ отдаётся из отдельной папки docs/.
        location = /docs { return 301 /docs/; }
        location /docs/ {
            alias docs/;
            index index.html;
        }

        # /admin закрыт базовой авторизацией.
        location = /admin { return 301 /admin/; }
        location /admin/ {
            auth_basic           "Admin area";
            auth_basic_user_file htpasswd;
            alias admin/;
            index index.html;
        }
    }

    # ---------------------------------------------------------------
    # Виртуальный хост 2: второй «проект» - просто статика.
    # ---------------------------------------------------------------
    server {
        listen 443 ssl;
        server_name second.local;

        ssl_certificate     certs/server.crt;
        ssl_certificate_key certs/server.key;
        ssl_protocols       TLSv1.2 TLSv1.3;

        root  second;
        index index.html;

        error_page 404 /404.html;
        location = /404.html { root errors; internal; }

        location / {
            try_files $uri $uri/ =404;
        }
    }
}
```

## 5. Процесс настройки

1. Сгенерирован самоподписанный сертификат для `lab.local`, `second.local` и `localhost` (скрипт `gen-cert.sh`, команда `openssl req -x509`).
2. Создан файл паролей для `/admin` командой `htpasswd -cbm nginx/htpasswd admin ПАРОЛЬ` (хеш в формате apr1, подходит и для nginx на Windows).
3. В файл hosts добавлена строка `127.0.0.1 lab.local second.local`.
4. Запущены две копии бэкенда на портах 5001 и 5002 (`./start-backends.sh`).
5. Запущен nginx из корня лабы; пути в конфиге считаются от ключа `-p`:

![Рис. 1. Запуск nginx с конфигом лабы (PowerShell); окно остаётся открытым, пока nginx работает](images/nginx-start.png)

*Рис. 1. Запуск nginx с конфигом лабы (PowerShell); окно остаётся открытым, пока nginx работает*

Проверка конфигурации (ключ `-t`):

![Рис. 2. nginx -t: синтаксис конфига корректен](images/nginx-t.png)

*Рис. 2. nginx -t: синтаксис конфига корректен*

## 6. Скрипт проверок `check.sh`

Скрипт проверяет каждый пункт задания и в конце печатает итог. Исходный код:

```bash
#!/usr/bin/env bash
# Проверки лабы 1. Каждый пункт задания проверяется отдельно, в конце - итог.
# Запуск:  ./check.sh | tee check-output.txt
#
# Предусловия: запущены оба бэкенда (./start-backends.sh) и nginx (sudo ./start-nginx.sh).
# Имена lab.local и second.local подставляются через curl --resolve, поэтому
# править файл hosts для этого скрипта не нужно.
cd "$(dirname "$0")"

HOST=lab.local
OTHER=second.local
FOREIGN=evil.example
ADMIN_USER=admin
ADMIN_PASS=lab1pass

# curl: -k (самоподписанный сертификат), без системного прокси, имена -> 127.0.0.1
c() {
  curl -sk --noproxy '*' \
    --resolve "$HOST:80:127.0.0.1"  --resolve "$HOST:443:127.0.0.1" \
    --resolve "$OTHER:443:127.0.0.1" --resolve "$FOREIGN:443:127.0.0.1" "$@"
}

PASS=0; FAIL=0
ok()   { echo "  [PASS] $1"; PASS=$((PASS + 1)); }
bad()  { echo "  [FAIL] $1"; FAIL=$((FAIL + 1)); }
check() { if [ "$1" = "1" ]; then ok "$2"; else bad "$2"; fi; }
instance() { c -D - -o /dev/null "$1" | tr -d '\r' | awk -F': ' 'tolower($1)=="x-instance-id"{print $2}'; }
# probe URL -> "КОД ИДЕНТИФИКАТОР" одним запросом (чтобы не расходовать лимит запросов)
probe() { c -D - -o /dev/null -w 'CODE=%{http_code}\n' "$1" | tr -d '\r' | awk -F': ' 'tolower($1)=="x-instance-id"{i=$2} /^CODE=/{sub("CODE=","");c=$0} END{print c, i}'; }
title() { echo; echo "=== $1"; }

# ---------------------------------------------------------------------------
title "1. HTTP -> HTTPS: редирект 301"
echo "\$ curl -I http://$HOST/api/health?x=1"
c -sI "http://$HOST/api/health?x=1" | tr -d '\r' | grep -E "^HTTP|^Location"
code=$(c -o /dev/null -w '%{http_code}' "http://$HOST/")
loc=$(c -o /dev/null -w '%{redirect_url}' "http://$HOST/api/health?x=1")
check "$([ "$code" = 301 ] && echo 1)" "HTTP отвечает 301 (получено $code)"
check "$([ "$loc" = "https://$HOST/api/health?x=1" ] && echo 1)" "Location ведёт на https и сохраняет путь и параметры ($loc)"

# ---------------------------------------------------------------------------
title "2. Балансировка: запросы чередуются между двумя экземплярами"
echo "\$ for i in 1..6; do curl -k https://$HOST/api/health; done  (заголовок X-Instance-Id)"
seen=""
for i in 1 2 3 4 5 6; do
  inst=$(instance "https://$HOST/api/health")
  echo "  запрос $i -> $inst"
  seen="$seen $inst"
done
echo "  тело ответа: $(c "https://$HOST/api/health")"
check "$(echo "$seen" | grep -q backend-1 && echo "$seen" | grep -q backend-2 && echo 1)" "ответили оба экземпляра (backend-1 и backend-2)"

# ---------------------------------------------------------------------------
title "3. Отказоустойчивость: гасим backend-2, сайт продолжает отвечать"
sleep 2
./stop-backends.sh 2
sleep 1
echo "\$ for i in 1..8; do curl -k https://$HOST/api/health; done"
codes=""; seen=""
for i in 1 2 3 4 5 6 7 8; do
  read -r code inst <<< "$(probe "https://$HOST/api/health")"
  echo "  запрос $i -> HTTP $code, ответил $inst"
  codes="$codes $code"; seen="$seen $inst"
done
check "$([ -z "$(echo "$codes" | tr ' ' '\n' | grep -v -x -e 200 -e '')" ] && echo 1)" "все ответы 200 при одном упавшем бэкенде"
check "$(echo "$seen" | grep -q backend-2 || echo 1)" "трафик ушёл только на живой backend-1"
sleep 2
echo "  записи на сайте при упавшем backend-2 тоже работают:"
code=$(c -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' -d '{"text":"запись при упавшем бэкенде"}' "https://$HOST/api/notes")
check "$([ "$code" = 201 ] && echo 1)" "POST /api/notes -> $code"

echo "  поднимаем backend-2 обратно"
./start-backends.sh 2 > /dev/null
sleep 6   # fail_timeout=5s: после него nginx снова начинает слать запросы на backend-2
seen=""
for i in 1 2 3 4 5 6; do seen="$seen $(instance "https://$HOST/api/health")"; done
check "$(echo "$seen" | grep -q backend-2 && echo 1)" "backend-2 снова получает трафик после восстановления"

# ---------------------------------------------------------------------------
title "4. /admin закрыт базовой авторизацией"
echo "\$ curl https://$HOST/admin/"
code=$(c -o /dev/null -w '%{http_code}' "https://$HOST/admin/")
check "$([ "$code" = 401 ] && echo 1)" "без пароля -> $code"
code=$(c -o /dev/null -w '%{http_code}' -u "$ADMIN_USER:wrong" "https://$HOST/admin/")
check "$([ "$code" = 401 ] && echo 1)" "с неверным паролем -> $code"
code=$(c -o /dev/null -w '%{http_code}' -u "$ADMIN_USER:$ADMIN_PASS" "https://$HOST/admin/")
check "$([ "$code" = 200 ] && echo 1)" "с верным паролем -> $code"

# ---------------------------------------------------------------------------
title "5. Ограничение частоты: флуд на /api упирается в 429"
sleep 3   # даём «ведру» limit_req наполниться
echo "\$ 60 запросов подряд на https://$HOST/api/health"
stats=$(for i in $(seq 1 60); do c -o /dev/null -w '%{http_code}\n' "https://$HOST/api/health"; done | sort | uniq -c)
echo "$stats" | sed 's/^/  /'
n429=$(echo "$stats" | awk '$2==429{print $1}')
check "$([ "${n429:-0}" -gt 0 ] && echo 1)" "получено ответов 429: ${n429:-0}"
sleep 3

# ---------------------------------------------------------------------------
title "6. Виртуальные хосты: каждый домен отдаёт только свой проект"
body=$(c "https://$HOST/")
check "$(echo "$body" | grep -q 'Заметки' && ! echo "$body" | grep -q SECOND-PROJECT-MARKER && echo 1)" "Host: $HOST -> основной проект, без чужого содержимого"
body=$(c "https://$OTHER/")
check "$(echo "$body" | grep -q SECOND-PROJECT-MARKER && ! echo "$body" | grep -q 'Заметки' && echo 1)" "Host: $OTHER -> второй проект, без содержимого основного"
code=$(c -o /dev/null -w '%{http_code}' "https://$OTHER/api/health")
check "$([ "$code" = 404 ] && echo 1)" "у $OTHER нет API ($code), чужие маршруты не доступны"
body=$(c -w ' [HTTP %{http_code}]' "https://$FOREIGN/")
echo "  Host: $FOREIGN -> $(echo "$body" | tr '\n' ' ')"
check "$(echo "$body" | grep -q 'HTTP 404' && ! echo "$body" | grep -q -e 'Заметки' -e SECOND-PROJECT-MARKER && echo 1)" "чужой Host -> 404, ни один из проектов не отдан"

# ---------------------------------------------------------------------------
title "7. Своя страница 404"
echo "\$ curl https://$HOST/no-such-page"
body=$(c -w ' [HTTP %{http_code}]' "https://$HOST/no-such-page")
check "$(echo "$body" | grep -q 'HTTP 404' && echo "$body" | grep -q 'Страница не найдена' && echo 1)" "несуществующая страница -> наша 404, а не стандартная nginx"

# ---------------------------------------------------------------------------
title "8. alias: /docs/ отдаётся из отдельной папки docs/"
body=$(c "https://$HOST/docs/")
check "$(echo "$body" | grep -q DOCS-MARKER && echo 1)" "https://$HOST/docs/ -> содержимое папки docs/"

# ---------------------------------------------------------------------------
title "9. (по желанию) Оба бэкенда упали -> своя страница 50x"
./stop-backends.sh > /dev/null
sleep 1
body=$(c -w ' [HTTP %{http_code}]' "https://$HOST/api/health")
echo "  ответ: $(echo "$body" | grep -o -E 'Сервис временно недоступен|\[HTTP [0-9]+\]' | paste -sd' ')"
check "$(echo "$body" | grep -q 'Сервис временно недоступен' && echo 1)" "вместо стандартной ошибки nginx показана наша страница 50x"
./start-backends.sh > /dev/null
sleep 6

# ---------------------------------------------------------------------------
echo
echo "=============================================="
echo "Итого: PASS=$PASS, FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
```

## 7. Вывод проверок

Запуск в Git Bash: `./check.sh`. Итог: все 18 проверок пройдены (`PASS=18, FAIL=0`).

![Рис. 3. Вывод check.sh: редирект 301, чередование backend-1 и backend-2, 200 при упавшем backend-2, 401 на /admin, 429 при флуде, разведение виртуальных хостов, своя 404 и 50x](images/check-output.png)

*Рис. 3. Вывод check.sh: редирект 301, чередование backend-1 и backend-2, 200 при упавшем backend-2, 401 на /admin, 429 при флуде, разведение виртуальных хостов, своя 404 и 50x*

## 8. Скриншоты

### Балансировка

Основная страница по HTTPS (`https://lab.local`). Строка статуса показывает, какой экземпляр бэкенда ответил; она обновляется каждые 3 секунды. На двух снимках ответили разные экземпляры, то есть запросы действительно распределяются между обоими бэкендами.

![Рис. 4. Ответил backend-2](images/main-backend-2.png)

*Рис. 4. Ответил backend-2*

![Рис. 5. Чуть позже ответил backend-1](images/main-backend-1.png)

*Рис. 5. Чуть позже ответил backend-1*

### Отказоустойчивость

Справа в окне терминала видно, какой бэкенд остановлен. Когда остановлен backend-2, сайт продолжает работать, а отвечает backend-1:

![Рис. 6. backend-2 остановлен: страница работает, ответил backend-1](images/failover-backend-1.png)

*Рис. 6. backend-2 остановлен: страница работает, ответил backend-1*

И наоборот: backend-2 запущен снова, а остановлен backend-1. Сайт по-прежнему работает, теперь отвечает backend-2:

![Рис. 7. backend-1 остановлен: страница работает, ответил backend-2](images/failover-backend-2.png)

*Рис. 7. backend-1 остановлен: страница работает, ответил backend-2*

### Оба бэкенда остановлены

nginx продолжает отдавать страницу, а запросы к API завершаются ошибкой, которую страница показывает как «Бэкенд недоступен»:

![Рис. 8. Оба бэкенда остановлены: страница «Бэкенд недоступен»](images/both-down.png)

*Рис. 8. Оба бэкенда остановлены: страница «Бэкенд недоступен»*

При прямом обращении к API пользователь видит нашу страницу 50x вместо стандартной ошибки nginx:

![Рис. 9. https://lab.local/api/health при остановленных бэкендах: своя страница 50x](images/page-50x.png)

*Рис. 9. https://lab.local/api/health при остановленных бэкендах: своя страница 50x*

### alias, админка, виртуальные хосты, 404

![Рис. 10. /docs/ (alias на папку docs/)](images/docs.png)

*Рис. 10. /docs/ (alias на папку docs/)*

![Рис. 11. /admin/ после ввода логина и пароля](images/admin.png)

*Рис. 11. /admin/ после ввода логина и пароля*

![Рис. 12. Второй виртуальный хост second.local](images/second-host.png)

*Рис. 12. Второй виртуальный хост second.local*

![Рис. 13. Своя страница 404](images/page-404.png)

*Рис. 13. Своя страница 404*

Без логина и пароля `/admin/` отвечает 401 (проверка 4 в выводе check.sh на рис. 3): браузер в таком случае показывает системное окно ввода пароля.

## 9. Вывод

nginx настроен как единая точка входа: принудительный HTTPS, статика фронтенда, балансировка `/api` между двумя копиями бэкенда, ограничение частоты запросов, виртуальные хосты, `alias`, свои страницы 404 и 50x, базовая авторизация для `/admin`. Главный результат достигнут: при остановке любого из двух бэкендов сайт продолжает отвечать с кодом 200, запросы автоматически уходят на живой экземпляр, а после восстановления упавшая копия снова получает трафик. Все пункты подтверждены скриптом `check.sh` (18 из 18).

# Отчёт по практическому заданию («со звёздочкой»)
## Аудит безопасности веб-сервера Nginx и WordPress

**Объект:** `https://bigwood.ru/`  
**Периметр:** Nginx за DDoS-Guard, CMS WordPress  
**Инструменты:** `ffuf`, `curl` (Windows PowerShell), анализ HTTP-заголовков  
**Задача:** выявить не менее трёх уязвимостей или небезопасных конфигураций, подтвердить доказательствами и дать рекомендации.

---

## 1. Краткое резюме (Executive Summary)

Ресурс работает на **WordPress** (`X-Redirect-By: WordPress`, каталоги `wp-admin` / `wp-content` / `wp-includes`, `xmlrpc.php`, sitemap Yoast SEO) за **DDoS-Guard** (`Server: ddos-guard`, cookies `__ddg*`). Версия Nginx скрыта.

Выявлено **7 находок** уровня Info/Low/Medium:
1. Раскрытие структуры и стека через `robots.txt`.
2. Wildcard/self-redirect `301` на несуществующие пути (шум сканеров и петля на `/render/...`).
3. Публично доступная `wp-login.php` (`/login` → `/wp-login.php`).
4. Анонимно доступный `wp-admin/admin-ajax.php` (явно разрешён в `robots.txt`).
5. Наличие служебных эндпоинтов `phpmyadmin`, `server-status`, `xmlrpc.php` (`403`, но обработчики подтверждены).
6. Неполные security-заголовки и раскрытие инфраструктуры (`Server`, `X-Redirect-By`, IP в `__ddg9_`, урезанная CSP).
7. Текст `401` REST API раскрывает защитный плагин `DRA`.

Отрицательные результаты: SSRF/open-redirect через `/render/` не подтверждены; перечисление пользователей через REST API закрыто (`401`, плагин DRA).

---

## 2. Методика

1. **Фаззинг директорий:** `ffuf` со словарём `common.txt` (4752 пути) по `https://bigwood.ru/FUZZ`.
2. **Калибровка и фильтрация шума:** повторный прогон с `Calibration: true` и `Filter: Response status: 301`.
3. **Ручная верификация:** `curl -I` / `curl -X POST` по `/login`, `/admin`, `/dashboard`, `/render/...`, `/wp-admin/admin-ajax.php`.
4. **Проверка REST API и служебных файлов:** `/wp-json/...`, `robots.txt`, `xmlrpc.php`, `phpmyadmin`, `server-status`.
5. **Аудит заголовков:** `CSP`, `HSTS`, `X-Frame-Options`, `X-Content-Type-Options`, `Referrer-Policy`, `Server`.

---

## 3. Результаты сканирования `ffuf`

### 3.1. Первичный прогон (текстовый вывод)

Команда: `ffuf` по `https://bigwood.ru/FUZZ` (`common.txt`, 4752 запроса, ~49 req/sec, 0 ошибок).  
Почти все ответы — `301, Size: 0` (признак wildcard-редиректа / catch-all).

```text
.well-known/ni          [Status: 301, Size: 0, Words: 1, Lines: 1, Duration: 736ms]
0                       [Status: 301, Size: 0, Words: 1, Lines: 1, Duration: 739ms]
admin                   [Status: 302, Size: 0, Words: 1, Lines: 1, Duration: 858ms]
dashboard               [Status: 302, Size: 0, Words: 1, Lines: 1, Duration: 786ms]
favicon.ico             [Status: 302, Size: 0, Words: 1, Lines: 1, Duration: 1114ms]
login                   [Status: 302, Size: 0, Words: 1, Lines: 1, Duration: 930ms]
pdf                     [Status: 301, Size: 231, Words: 14, Lines: 8, Duration: 14ms]
phpmyadmin              [Status: 403, Size: 2641, Words: 168, Lines: 117, Duration: 11ms]
robots.txt              [Status: 200, Size: 353, Words: 35, Lines: 17, Duration: 9ms]
server-status           [Status: 403, Size: 2641, Words: 168, Lines: 117, Duration: 17ms]
wp-admin                [Status: 301, Size: 236, Words: 14, Lines: 8, Duration: 17ms]
wp-content              [Status: 301, Size: 238, Words: 14, Lines: 8, Duration: 14ms]
wp-includes             [Status: 301, Size: 239, Words: 14, Lines: 8, Duration: 14ms]
xmlrpc.php              [Status: 403, Size: 2641, Words: 168, Lines: 117, Duration: 72ms]
:: Progress: [4752/4752] :: Job [1/1] :: 49 req/sec :: Duration: [0:01:47] :: Errors: 0 ::
```

*Рис. 1. Первичный вывод `ffuf` (текст): массовые `301 Size 0` на произвольные пути.*

### 3.2. Повторный прогон с фильтрацией (`Filter: 301`, `Calibration: true`)

| Путь | Статус | Size | Наблюдение |
|---|---:|---:|---|
| `robots.txt` | 200 | 353 | Доступен, раскрывает структуру |
| `admin` | 302 | 0 | Редирект на `wp-login.php` |
| `dashboard` | 302 | 0 | Редирект |
| `login` | 302 | 0 | Редирект на `wp-login.php` |
| `favicon.ico` | 302 | 0 | Нетипичный редирект |
| `phpmyadmin` | 403 | 2641 | Запрещён, обработчик есть |
| `server-status` | 403 | 2641 | Nginx stub_status, запрещён |
| `xmlrpc.php` | 403 | 2641 | WordPress XML-RPC, запрещён |

![Рис. 2. Результат ffuf с фильтром 301 и калибровкой](images/06_ffuf_filtered.png)

*Рис. 2. Результат `ffuf` с фильтром `301` и калибровкой: 8 значимых путей.*

---

## 4. Выявленные находки

### 4.1. Раскрытие структуры и CMS через `robots.txt` (Info / Low)

`https://bigwood.ru/robots.txt` (`200 OK`, 353 байта) указывает на WordPress, `/wp-admin/`, `/xmlrpc.php`, `/cgi-bin`, `/author/`, `sitemap_index.xml` и разрешает `/wp-admin/admin-ajax.php`.

![Рис. 3. Содержимое robots.txt](images/01_robots.png)

*Рис. 3. Содержимое `robots.txt` (HTTP 200): раскрытие CMS, служебных путей и sitemap.*

**Рекомендация:** не полагаться на `robots.txt` как защиту; закрыть служебные пути в Nginx/WAF, ограничить `/wp-admin/` по IP/VPN.

### 4.2. Wildcard/self-redirect `301` на несуществующие пути (Low / Medium)

Запросы:
- `curl -I "https://bigwood.ru/render/https://www.google.com"`
- `curl -I "https://bigwood.ru/render/http://127.0.0.1:80"`

Оба вернули `301 Moved Permanently`, `Location` совпадает с исходным URL на `bigwood.ru`, `X-Redirect-By: WordPress`. **SSRF и open-redirect не подтверждены**, зафиксирован self-redirect / шум wildcard-301.

![Рис. 4. /render/https://www.google.com](images/04_render_google.png)

*Рис. 4. `/render/https://www.google.com`: self-redirect `301`, SSRF/open-redirect не подтверждены.*

![Рис. 5. /render/http://127.0.0.1:80](images/05_render_127.png)

*Рис. 5. `/render/http://127.0.0.1:80`: self-redirect `301`, обращения к loopback нет.*

**Рекомендация:** единый `404` для несуществующих путей, исправить канонические редиректы WordPress/Nginx.

### 4.3. Публично доступная страница входа WordPress (Low / Medium)

`curl -I https://bigwood.ru/login` → `302 Found`, `Location: https://bigwood.ru/wp-login.php`, `Cache-Control: no-store, private`, `Expires: 1984`.

![Рис. 6. /login отдаёт 302 на /wp-login.php](images/07_login.png)

*Рис. 6. `/login` отдаёт `302` на `/wp-login.php`; стандартная страница входа доступна извне.*

**Рекомендация:** ограничить `wp-login.php` по IP/VPN или WAF, включить rate-limit и 2FA, скрыть/переименовать URL входа.

### 4.4. Анонимно доступный `wp-admin/admin-ajax.php` (Info / Low)

`POST https://bigwood.ru/wp-admin/admin-ajax.php` без `action` возвращает `0` (`wp_die('0')`). Эндпоинт доступен без авторизации и явно разрешён в `robots.txt`.

![Рис. 7. POST на admin-ajax.php возвращает 0](images/03_admin_ajax.png)

*Рис. 7. `POST` на `admin-ajax.php` без `action` возвращает `0` — эндпоинт доступен анонимно.*

**Рекомендация:** минимизировать `nopriv`-экшены, настроить WAF/лимиты на перебор `action`.

### 4.5. Служебные эндпоинты `phpmyadmin`, `server-status`, `xmlrpc.php` (Low / Info)

Все три отдают `403` (Size `2641`). Прямой доступ закрыт, но наличие обработчиков подтверждено; `server-status` указывает на `stub_status` Nginx.

**Рекомендация:** `server-status` оставить только с `127.0.0.1`; отключить/скрыть `xmlrpc.php` и `phpmyadmin`.

### 4.6. Заголовки безопасности и раскрытие инфраструктуры (Low / Medium)

Есть `Strict-Transport-Security: max-age=31536000;` и `Content-Security-Policy: upgrade-insecure-requests;`.  
Нет `X-Content-Type-Options`, `X-Frame-Options`/`frame-ancestors`, `Referrer-Policy`, полноценного CSP.  
Раскрываются `Server: ddos-guard`, `X-Redirect-By: WordPress`, IP клиента в cookie `__ddg9_` (`185.119.0.121`).

---

## 5. Отрицательные результаты

### 5.1. REST API user enumeration — закрыт (DRA)

Ответ: `code: "rest_cannot_access"`, `message: "DRA: Only authenticated users can access the REST API."`, `status: 401`.  
Защита работает, но текст ошибки раскрывает имя плагина `DRA` (Info / Low).

![Рис. 8. REST API 401 rest_cannot_access](images/02_rest_dra.png)

*Рис. 8. REST API: `401 rest_cannot_access`, доступ запрещён плагином DRA.*

### 5.2. SSRF/open-redirect `/render/` — не подтверждены.
### 5.3. Path Traversal через `alias` Nginx — не подтверждён на имеющихся данных.

---

## 6. Сводная таблица находок

| № | Находка | Критичность | Доказательство | Рекомендация |
|---|---|---|---|---|
| 1 | Раскрытие CMS и путей через `robots.txt` | Info / Low | Рис. 3 | Не полагаться на `robots.txt`; закрыть служебные пути в Nginx/WAF |
| 2 | Wildcard/self-redirect `301`, шум и петля `/render/` | Low / Medium | Рис. 1, 4, 5 | Единый `404`, исправить канонические редиректы |
| 3 | Публичная `wp-login.php` | Low / Medium | Рис. 2, 6 | IP/VPN, rate-limit, 2FA, скрыть URL входа |
| 4 | Анонимный `admin-ajax.php` (`POST` → `0`) | Info / Low | Рис. 7 | Контроль `nopriv`-экшенов, WAF-правила |
| 5 | Наличие `phpmyadmin`, `server-status`, `xmlrpc.php` (`403`) | Low / Info | Рис. 2 | `server-status` только `127.0.0.1`; отключить/скрыть остальные |
| 6 | Неполные security-заголовки, fingerprinting | Low / Medium | Рис. 4–6 | `X-Content-Type-Options`, `X-Frame-Options`, `Referrer-Policy`, CSP |
| 7 | Текст `401` раскрывает плагин `DRA` | Info / Low | Рис. 8 | Нейтральный текст `401` |

---

## 7. Общие рекомендации

1. **Nginx:** `server_tokens off`; единый `404`; `allow 127.0.0.1; deny all;` для `/server-status`; запрет `/xmlrpc.php`, `/phpmyadmin`, `/cgi-bin`; security-заголовки.
2. **WordPress:** защита `wp-login.php`, 2FA, аудит `nopriv`-экшенов `admin-ajax.php`, обновление ядра/плагинов, скрытие имён защитных плагинов в ошибках.
