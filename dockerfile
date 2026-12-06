FROM --platform=linux/arm64 alpine:latest

ENV USER=root

RUN apk add --no-cache curl tar iproute2 ca-certificates bash gcompat libstdc++ && \
    mkdir -p /opt/adguardvpn_cli && \
    curl -fsSL https://raw.githubusercontent.com/AdguardTeam/AdGuardVPNCLI/master/scripts/release/install.sh | sh -s -- -v -y && \
    ln -sf /opt/adguardvpn_cli/adguardvpn-cli /usr/local/bin/adguardvpn-cli

COPY agvpn-manager.sh /usr/local/bin/agvpn-manager.sh
COPY entrypoint.sh /usr/local/bin/entrypoint.sh

RUN chmod +x /usr/local/bin/agvpn-manager.sh /usr/local/bin/entrypoint.sh

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
