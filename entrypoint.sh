#!/bin/sh

VPN_CLI="/opt/adguardvpn_cli/adguardvpn-cli"
[ ! -x "$VPN_CLI" ] && VPN_CLI="$(command -v adguardvpn-cli)"

configure_vpn_routing() {
    vpn_priority=30801
    main_priority=$(ip rule show | grep "lookup main" | head -1 | awk '{print $1}' | tr -d ':')
    default_priority=$(ip rule show | grep "lookup default" | head -1 | awk '{print $1}' | tr -d ':')

    if ([ -n "$main_priority" ] && [ "$main_priority" -le "$vpn_priority" ]) || \
       ([ -n "$default_priority" ] && [ "$default_priority" -le "$vpn_priority" ]); then
        [ -n "$main_priority" ] && ip rule del priority "$main_priority" 2>/dev/null || true
        [ -n "$default_priority" ] && ip rule del priority "$default_priority" 2>/dev/null || true
        ip rule add from all lookup main priority 32766
        ip rule add from all lookup default priority 32767
    fi

    echo 1 > /proc/sys/net/ipv4/ip_forward 2>/dev/null || true
    echo 1 > /proc/sys/net/ipv6/conf/all/forwarding 2>/dev/null || true
}

configure_vpn_routing

if [ ! -f /root/.vpn-initialized ]; then
    $VPN_CLI config set-change-system-dns off
    $VPN_CLI config set-tun-routing-mode auto
    $VPN_CLI config set-crash-reporting on
    touch /root/.vpn-initialized
fi

# Удаляем возможный старый PID-файл, оставшийся на диске после рестарта контейнера
rm -f /var/run/agvpn-manager.pid 2>/dev/null
/usr/local/bin/agvpn-manager.sh >/dev/null 2>&1 &

tail -f /dev/null
