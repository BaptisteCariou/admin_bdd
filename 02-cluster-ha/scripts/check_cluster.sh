#!/usr/bin/env bash
# =============================================================================
# Section 3 - Vérification de l'état du cluster TiDB (Linux / macOS / WSL)
# Usage : bash 02-cluster-ha/scripts/check_cluster.sh
# =============================================================================
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "=== 1. Conteneurs Docker ==="
docker compose -f "$SCRIPT_DIR/../docker-compose.yml" ps

echo -e "\n=== 2. PD Leader & Membres ==="
curl -s http://127.0.0.1:2379/pd/api/v1/members | grep -oE '"name":"[^"]+"|"client_urls":\[[^]]+\]' || echo "PD injoignable"

echo -e "\n=== 3. Stores TiKV / TiFlash ==="
curl -s http://127.0.0.1:2379/pd/api/v1/stores | grep -oE '"address":"[^"]+"|"state_name":"[^"]+"|"region_count":[0-9]+' || echo "Stores injoignables"

echo -e "\n=== 4. Serveurs TiDB ==="
for port in 10080 10081; do
  echo -n "Port $port : "
  curl -s "http://127.0.0.1:${port}/status" || echo "DOWN"
  echo ""
done
