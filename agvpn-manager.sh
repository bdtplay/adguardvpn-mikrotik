#!/bin/sh

PID_FILE="/var/run/agvpn-manager.pid"
if [ -f "$PID_FILE" ] && kill -0 "$(cat "$PID_FILE")" 2>/dev/null; then
    exit 0
fi
echo $$ > "$PID_FILE"

LOCATIONS="london manchester helsinki warsaw prague amsterdam frankfurt berlin vienna stockholm tallinn riga vilnius zurich paris"
PREFERRED_COUNT=1
FAILBACK_INTERVAL=900
CHECK_INTERVAL=60
CHECK_URLS="https://cloudflare.com https://gstatic.com http://apple.com"
LOG_FILE="/var/log/agvpn-manager.log"

log_msg() {
    msg="[$(date '+%Y-%m-%d %H:%M:%S')] $1"
    echo "$msg" >> "$LOG_FILE"
    command -v logger >/dev/null 2>&1 && logger -t adguardvpn "$1"
    if [ -f "$LOG_FILE" ] && [ "$(wc -l < "$LOG_FILE")" -gt 1000 ]; then
        tail -n 500 "$LOG_FILE" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "$LOG_FILE"
    fi
}

find_cli() {
    for p in "$(command -v adguardvpn-cli 2>/dev/null)" /opt/adguardvpn_cli/adguardvpn-cli /usr/local/bin/adguardvpn-cli /usr/bin/adguardvpn-cli; do
        if [ -n "$p" ] && [ -x "$p" ]; then
            echo "$p"
            return 0
        fi
    done
    return 1
}

CLI="$(find_cli)"
[ -z "$CLI" ] && { log_msg "ERROR: adguardvpn-cli not found"; exit 1; }

kill_cli() {
    command -v killall >/dev/null 2>&1 && killall -9 adguardvpn-cli 2>/dev/null
    command -v pkill >/dev/null 2>&1 && pkill -9 -f adguardvpn-cli 2>/dev/null
    rm -f /root/.local/share/adguardvpn-cli/*.pid 2>/dev/null
}

get_vpn_curl_arg() {
    cfg="$($CLI config show 2>/dev/null)"
    mode="$(echo "$cfg" | awk -F': ' '/Mode:/ {print tolower($2)}' | tr -d ' \r')"
    if [ "$mode" = "socks" ]; then
        host="$(echo "$cfg" | awk -F': ' '/SOCKS host:/ {print $2}' | tr -d ' \r')"
        port="$(echo "$cfg" | awk -F': ' '/SOCKS port:/ {print $2}' | tr -d ' \r')"
        [ -z "$host" ] || [ "$host" = "0.0.0.0" ] && host="127.0.0.1"
        [ -z "$port" ] && port="1080"
        echo "--socks5-hostname ${host}:${port}"
    else
        tun_if="$(echo "$cfg" | awk -F': ' '/TUN interface name:/ {print $2}' | tr -d ' \r')"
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
        curl $arg -s -m 5 "$url" >/dev/null 2>&1 && return 0
    done
    return 1
}

get_current_loc() {
    $CLI status 2>/dev/null | sed -n 's/.*Connected to \(.*\) in .*/\1/p' | tr 'A-Z' 'a-z'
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

last_auto_loc=""
manual_logged=0

connect_best() {
    check_conn "" || { log_msg "No base internet, waiting..."; return 1; }
    vpn_arg="$(get_vpn_curl_arg)"
    for loc in $LOCATIONS; do
        kill_cli
        if $CLI connect -l "$loc" >/dev/null 2>&1; then
            sleep 3
            if check_conn "$vpn_arg"; then
                last_auto_loc="$loc"
                manual_logged=0
                log_msg "Connected and verified: $loc ($vpn_arg)"
                return 0
            fi
        fi
    done
    kill_cli
    if $CLI connect >/dev/null 2>&1; then
        sleep 3
        if check_conn "$vpn_arg"; then
            cur="$(get_current_loc)"
            last_auto_loc="$cur"
            manual_logged=0
            log_msg "Fallback to auto location: ${cur:-unknown} ($vpn_arg)"
            return 0
        fi
    fi
    log_msg "All connection attempts failed"
    return 1
}

log_msg "Manager v3 started (CLI: $CLI, mode: $(get_vpn_curl_arg))"
fails=0
fallback_timer=0

while true; do
    vpn_arg="$(get_vpn_curl_arg)"
    if check_conn "$vpn_arg"; then
        fails=0
        cur_loc="$(get_current_loc)"
        if is_preferred_loc "$cur_loc"; then
            last_auto_loc=""
            manual_logged=0
            fallback_timer=0
        elif [ -n "$last_auto_loc" ] && [ "$cur_loc" != "$last_auto_loc" ]; then
            fallback_timer=0
            if [ "$manual_logged" -eq 0 ]; then
                log_msg "Manual location detected ($cur_loc), pausing failback timer"
                manual_logged=1
            fi
        else
            fallback_timer=$((fallback_timer + CHECK_INTERVAL))
            if [ "$fallback_timer" -ge "$FAILBACK_INTERVAL" ]; then
                log_msg "On fallback ($cur_loc), checking primary..."
                connect_best
                fallback_timer=0
            fi
        fi
        sleep "$CHECK_INTERVAL"
    else
        fails=$((fails + 1))
        if [ "$fails" -ge 3 ]; then
            log_msg "VPN unresponsive (3 checks failed via $vpn_arg), reconnecting..."
            last_auto_loc=""
            manual_logged=0
            connect_best
            fails=0
            fallback_timer=0
            sleep "$CHECK_INTERVAL"
        else
            sleep 10
        fi
    fi
done
