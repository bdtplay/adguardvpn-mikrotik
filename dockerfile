FROM alpine:latest

ENV USER=root

RUN apk add --no-cache curl tar iproute2 ca-certificates bash gcompat libstdc++ && \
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
