FROM alpine:latest

ENV USER=root \
    HOME=/root \
    TZ=Europe/Moscow \
    LOCATIONS="london manchester helsinki warsaw prague amsterdam frankfurt berlin vienna stockholm tallinn riga vilnius zurich paris" \
    PREFERRED_COUNT=1 \
    FAILBACK_INTERVAL=900 \
    FAILBACK_MAX_INTERVAL=3600 \
    CHECK_INTERVAL=60 \
    FAIL_COOLDOWN=180 \
    CONNECT_TIMEOUT=35 \
    LOG_TO_STDOUT=1

RUN apk add --no-cache curl tar iproute2 ca-certificates bash gcompat libstdc++ tzdata && \
    mkdir -p /opt/adguardvpn_cli /root/.local/share/adguardvpn-cli && \
    curl -fsSL https://raw.githubusercontent.com/AdguardTeam/AdGuardVPNCLI/master/scripts/release/install.sh | sh -s -- -v -a y && \
    rm -f /usr/local/bin/adguardvpn-cli

COPY agvpn-manager.sh /usr/local/bin/agvpn-manager.sh
COPY entrypoint.sh /usr/local/bin/entrypoint.sh

RUN cat << 'EOF' > /usr/local/bin/adguardvpn-cli
#!/bin/sh
STATE_DIR="/root/.local/share/adguardvpn-cli"
FLAG_FILE="$STATE_DIR/.agvpn_auto_enabled"
MANUAL_FILE="$STATE_DIR/.agvpn_manual_loc"
REAL_CLI="/opt/adguardvpn_cli/adguardvpn-cli"

mkdir -p "$STATE_DIR"

case "$1" in
    connect)
        touch "$FLAG_FILE"
        rm -f "$MANUAL_FILE"
        prev=""
        for arg in "$@"; do
            case "$arg" in
                -l=*)
                    echo "${arg#-l=}" | tr 'A-Z' 'a-z' > "$MANUAL_FILE"
                    break
                    ;;
                --location=*)
                    echo "${arg#--location=}" | tr 'A-Z' 'a-z' > "$MANUAL_FILE"
                    break
                    ;;
            esac
            if [ "$prev" = "-l" ] || [ "$prev" = "--location" ]; then
                echo "$arg" | tr 'A-Z' 'a-z' > "$MANUAL_FILE"
                break
            fi
            prev="$arg"
        done
        ;;
    disconnect)
        rm -f "$FLAG_FILE" "$MANUAL_FILE"
        ;;
esac

exec "$REAL_CLI" "$@"
EOF

RUN chmod +x /usr/local/bin/agvpn-manager.sh /usr/local/bin/entrypoint.sh /usr/local/bin/adguardvpn-cli

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
