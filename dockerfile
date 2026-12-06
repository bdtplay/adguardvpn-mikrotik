FROM --platform=linux/arm64 alpine:latest

RUN apk add --no-cache curl tar iproute2 ca-certificates bash gcompat libstdc++

RUN curl -fsSL "https://agrd.io" -o /tmp/adguardvpn.tar.gz && \
    mkdir -p /opt/adguardvpn_cli && \
    tar -xzf /tmp/adguardvpn.tar.gz -C /opt/adguardvpn_cli --strip-components=2 && \
    chmod +x /opt/adguardvpn_cli/adguardvpn-cli && \
    ln -sf /opt/adguardvpn_cli/adguardvpn-cli /usr/local/bin/adguardvpn-cli && \
    rm -f /tmp/adguardvpn.tar.gz

COPY agvpn-manager.sh /usr/local/bin/agvpn-manager.sh
COPY entrypoint.sh /usr/local/bin/entrypoint.sh

RUN chmod +x /usr/local/bin/agvpn-manager.sh /usr/local/bin/entrypoint.sh

ENTRYPOINT ["/usr/local/bin/entrypoint.sh"]
