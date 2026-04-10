#!/bin/bash
export COMPOSE_PROFILES=merchant-registry
cd /opt/world
sudo COMPOSE_PROFILES=merchant-registry docker compose start central-ledger ml-api-adapter quoting-service account-lookup-service payerfsp-sdk
sleep 30
echo "Done"
