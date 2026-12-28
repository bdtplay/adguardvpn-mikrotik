#!/bin/sh

# Защита от двойного запуска с проверкой коллизии PID после рестарта контейнера
PID_FILE="/var/run/agvpn-manager.pid"
if [ -f "$PID_FILE" ]; then
    old_pid="$(cat "$PID_FILE" 2>/dev/null | tr -dc '0-9')"
    if [ -n "$old_pid" ] && [ "$old_pid" != "$$" ] && kill -0 "$old_pid" 2>/dev/null; then
        if [ ! -r "/proc/$old_pid/cmdline" ] || tr '\0' ' ' < "/proc/$old_pid/cmdline" 2>/dev/null | grep -q "agvpn-manager\.sh"; then
            exit 0
        fi
    fi
    rm -f "$PID_FILE" 2>/dev/null
fi
echo $$ > "$PID_FILE"
trap '[ "$(cat "$PID_FILE" 2>/dev/null)" = "$$" ] && rm -f "$PID_FILE" 2>/dev/null; exit 0' INT TERM

# ================= НАСТРОЙКИ (можно переопределить через ENV) =================
LOCATIONS="${LOCATIONS:-london manchester helsinki warsaw prague amsterdam frankfurt berlin vienna stockholm tallinn riga vilnius zurich paris}"
LOCATIONS="$(echo "$LOCATIONS" | tr -d "\"'")"
PREFERRED_COUNT="${PREFERRED_COUNT:-1}"
FAILBACK_INTERVAL="${FAILBACK_INTERVAL:-900}"
FAILBACK_MAX_INTERVAL="${FAILBACK_MAX_INTERVAL:-3600}"
CHECK_INTERVAL="${CHECK_INTERVAL:-60}"
FAIL_COOLDOWN="${FAIL_COOLDOWN:-180}"
CONNECT_TIMEOUT="${CONNECT_TIMEOUT:-35}"
CHECK_URLS="${CHECK_URLS:-https://www.gstatic.com/generate_204 http://captive.apple.com/hotspot-detect.html}"
LOG_FILE="${LOG_FILE:-/var/log/agvpn-manager.log}"
LOG_TO_STDOUT="${LOG_TO_STDOUT:-auto}"
CLIENT_LOG_MAX_BYTES="${CLIENT_LOG_MAX_BYTES:-10485760}"

STATE_DIR="/root/.local/share/adguardvpn-cli"
FLAG_FILE="$STATE_DIR/.agvpn_auto_enabled"
MANUAL_FILE="$STATE_DIR/.agvpn_manual_loc"
REAL_CLI="/opt/adguardvpn_cli/adguardvpn-cli"
# ==============================================================================

mkdir -p "$STATE_DIR"
ESC="$(printf '\033')"

IS_CONTAINER=0
[ -f /.dockerenv ] || [ -f /usr/local/bin/entrypoint.sh ] && IS_CONTAINER=1

strip_ansi() {
    sed "s/${ESC}\[[0-9;]*[a-zA-Z]//g" | tr -d '\r'
}

cleanup_client_logs() {
    rm -f "$STATE_DIR"/app.log.* "$STATE_DIR"/tunnel.log.* 2>/dev/null || true
    for f in "$STATE_DIR/app.log" "$STATE_DIR/tunnel.log"; do
        [ -f "$f" ] || continue
        sz="$(wc -c < "$f" 2>/dev/null || echo 0)"
        if [ "$sz" -gt "$CLIENT_LOG_MAX_BYTES" ]; then
            : > "$f" 2>/dev/null || true
        fi
    done
}

log_msg() {
    msg="[$(date '+%Y-%m-%d %H:%M:%S')] $1"
    echo "$msg" >> "$LOG_FILE"
    command -v logger >/dev/null 2>&1 && logger -t adguardvpn "$1"
    if [ "$LOG_TO_STDOUT" = "1" ] || { [ "$LOG_TO_STDOUT" = "auto" ] && [ "$IS_CONTAINER" -eq 1 ]; }; then
        [ -w /proc/1/fd/1 ] && echo "[agvpn-manager] $msg" > /proc/1/fd/1 2>/dev/null || true
    fi
    if [ -f "$LOG_FILE" ] && [ "$(wc -l < "$LOG_FILE")" -gt 1000 ]; then
        tail -n 500 "$LOG_FILE" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "$LOG_FILE"
    fi
}

[ ! -x "$REAL_CLI" ] && { log_msg "ERROR: $REAL_CLI not found"; exit 1; }

# Определяем поддержку синтаксиса timeout (современный BusyBox/GNU или старый BusyBox -t)
TIMEOUT_STYLE="none"
if command -v timeout >/dev/null 2>&1; then
    if timeout 1 true >/dev/null 2>&1; then
        TIMEOUT_STYLE="std"
    elif timeout -t 1 true >/dev/null 2>&1; then
        TIMEOUT_STYLE="busybox_t"
    fi
fi

run_timeout() {
    secs="$1"
    shift
    case "$TIMEOUT_STYLE" in
        std)       timeout "$secs" "$@" ;;
        busybox_t) timeout -t "$secs" "$@" ;;
        *)         "$@" ;;
    esac
}

sleep_interruptible() {
    total="$1"
    elapsed=0
    while [ "$elapsed" -lt "$total" ] && [ -f "$FLAG_FILE" ]; do
        step=5
        rem=$((total - elapsed))
        [ "$rem" -lt "$step" ] && step="$rem"
        sleep "$step"
        elapsed=$((elapsed + step))
    done
}

kill_cli() {
    command -v killall >/dev/null 2>&1 && killall -9 adguardvpn-cli 2>/dev/null
    command -v pkill >/dev/null 2>&1 && pkill -9 -f "/opt/adguardvpn_cli/adguardvpn-cli" 2>/dev/null
    if command -v pidof >/dev/null 2>&1; then
        for pid in $(pidof adguardvpn-cli 2>/dev/null); do
            kill -9 "$pid" 2>/dev/null
        done
    fi
    rm -f "$STATE_DIR"/*.pid 2>/dev/null
}

get_vpn_curl_arg() {
    cfg="$($REAL_CLI config show 2>/dev/null | strip_ansi)"
    mode="$(echo "$cfg" | awk -F': ' '/Mode:/ {print tolower($2)}' | tr -d ' ')"
    if [ "$mode" = "socks" ]; then
        host="$(echo "$cfg" | awk -F': ' '/SOCKS host:/ {print $2}' | tr -d ' ')"
        port="$(echo "$cfg" | awk -F': ' '/SOCKS port:/ {print $2}' | tr -d ' ')"
        [ -z "$host" ] || [ "$host" = "0.0.0.0" ] && host="127.0.0.1"
        [ -z "$port" ] && port="1080"
        echo "--socks5-hostname ${host}:${port}"
    else
        tun_if="$(echo "$cfg" | awk -F': ' '/TUN interface name:/ {print $2}' | tr -d ' ')"
        [ -z "$tun_if" ] || [ "$tun_if" = "not set" ] || [ "$tun_if" = "notset" ] && tun_if="tun0"
        echo "--interface ${tun_if}"
    fi
}

check_conn() {
    arg="$1"
    case "$arg" in
        --interface*)
            if_name="$(echo "$arg" | awk '{print $2}')"
            ip link show "$if_name" >/dev/null 2>&1 || return 1
            ;;
    esac
    for url in $CHECK_URLS; do
        curl $arg -sf -m 5 "$url" >/dev/null 2>&1 && return 0
    done
    return 1
}

get_current_loc() {
    $REAL_CLI status 2>/dev/null | strip_ansi | sed -n 's/.*Connected to \(.*\) in .*/\1/p' | tr 'A-Z' 'a-z' | sed 's/^[[:space:]]*//;s/[[:space:]]*$//'
}

is_preferred_loc() {
    cur="$1"
    [ -z "$cur" ] && return 1
    idx=0
    for loc in $LOCATIONS; do
        idx=$((idx + 1))
        [ "$idx" -gt "$PREFERRED_COUNT" ] && break
        [ "$cur" = "$loc" ] && return 0
    done
    return 1
}

build_search_list() {
    m_loc="$1"
    if [ -z "$m_loc" ]; then
        echo "$LOCATIONS"
        return 0
    fi
    out="$m_loc"
    for loc in $LOCATIONS; do
        [ "$loc" != "$m_loc" ] && out="$out $loc"
    done
    echo "$out"
}

connect_best() {
    [ ! -f "$FLAG_FILE" ] && return 0
    kill_cli
    sleep 1
    check_conn "" || { log_msg "No base internet, waiting ${FAIL_COOLDOWN}s..."; return 1; }
    vpn_arg="$(get_vpn_curl_arg)"

    m_loc=""
    if [ -f "$MANUAL_FILE" ]; then
        m_loc="$(cat "$MANUAL_FILE" 2>/dev/null | tr -d ' \r\n' | tr 'A-Z' 'a-z')"
    fi
    search_list="$(build_search_list "$m_loc")"

    for loc in $search_list; do
        [ ! -f "$FLAG_FILE" ] && return 0
        kill_cli
        if run_timeout "$CONNECT_TIMEOUT" "$REAL_CLI" connect -l "$loc" >/dev/null 2>&1; then
            sleep 3
            if check_conn "$vpn_arg"; then
                if [ -n "$m_loc" ] && [ "$loc" != "$m_loc" ]; then
                    rm -f "$MANUAL_FILE"
                    manual_logged=0
                    log_msg "Manual location ($m_loc) unavailable; switched to $loc ($vpn_arg), resuming normal failback"
                else
                    log_msg "Connected and verified: $loc ($vpn_arg)"
                fi
                return 0
            fi
        fi
    done

    [ ! -f "$FLAG_FILE" ] && return 0
    kill_cli
    if run_timeout "$CONNECT_TIMEOUT" "$REAL_CLI" connect >/dev/null 2>&1; then
        sleep 3
        if check_conn "$vpn_arg"; then
            rm -f "$MANUAL_FILE"
            manual_logged=0
            cur="$(get_current_loc)"
            log_msg "Fallback to auto location: ${cur:-unknown} ($vpn_arg)"
            return 0
        fi
    fi

    kill_cli
    log_msg "All connection attempts failed, cooling down for ${FAIL_COOLDOWN}s"
    return 1
}

cleanup_client_logs
log_msg "Manager v6.1 started (mode: $(get_vpn_curl_arg), timeout: ${TIMEOUT_STYLE}/${CONNECT_TIMEOUT}s, preferred: ${PREFERRED_COUNT})"
fails=0
fallback_timer=0
cur_failback_interval="$FAILBACK_INTERVAL"
paused_logged=0
manual_logged=0

while true; do
    if [ ! -f "$FLAG_FILE" ]; then
        if [ "$paused_logged" -eq 0 ]; then
            log_msg "Auto-reconnect is paused (waiting for 'adguardvpn-cli connect')"
            paused_logged=1
        fi
        fails=0
        fallback_timer=0
        cur_failback_interval="$FAILBACK_INTERVAL"
        manual_logged=0
        sleep 5
        continue
    fi

    paused_logged=0
    cleanup_client_logs
    vpn_arg="$(get_vpn_curl_arg)"

    if check_conn "$vpn_arg"; then
        fails=0
        cur_loc="$(get_current_loc)"

        if is_preferred_loc "$cur_loc"; then
            rm -f "$MANUAL_FILE"
            manual_logged=0
            fallback_timer=0
            cur_failback_interval="$FAILBACK_INTERVAL"
        elif [ -f "$MANUAL_FILE" ]; then
            fallback_timer=0
            cur_failback_interval="$FAILBACK_INTERVAL"
            if [ "$manual_logged" -eq 0 ]; then
                log_msg "Manual location active ($cur_loc), failback timer paused"
                manual_logged=1
            fi
        else
            fallback_timer=$((fallback_timer + CHECK_INTERVAL))
            if [ "$fallback_timer" -ge "$cur_failback_interval" ]; then
                log_msg "On fallback ($cur_loc), checking primary..."
                if connect_best; then
                    [ ! -f "$FLAG_FILE" ] && { fallback_timer=0; continue; }
                    new_loc="$(get_current_loc)"
                    if is_preferred_loc "$new_loc"; then
                        cur_failback_interval="$FAILBACK_INTERVAL"
                    else
                        next_iv=$((cur_failback_interval * 2))
                        [ "$next_iv" -gt "$FAILBACK_MAX_INTERVAL" ] && next_iv="$FAILBACK_MAX_INTERVAL"
                        cur_failback_interval="$next_iv"
                        log_msg "Primary still unavailable, next failback check in ${cur_failback_interval}s"
                    fi
                fi
                fallback_timer=0
            fi
        fi

        sleep_interruptible "$CHECK_INTERVAL"
    else
        fails=$((fails + 1))
        if [ "$fails" -ge 3 ]; then
            log_msg "VPN unresponsive (3 checks failed via $vpn_arg), reconnecting..."
            if ! connect_best; then
                sleep_interruptible "$FAIL_COOLDOWN"
            fi
            fails=0
            fallback_timer=0
        else
            sleep_interruptible 10
        fi
    fi
done
