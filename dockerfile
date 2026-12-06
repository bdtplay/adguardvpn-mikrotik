FROM --platform=linux/arm64 alpine:latest

RUN apk add --no-cache curl iproute2 ca-certificates bash gcompat libstdc++

RUN yes | sh -c "$(curl -fsSL https://raw.githubusercontent.com/AdguardTeam/AdGuardVPNCLI/master/scripts/release/install.sh)" -- -v && \
    ln -sf /opt/adguardvpn_cli/adguardvpn-cli /usr/local/bin/adguardvpn-cli

COPY agvpn-manager.sh /usr/local/bin/agvpn-manager.sh
COPY entrypoint.sh /usr/local/bin/entrypoint.sh

RUN chmod +x /usr/local/bin/agvpn-manager.sh /usr/local/bin/entrypoint.sh

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
