# Generic DinD World — runs docker-compose inside a privileged container
# Run with: docker run -d --privileged --name <world> -p <port>:<port> <image>:0.0.1

FROM ubuntu:24.04

ENV DEBIAN_FRONTEND=noninteractive
ENV LANG=C.UTF-8

# Install Docker CE + tooling
RUN apt-get update && apt-get install -y \
    sudo supervisor curl wget vim nano less jq procps ca-certificates gnupg \
    iptables iproute2 uidmap python3 python3-aiohttp \
    && install -m 0755 -d /etc/apt/keyrings \
    && curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc \
    && chmod a+r /etc/apt/keyrings/docker.asc \
    && echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo $VERSION_CODENAME) stable" \
       | tee /etc/apt/sources.list.d/docker.list > /dev/null \
    && apt-get update \
    && apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin \
    && apt-get clean && rm -rf /var/lib/apt/lists/*

# Model user
RUN groupadd model 2>/dev/null || true && \
    useradd -m -g model -s /bin/bash model && \
    echo "model ALL=(root) NOPASSWD: /usr/bin/supervisorctl, /usr/bin/docker" >> /etc/sudoers && \
    usermod -aG docker model

# Copy world content (compose file + scripts)
COPY world/configs/ /opt/world/
COPY world/supervisord.conf /etc/supervisor/supervisord.conf
COPY world/supervisord-infra.conf /etc/supervisor/supervisord-infra.conf
COPY world/scripts/ /opt/scripts/
RUN chmod +x /opt/scripts/*.sh && \
    mkdir -p /var/log/supervisor /etc/supervisor/conf.d /var/lib/docker && \
    chmod 0700 /etc/supervisor/supervisord-infra.conf && \
    chmod 0700 /opt/scripts/ && \
    chown -R model:model /opt/world

VOLUME /var/lib/docker

EXPOSE 3001 4001 4002 5050 6060

ENTRYPOINT []
CMD ["bash", "/opt/scripts/entrypoint.sh"]
