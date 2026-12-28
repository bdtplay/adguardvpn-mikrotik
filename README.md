# AdGuard VPN CLI для MikroTik (ARM64) — Manager v6.1

Готовый Docker-образ на базе `alpine:latest` (`linux/arm64`, например для MikroTik hAP ax³) с `adguardvpn-cli` и менеджером отказоустойчивости `agvpn-manager.sh` (скрипт также можно использовать автономно, например на OpenWrt).

Образ автоматически собирается в GitHub Actions и публикуется в GitHub Container Registry:
`ghcr.io/bdtplay/adguardvpn-cli:latest`

## Возможности менеджера

* **Поддержка TUN и SOCKS5:** автоматически определяет режим из `adguardvpn-cli config show` и проверяет реальный трафик через интерфейс (`--interface tun0` / `agvpn0`) или локальный прокси (`--socks5-hostname 127.0.0.1:<порт>`).
* **Контроль связи без ложных срабатываний:** раз в минуту проверяет доступность независимых эндпоинтов (`gstatic.com` и `captive.apple.com`) с флагом `curl -sf` (ответы `403`/`502`/`503` считаются сбоем). Переподключение запускается после 3 сбоев подряд с шагом 10 секунд.
* **Приоритетный перебор и адаптивный возврат (Failback):** при обрыве перебирает список европейских локаций (начиная с `london`, без дублей). Если основной сервер недоступен, интервал проверки возврата удваивается (`15 → 30 → 60` минут) и сбрасывается после восстановления приоритетной локации.
* **Умная CLI-обёртка (`/usr/local/bin/adguardvpn-cli`):**
  * `adguardvpn-cli connect` включает автовосстановление (флаг `.agvpn_auto_enabled`).
  * `adguardvpn-cli connect -l <город>` (поддерживаются `-l warsaw`, `-l=warsaw`, `--location=warsaw`) фиксирует выбранный вручную город и ставит failback на паузу, пока сервер доступен.
  * `adguardvpn-cli disconnect` удаляет флаг и ставит автопереподключение на паузу до следующего `connect`.
* **Защита от зависаний:** перед проверкой базового интернета и перед каждым переподключением зависший процесс клиента принудительно сбрасывается (`kill_cli`), каждая попытка ограничена таймаутом (`CONNECT_TIMEOUT=35s`), а при отсутствии базового интернета выдерживается пауза (`FAIL_COOLDOWN=180s`).
* **Корректный часовой пояс:** в `entrypoint.sh` добавлена защита от `TZ=manual` со стороны RouterOS — при таком значении автоматически выставляется `Europe/Moscow`.
* **Логирование и контроль размера:** самоочищающийся лог `/var/log/agvpn-manager.log` (до 1000 строк), автоматическое удаление ротированных `app.log*`/`tunnel.log*` и обнуление активных логов клиента при превышении `10 МБ` (`CLIENT_LOG_MAX_BYTES`), а также дублирование в `/proc/1/fd/1` с префиксом `[agvpn-manager]` для журнала MikroTik при `logging=yes`.
* **Автосборка:** GitHub Actions пересобирает образ 1-го числа каждого месяца в 03:00 UTC (`no-cache: true`), подтягивая свежие версии `adguardvpn-cli` и патчи Alpine.

---

## Быстрый старт на MikroTik RouterOS

### 1. Создание VETH-интерфейса и добавление в бридж
Пропустите этот шаг, если бридж (например, `Bridge-Docker` с подсетью `192.168.254.0/24` и `masquerade` на WAN) и `veth` уже настроены.

```routeros
/interface/veth/add name=Adguard_VPN address=192.168.254.3/24 gateway=192.168.254.1 comment="Adguard_VPN"
/interface/bridge/port/add bridge=Bridge-Docker interface=Adguard_VPN
```

### 2. Скачивание и создание контейнера

**Вариант A — напрямую из `ghcr.io`:**
```routeros
/container/config/set registry-url=https://ghcr.io tmpdir=/usb1/pull
/container/add remote-image="ghcr.io/bdtplay/adguardvpn-cli:latest" interface=Adguard_VPN root-dir=/usb1/docker/adguardvpn-cli logging=no start-on-boot=yes comment="Adguard_VPN"
```

**Вариант B — из готового `.tar`:**
Если роутер не скачивает образ напрямую с `ghcr.io`, скачайте артефакт `adguardvpn-arm64.tar` из последнего запуска вкладки **Actions**, загрузите его на диск MikroTik и создайте контейнер с параметром `file=usb1/adguardvpn-arm64.tar`.

### 3. Запуск и первичная авторизация
Дождитесь статуса `stopped` в `/container/print`, запустите контейнер и выполните вход:

```routeros
/container/start [find comment="Adguard_VPN"]
/container/shell [find comment="Adguard_VPN"]
```

Внутри контейнера:
```sh
adguardvpn-cli login
adguardvpn-cli connect -l london
```

После первого `connect` создаётся флаг `.agvpn_auto_enabled`, и все дальнейшие обрывы и перезагрузки отрабатываются автоматически.

---

## Переменные окружения (ENV)

Все параметры уже заданы в образе, но их можно переопределить в RouterOS без пересборки:

| Переменная | Значение по умолчанию | Описание |
| :--- | :--- | :--- |
| `TZ` | `Europe/Moscow` | Часовой пояс контейнера (в образе установлен `tzdata`; `TZ=manual` от RouterOS автоматически заменяется на `Europe/Moscow`) |
| `HOME` | `/root` | Домашняя директория (необходима для корректной работы `adguardvpn-cli update`) |
| `LOCATIONS` | `london manchester helsinki ... paris` | Список локаций по убыванию приоритета |
| `PREFERRED_COUNT` | `1` | Сколько первых городов из `LOCATIONS` считать основными |
| `FAILBACK_INTERVAL` | `900` | Начальный интервал проверки возврата на приоритетный сервер (сек) |
| `FAILBACK_MAX_INTERVAL` | `3600` | Максимальный интервал failback (сек) |
| `CHECK_INTERVAL` | `60` | Интервал штатной проверки связи (сек) |
| `FAIL_COOLDOWN` | `180` | Пауза при недоступности всех серверов или базового интернета (сек) |
| `CONNECT_TIMEOUT` | `35` | Таймаут одной попытки `adguardvpn-cli connect` (сек) |
| `CHECK_URLS` | `gstatic.com` + `apple.com` | Контрольные URL для проверки трафика (`curl -sf -m 5`) |
| `CLIENT_LOG_MAX_BYTES` | `10485760` | Порог обнуления `app.log` / `tunnel.log` (10 МБ) |
| `LOG_TO_STDOUT` | `1` (образ) / `auto` (скрипт) | Вывод логов в `/proc/1/fd/1` для журнала RouterOS (`1`/`0`/`auto`) |

Пример настройки через RouterOS:
```routeros
/container/envs/add list=agvpn_env key=TZ value="Europe/Moscow"
/container/envs/add list=agvpn_env key=LOCATIONS value="amsterdam frankfurt london helsinki warsaw prague"
/container/envs/add list=agvpn_env key=PREFERRED_COUNT value="2"

# В зависимости от версии RouterOS 7 параметр называется envlist или envlists
/container/set [find comment="Adguard_VPN"] envlists=agvpn_env logging=yes
```

---

## Управление и диагностика

> **Важно:** всегда используйте короткую команду `adguardvpn-cli`, а не прямой путь `/opt/adguardvpn_cli/adguardvpn-cli`. Прямой вызов обходит обёртку и не обновляет флаги `.agvpn_auto_enabled` / `.agvpn_manual_loc`.

### Основные команды внутри контейнера
* Подключиться и включить автовосстановление: `adguardvpn-cli connect -l london`
* Выбрать локацию вручную (failback на паузе, пока сервер жив): `adguardvpn-cli connect -l warsaw`
* Остановить VPN и поставить менеджер на паузу: `adguardvpn-cli disconnect`
* Обновить клиент до новой версии: `adguardvpn-cli update`
* Лог менеджера в реальном времени: `tail -f /var/log/agvpn-manager.log`
* История переподключений и рестартов: `grep -E "started|unresponsive|Connected" /var/log/agvpn-manager.log | tail -n 20`
* Логи контейнера в RouterOS (при `logging=yes`): `/log/print follow where message~"agvpn-manager"`

### Сводная проверка состояния
```sh
date; \
echo "--- PROCESSES ---"; ps | grep -iE "agvpn-manager|adguardvpn-cli" | grep -v grep; \
echo "--- STATUS ---"; adguardvpn-cli status; \
echo "--- TUN0 ---"; ip -brief a show tun0 2>/dev/null; \
echo "--- FLAGS ---"; ls -la /root/.local/share/adguardvpn-cli/.agvpn_* 2>/dev/null; \
echo "--- CHECK (BASE / TUN0) ---"; \
echo -n "BASE: "; curl -sS -o /dev/null -m 5 -w "HTTP %{http_code}, %{time_total}s\n" https://www.gstatic.com/generate_204 2>&1; \
echo -n "TUN0: "; curl --interface tun0 -sS -o /dev/null -m 5 -w "HTTP %{http_code}, %{time_total}s\n" https://www.gstatic.com/generate_204 2>&1; \
echo "--- LOG (last 15) ---"; tail -n 15 /var/log/agvpn-manager.log
```

### Как читать вывод логов (`/var/log/agvpn-manager.log`)

| Строка в логе | Статус | На что обратить внимание |
| :--- | :--- | :--- |
| `Manager v6.1 started (...)` | Норма | Менеджер запустился, видны режим (`--interface tun0`) и таймаут |
| `Connected and verified: london (--interface tun0)` | Норма | Основная локация подключена и прошла проверку `curl` |
| `Manual location active (...), failback timer paused` | Норма | Выбрана локация вручную (`connect -l`), автовозврат на паузе |
| `On fallback (warsaw), checking primary...` | Внимание | Туннель на резервной локации, скрипт пробует вернуться на основную |
| `Primary still unavailable, next failback check in ...s` | Внимание | Основная локация пока не отвечает — интервал проверки увеличен |
| `Auto-reconnect is paused` | Внимание | Нет файла `.agvpn_auto_enabled` (был вызван `disconnect`). Включить обратно: `adguardvpn-cli connect` |
| `VPN unresponsive (3 checks failed ...), reconnecting...` | Требует внимания | 3 проверки подряд не прошли — менеджер сам перезапускает подключение |
| `No base internet, waiting 180s...` | Проблема сети | Нет ответа даже без `--interface tun0` (обрыв провайдера или DNS на роутере) |
| `All connection attempts failed, cooling down for 180s` | Проблема сервиса | Базовый интернет есть, но ни одна локация не подключилась — пауза 3 мин |

### На что обратить внимание по времени и памяти

* **Часовой пояс:** `date` и новые строки в логе должны показывать `MSK`. Если видите `UTC`, проверьте `env | grep TZ` (на старых образах `TZ=manual` от RouterOS перекрывал `/etc/localtime`).
* **Потребление ОЗУ контейнера:** рост в статистике RouterOS с ~10 МБ до 100–150 МБ чаще всего связан с файловым кэшем (`file`), а не с утечкой процесса. Проверить можно так:
  ```sh
  for p in $(pidof adguardvpn-cli); do grep -E 'VmRSS|VmSize' /proc/$p/status; done
  grep -E '^(anon|file) ' /sys/fs/cgroup/memory.stat 2>/dev/null
  ls -lh /root/.local/share/adguardvpn-cli/*.log* 2>/dev/null
  ```
  Если `VmRSS` и `anon` держатся в районе ~10–30 МБ, а основной объём в `file` — это безопасный кэш, который ядро сбросит при нехватке памяти.

### Тест аварийного восстановления
Принудительное завершение процесса имитирует обрыв без удаления флага `.agvpn_auto_enabled`:
```sh
kill -9 $(pidof adguardvpn-cli); tail -f /var/log/agvpn-manager.log
```

---

## Структура репозитория

```text
.
├── .github/workflows/build.yml  # Автосборка linux/arm64 (push, вручную и 1-го числа месяца) + экспорт .tar
├── Dockerfile                   # Образ Alpine + tzdata + adguardvpn-cli + CLI-обёртка + ENV
├── agvpn-manager.sh             # Менеджер отказоустойчивости v6.1
├── entrypoint.sh                # Настройка маршрутизации (ip rule / ip_forward), TZ и запуск менеджера
└── README.md                    # Документация
```
