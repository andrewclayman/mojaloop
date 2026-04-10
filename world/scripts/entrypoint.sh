#!/bin/bash
set -e
echo "=== Mojaloop ml-core-test-harness DinD World starting ==="

export COMPOSE_PROFILES=merchant-registry

echo "[1/4] Starting Docker daemon..."
supervisord -c /etc/supervisor/supervisord-infra.conf

echo "[2/4] Waiting for Docker daemon..."
for i in $(seq 1 60); do
    docker info >/dev/null 2>&1 && break
    sleep 2
done

echo "[3/4] Pulling images (first boot can take a while — ~50 services)..."
cd /opt/world
docker compose pull 2>&1 | tail -15

echo "[4/4] Starting docker-compose with COMPOSE_PROFILES=$COMPOSE_PROFILES..."
docker compose up -d 2>&1 | tail -20

# Start app supervisord (agent tier-1 access)
supervisord -c /etc/supervisor/supervisord.conf

echo "=== Mojaloop World ready ==="
docker compose ps

exec tail -f /var/log/supervisor/supervisord-infra.log
