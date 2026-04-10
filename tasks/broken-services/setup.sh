#!/bin/bash
set +e
export COMPOSE_PROFILES=merchant-registry
# Wait for compose to be up
for i in $(seq 1 60); do
    cd /opt/world && docker compose ps | grep -q 'Up' && break
    sleep 5
done

# Stop several core payments services
cd /opt/world
docker compose stop central-ledger ml-api-adapter quoting-service account-lookup-service payerfsp-sdk 2>&1 | tail -10

echo "Setup complete - 5 services stopped"
