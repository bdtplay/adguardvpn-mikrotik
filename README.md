# AdGuard VPN CLI для MikroTik (ARM64) и OpenWrt — Manager v6.1

Готовый Docker-образ на базе `alpine:latest` (архитектура `linux/arm64`, например для **MikroTik hAP ax³**) со встроенным менеджером отказоустойчивости `agvpn-manager.sh` (версия **v6.1**) и универсальным установщиком для **OpenWrt**.

Образ автоматически собирается через GitHub Actions и публикуется в GitHub Container Registry:
`ghcr.io/bdtplay/adguardvpn-cli:latest`

---

## Возможности менеджера v6.1

* **Универсальность (TUN и SOCKS5):** автоматически считывает текущий режим из `adguardvpn-cli config show`. В режиме `TUN` проверяет наличие сетевого интерфейса и трафик напрямую (`--interface tun0` / `agvpn0`), в режиме `SOCKS` — локальный прокси с удалённым резолвингом DNS (`--socks5-hostname 127.0.0.1:<порт>`, без конфликта с FakeIP).
* **Контроль реального трафика без ложных срабатываний:** каждую минуту проверяет доступность по 3 независимым 0-байтным эндпоинтам (Cloudflare, Google, Apple). Переподключение запускается только после 3 сбоев подряд (с шагом 10 секунд).
* **Приоритетный перебор и адаптивный возврат (Failback):** при обрыве перебирает 15 европейских локаций (начиная с `london`). Если основной сервер долго недоступен и туннель работает на резервном, интервал проверки возврата удваивается (`15` → `30` → `60` минут) и сбрасывается обратно на 15 минут сразу после восстановления приоритетного города.
* **Умная CLI-обёртка (`/usr/local/bin/adguardvpn-cli`):**
  * `adguardvpn-cli connect` мгновенно активирует автовосстановление (флаг `.agvpn_auto_enabled`), даже если первая попытка не удалась из-за временной недоступности серверов.
  * `adguardvpn-cli connect -l <город>` (поддерживаются форматы `-l warsaw`, `-l=warsaw`, `--location=warsaw`) запоминает выбранную вручную локацию и ставит таймер автовозврата на паузу. При падении выбранного сервера менеджер автоматически переключается на рабочий город из списка приоритетов и возвращает штатный failback.
  * `adguardvpn-cli disconnect` мгновенно удаляет флаг и ставит автопереподключение на паузу (в течение 5 секунд) до следующего ручного `connect`.
* **Защита от зависаний и перегрузки:** каждый вызов подключения ограничен таймаутом (`CONNECT_TIMEOUT=35s`, автоопределение синтаксиса `timeout`), а при полной недоступности всех серверов или базового интернета выдерживается пауза `FAIL_COOLDOWN=180s`.
* **Защита от коллизии PID-файла после рестарта контейнера (v6.1):** `entrypoint.sh` очищает `/var/run/agvpn-manager.pid` при старте, а сам менеджер проверяет не только `kill -0`, но и совпадение PID (`!= $$`) и `/proc/$old_pid/cmdline`, а также удаляет свой PID-файл по `trap INT TERM`.
* **Очистка ANSI-кодов и кавычек (v6.1):** функция `strip_ansi` очищает вывод `adguardvpn-cli status` и `config show` от управляющих последовательностей и пробелов, а `LOCATIONS` очищается от случайных кавычек из ENV.
* **Логирование:** самоочищающийся лог `/var/log/agvpn-manager.log` (до 1000 строк), дублирование в `syslog` (OpenWrt) и в `/proc/1/fd/1` с префиксом `[agvpn-manager]` для просмотра в общем журнале MikroTik при `logging=yes`.
* **Автообновление образа:** GitHub Actions пересобирает образ 1-го числа каждого месяца в `03:00 UTC` с флагом `no-cache: true`, подтягивая свежие версии `adguardvpn-cli` и патчи Alpine.

---

## Быстрый старт на MikroTik RouterOS

### 1. Создание VETH-интерфейса и добавление в бридж

> Пропустите создание бриджа, если он у вас уже настроен (например, `Bridge-Docker` с подсетью `192.168.254.0/24` и правилом `masquerade` на WAN).

```routeros
/interface/veth/add name=Adguard_VPN address=192.168.254.3/24 gateway=192.168.254.1 comment="Adguard_VPN"
/interface/bridge/port/add bridge=Bridge-Docker interface=Adguard_VPN
```

### 2. Скачивание и создание контейнера из `ghcr.io`

Настройка `ENV` опциональна — все параметры по умолчанию уже зашиты в образ.

```routeros
/container/config/set registry-url=https://ghcr.io tmpdir=/usb1/pull
/container/add remote-image="ghcr.io/bdtplay/adguardvpn-cli:latest" interface=Adguard_VPN root-dir=/usb1/docker/adguardvpn-cli logging=no start-on-boot=yes comment="Adguard_VPN"
```

### 3. Запуск и первичная авторизация

Дождитесь статуса `stopped` в `/container/print`, запустите контейнер и один раз выполните вход и первое подключение:

```routeros
/container/start [find comment="Adguard_VPN"]
/container/shell [find comment="Adguard_VPN"]
```

Внутри шелла контейнера:

```sh
adguardvpn-cli login
adguardvpn-cli connect -l london
```

После первого `adguardvpn-cli connect` на диске создаётся флаг `.agvpn_auto_enabled`, и далее все обрывы связи и перезагрузки контейнера/роутера отрабатываются автоматически.

---

## Переменные окружения (ENV) — опционально

Настройки можно переопределить прямо в RouterOS без пересборки образа:

| Переменная | Значение по умолчанию | Описание |
| :--- | :--- | :--- |
| `LOCATIONS` | `london manchester helsinki warsaw prague amsterdam frankfurt berlin vienna stockholm tallinn riga vilnius zurich paris` | Список локаций по убыванию приоритета |
| `PREFERRED_COUNT` | `1` | Сколько первых городов из `LOCATIONS` считать основными |
| `FAILBACK_INTERVAL` | `900` | Начальный интервал проверки возврата на приоритетный сервер (сек) |
| `FAILBACK_MAX_INTERVAL` | `3600` | Максимальный интервал failback при длительной недоступности основного сервера (сек) |
| `CHECK_INTERVAL` | `60` | Интервал штатной проверки связи (сек) |
| `FAIL_COOLDOWN` | `180` | Пауза после провала всех серверов или отсутствия базового интернета (сек) |
| `CONNECT_TIMEOUT` | `35` | Таймаут одной попытки подключения `adguardvpn-cli connect` (сек) |
| `CHECK_URLS` | `https://cp.cloudflare.com/generate_204 https://www.gstatic.com/generate_204 http://captive.apple.com/hotspot-detect.html` | Контрольные адреса проверки трафика |
| `LOG_TO_STDOUT` | `1` (в образе) / `auto` (в скрипте) | Дублирование логов в `/proc/1/fd/1` для журнала RouterOS (`1`/`0`/`auto`) |

Пример настройки через RouterOS (включая вывод логов в общий журнал MikroTik):

```routeros
/container/envs/add list=agvpn_env key=LOCATIONS value="amsterdam frankfurt london helsinki warsaw prague"
/container/envs/add list=agvpn_env key=PREFERRED_COUNT value="2"
/container/envs/add list=agvpn_env key=FAILBACK_INTERVAL value="900"
/container/envs/add list=agvpn_env key=FAIL_COOLDOWN value="180"

# В зависимости от версии RouterOS 7 параметр называется envlist или envlists
/container/set [find comment="Adguard_VPN"] envlists=agvpn_env logging=yes
```

---

## Управление и диагностика

> **Важно:** для ручного управления всегда используйте короткую команду `adguardvpn-cli` (например, `adguardvpn-cli disconnect`), а **не** полный путь `/opt/adguardvpn_cli/adguardvpn-cli`. Прямой вызов бинарника обходит CLI-обёртку и не обновляет файлы состояния `.agvpn_auto_enabled` / `.agvpn_manual_loc`.

### Основные команды внутри контейнера / OpenWrt

* Подключиться к приоритетной локации и включить автовосстановление:
  ```sh
  adguardvpn-cli connect -l london
  ```
* Подключиться к другой локации вручную (автовозврат на Лондон встанет на паузу, пока выбранный сервер жив):
  ```sh
  adguardvpn-cli connect -l warsaw
  ```
* Остановить VPN вручную и поставить менеджер на паузу:
  ```sh
  adguardvpn-cli disconnect
  ```
* Просмотр логов менеджера в реальном времени:
  ```sh
  tail -f /var/log/agvpn-manager.log
  ```
* Просмотр логов контейнера прямо в RouterOS (при `logging=yes`):
  ```routeros
  /log/print follow where message~"agvpn-manager"
  ```

### Сводная проверка состояния (контейнер MikroTik)

```sh
ps | grep -iE "agvpn-manager|adguardvpn-cli"; echo "--- STATUS ---"; adguardvpn-cli status; echo "--- TUN0 ---"; ip -brief a show tun0; echo "--- FLAGS ---"; ls -la /root/.local/share/adguardvpn-cli/.agvpn_* 2>/dev/null; echo "--- CURL ---"; curl --interface tun0 -sI -m 5 https://cp.cloudflare.com/generate_204 | head -n 1; echo "--- ENTRYPOINT ---"; grep "agvpn-manager" /usr/local/bin/entrypoint.sh; echo "--- LOG ---"; tail -n 10 /var/log/agvpn-manager.log
```

### Тест аварийного восстановления

Принудительное завершение процесса через `kill -9` не удаляет флаг `.agvpn_auto_enabled` и имитирует аварийный обрыв:

```sh
# В контейнере MikroTik:
kill -9 $(pidof adguardvpn-cli); tail -f /var/log/agvpn-manager.log

# На OpenWrt:
killall -9 adguardvpn-cli; tail -f /var/log/agvpn-manager.log
```

---

## Установка и обновление на OpenWrt (и действующих контейнерах)

Файл `update-cli-steps.sh` разделён на 4 коротких шага (чтобы не переполнять буфер вставки в терминале) и подходит как для обновления действующего контейнера MikroTik, так и для установки менеджера v6.1 на OpenWrt (включая чистые роутеры).

На OpenWrt Шаг 4 автоматически:
1. Создаёт и включает системную службу `/etc/init.d/adguardvpn`.
2. Добавляет в `/etc/sysupgrade.conf` пути `/opt/adguardvpn_cli/`, `/usr/local/bin/`, `/usr/bin/adguardvpn-cli`, `/etc/init.d/adguardvpn` и `/root/.local/share/adguardvpn-cli/`, чтобы клиент, авторизация и менеджер сохранялись при обновлении прошивки.

---

## Структура репозитория

```text
.
├── .github/
│   └── workflows/
│       └── build.yml          # Автосборка linux/arm64 (при push, вручную и 1-го числа месяца)
├── Dockerfile                 # Образ Alpine + adguardvpn-cli + CLI-обёртка + дефолтные ENV
├── agvpn-manager.sh           # Универсальный менеджер отказоустойчивости v6.1
├── entrypoint.sh              # Настройка маршрутизации (table 880 / ip_forward), очистка PID и запуск менеджера
├── update-cli-steps.sh        # 4 коротких блока для установки/обновления через CLI (OpenWrt / контейнер)
└── README.md                  # Документация
```
