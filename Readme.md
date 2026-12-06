# AdGuard VPN CLI для MikroTik (ARM64)

Лёгкий Docker-образ на базе **Alpine Linux (`linux/arm64`)** с официальным клиентом `adguardvpn-cli` и встроенным менеджером отказоустойчивости (`agvpn-manager.sh` v6). Предназначен для развёртывания на роутерах **MikroTik** с архитектурой ARM64 (например, `hAP ax³`, `RB5009` и аналогичных).

Образ собирается автоматически через GitHub Actions и публикуется в GitHub Container Registry (`ghcr.io`), поэтому скачивается напрямую на роутер без обращения к `docker.io`.

---

## Основные возможности

* **Автонастройка маршрутизации при старте (`entrypoint.sh`)** — автоматически включает `ip_forward` (IPv4/IPv6) и корректирует приоритеты таблиц маршрутизации (`ip rule`), чтобы таблица туннеля AdGuard VPN (`880`, приоритет `30801`) корректно перехватывала трафик.
* **Универсальная поддержка режимов TUN и SOCKS5** — менеджер сам считывает текущий режим, имя туннельного интерфейса или хост/порт прокси из `adguardvpn-cli config show`.
* **Контроль реального трафика без ложных перезапусков** — каждые 60 секунд проверяет выход в интернет через туннель по трём независимым легковесным адресам (Cloudflare, Google, Apple). Переподключение запускается только после 3 неудачных проверок подряд.
* **Перебор локаций и адаптивный возврат (Failback)** — при сбое перебирает список приоритетных городов (по умолчанию 15 европейских локаций, начиная с `london`), проверяя реальное прохождение трафика на каждом узле, а в крайнем случае использует автовыбор клиента. При переходе на резервный сервер периодически проверяет возврат на приоритетный с адаптивным интервалом (`15 → 30 → 60 мин`).
* **Умная CLI-обёртка (`/usr/local/bin/adguardvpn-cli`)**:
  * После первой установки и авторизации менеджер ждёт ручного `adguardvpn-cli connect` и не запускает перебор раньше времени.
  * Ручной `adguardvpn-cli connect` мгновенно активирует автовосстановление — даже если первая попытка не удалась, менеджер продолжит попытки подключения.
  * Ручной выбор неприоритетной локации (`adguardvpn-cli connect -l warsaw`) ставит таймер возврата на паузу до возврата на основной сервер или до падения выбранного узла.
  * Команда `adguardvpn-cli disconnect` мгновенно ставит автоподключение на паузу до следующего ручного `connect`.
* **Защита от зависаний и спама** — каждый вызов `connect` ограничен таймаутом (`CONNECT_TIMEOUT=35`), а при полной недоступности серверов включается пауза (`FAIL_COOLDOWN=180`).
* **Гибкая настройка через `ENV` и логи в RouterOS** — параметры переопределяются через `/container/envs` без пересборки образа, а события пишутся в `/var/log/agvpn-manager.log` (с автообрезкой) и дублируются в `stdout` контейнера для просмотра в общем журнале MikroTik.
* **Актуальность образа** — GitHub Actions автоматически пересобирает образ 1-го числа каждого месяца без кэша, подтягивая свежие версии `adguardvpn-cli` и обновления Alpine.

---

## Быстрый старт на MikroTik RouterOS

### 1. Создание сети и VETH-интерфейса

Если отдельный бридж для контейнеров ещё не создан, выполните первые две команды (иначе используйте имя вашего существующего бриджа, например `Bridge-Docker`):

```routeros
# (Опционально) Создаём бридж для контейнеров и шлюз
/interface/bridge/add name=Bridge-Docker
/ip/address/add address=192.168.254.1/24 interface=Bridge-Docker

# Создаём VETH-интерфейс для контейнера и добавляем его в бридж
/interface/veth/add name=Adguard_VPN address=192.168.254.3/24 gateway=192.168.254.1
/interface/bridge/port/add bridge=Bridge-Docker interface=Adguard_VPN
```

> Убедитесь, что для подсети `192.168.254.0/24` настроено правило `masquerade` на исходящий WAN-интерфейс в `/ip/firewall/nat`, чтобы контейнер имел доступ в интернет.

### 2. Загрузка и создание контейнера

```routeros
/container/config/set registry-url=https://ghcr.io tmpdir=/usb1/pull

/container/add \
    remote-image="ghcr.io/bdtplay/adguardvpn-cli:latest" \
    interface=Adguard_VPN \
    root-dir=/usb1/docker/adguardvpn-cli \
    dns=94.140.14.49,94.140.14.59 \
    logging=yes \
    start-on-boot=yes \
    comment="Adguard_VPN"
```

*(Если используется внутренняя память роутера вместо USB-накопителя, замените `/usb1/` на актуальный путь к диску.)*

### 3. Запуск и первичная авторизация

Дождитесь, пока статус в `/container/print` сменится с `extracting` на `stopped`, затем запустите контейнер и выполните вход в аккаунт:

```routeros
/container/start [find comment="Adguard_VPN"]
/container/shell [find comment="Adguard_VPN"]
```

Внутри шелла контейнера:

```sh
adguardvpn-cli login
adguardvpn-cli connect -l london
```

После этого менеджер подхватит управление соединением и при последующих перезапусках контейнера или роутера будет поднимать VPN автоматически.

---

## Настройка через переменные окружения (`ENV`)

Все ключевые параметры `agvpn-manager.sh` можно изменить без правки файлов внутри контейнера:

| Переменная | Значение по умолчанию | Описание |
| :--- | :--- | :--- |
| `LOCATIONS` | `london manchester helsinki warsaw prague amsterdam frankfurt berlin vienna stockholm tallinn riga vilnius zurich paris` | Список локаций по убыванию приоритета (через пробел). |
| `PREFERRED_COUNT` | `1` | Сколько первых городов из `LOCATIONS` считать основными (при работе на них failback не выполняется). |
| `FAILBACK_INTERVAL` | `900` | Базовый интервал проверки возврата на приоритетный сервер (в секундах; 900 = 15 мин). |
| `FAILBACK_MAX_INTERVAL` | `3600` | Максимальный интервал failback при длительной недоступности основного сервера (в секундах; 3600 = 1 час). |
| `CHECK_INTERVAL` | `60` | Интервал штатной проверки доступности интернета через туннель (в секундах). |
| `FAIL_COOLDOWN` | `180` | Пауза после провала всех попыток подключения или при отсутствии базового интернета (в секундах). |
| `CONNECT_TIMEOUT` | `35` | Максимальное время ожидания одной команды `connect` (в секундах). |
| `CHECK_URLS` | `https://cp.cloudflare.com/generate_204 https://www.gstatic.com/generate_204 http://captive.apple.com/hotspot-detect.html` | Контрольные URL для проверки связи (достаточно ответа от любого одного). |
| `LOG_FILE` | `/var/log/agvpn-manager.log` | Путь к файлу лога внутри контейнера (автообрезка при >1000 строк). |
| `LOG_TO_STDOUT` | `auto` | Дублировать логи в `stdout` контейнера (`auto` — включено в контейнере, `1` — всегда, `0` — выключено). |

### Пример настройки ENV на MikroTik

```routeros
/container/envs/add list=agvpn_env key=LOCATIONS value="amsterdam frankfurt london helsinki warsaw prague"
/container/envs/add list=agvpn_env key=PREFERRED_COUNT value="2"
/container/envs/add list=agvpn_env key=FAILBACK_INTERVAL value="900"
/container/envs/add list=agvpn_env key=FAIL_COOLDOWN value="180"

# Привязка к контейнеру (в зависимости от версии RouterOS 7 параметр называется envlists или envlist)
/container/set [find comment="Adguard_VPN"] envlists=agvpn_env logging=yes
```

После изменения переменных перезапустите контейнер (`/container/stop` → `/container/start`).

---

## Управление и диагностика

Все команды выполняются внутри шелла контейнера (`/container/shell [find comment="Adguard_VPN"]`):

* **Проверить статус VPN и интерфейс туннеля:**
  ```sh
  adguardvpn-cli status
  ip -brief a show tun0
  ```
* **Посмотреть лог менеджера:**
  ```sh
  tail -n 30 /var/log/agvpn-manager.log
  tail -f /var/log/agvpn-manager.log
  ```
* **Временно переключиться на другой сервер (с паузой автовозврата на `london`):**
  ```sh
  adguardvpn-cli connect -l warsaw
  ```
* **Вернуться на приоритетный сервер и возобновить штатный failback:**
  ```sh
  adguardvpn-cli connect -l london
  ```
* **Отключить VPN без автопереподключения:**
  ```sh
  adguardvpn-cli disconnect
  ```
* **Переключить режим работы (например, на SOCKS5):**
  ```sh
  adguardvpn-cli config set-mode SOCKS
  ```
  *(Менеджер автоматически подхватит режим `SOCKS5`, хост и порт на следующем цикле проверки и переключится на проверку через `--socks5-hostname`.)*

---

## Использование скрипта на OpenWrt

Скрипт `agvpn-manager.sh` универсален и подходит также для роутеров с OpenWrt (в режимах `SOCKS5` и `TUN`, включая связку с `Tachyon` и `FakeIP`). На OpenWrt события пишутся в системный журнал (`logread -e adguardvpn`) и в `/var/log/agvpn-manager.log`, а для проверки SOCKS5 используется `--socks5-hostname`, что исключает конфликты с локальным FakeIP DNS.

---

## Структура репозитория

* `Dockerfile` — сборка Alpine ARM64-образа, установка официального `adguardvpn-cli` и создание CLI-обёртки `/usr/local/bin/adguardvpn-cli`.
* `entrypoint.sh` — настройка policy routing (`configure_vpn_routing`), первичная конфигурация клиента и фоновый запуск менеджера.
* `agvpn-manager.sh` — универсальный менеджер мониторинга, перебора локаций и автовозврата (v6).
* `.github/workflows/build.yml` — автоматическая сборка и публикация в `ghcr.io` при пуше в `main`/`master`, вручную (`workflow_dispatch`) и по ежемесячному расписанию.
