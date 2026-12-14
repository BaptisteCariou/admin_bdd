# =============================================================================
# Section 3 - Vérification de l'état et de la connectivité du cluster TiDB
# Usage : .\02-cluster-ha\scripts\check_cluster.ps1
# =============================================================================

$ErrorActionPreference = "Continue"

Write-Host "=== 1. État des conteneurs Docker ===" -ForegroundColor Cyan
docker compose -f "$PSScriptRoot\..\docker-compose.yml" ps --format "table {{.Name}}\t{{.Status}}\t{{.Ports}}"

Write-Host "`n=== 2. Quorum PD (Placement Driver) et Leader actuel ===" -ForegroundColor Cyan
try {
    $pd = Invoke-RestMethod -Uri "http://127.0.0.1:2379/pd/api/v1/members" -TimeoutSec 5
    Write-Host "Leader PD actuel : $($pd.leader.name) ($($pd.leader.client_urls -join ', '))" -ForegroundColor Green
    foreach ($m in $pd.members) {
        $role = if ($m.name -eq $pd.leader.name) { "LEADER" } else { "FOLLOWER" }
        Write-Host ("  - {0,-6} | {1,-8} | {2}" -f $m.name, $role, ($m.client_urls -join ", "))
    }
} catch {
    Write-Host "Impossible de joindre l'API PD sur http://127.0.0.1:2379 : $_" -ForegroundColor Red
}

Write-Host "`n=== 3. Noeuds de stockage TiKV / TiFlash (Stores) ===" -ForegroundColor Cyan
try {
    $stores = Invoke-RestMethod -Uri "http://127.0.0.1:2379/pd/api/v1/stores" -TimeoutSec 5
    Write-Host "Nombre de stores enregistrés : $($stores.count)"
    foreach ($s in $stores.stores) {
        $addr = $s.store.address
        $state = $s.store.state_name
        $regions = $s.status.region_count
        $leaders = $s.status.leader_count
        $color = if ($state -eq "Up") { "Green" } else { "Yellow" }
        Write-Host ("  - Store #{0} | {1,-18} | État: {2,-12} | Regions: {3,3} | Leaders Raft: {4,3}" -f $s.store.id, $addr, $state, $regions, $leaders) -ForegroundColor $color
    }
} catch {
    Write-Host "Impossible de lire les stores TiKV : $_" -ForegroundColor Red
}

Write-Host "`n=== 4. Serveurs SQL TiDB (tidb0 & tidb1) ===" -ForegroundColor Cyan
foreach ($item in @(@{Name="tidb0"; Port=10080}, @{Name="tidb1"; Port=10081})) {
    try {
        $st = Invoke-RestMethod -Uri "http://127.0.0.1:$($item.Port)/status" -TimeoutSec 3
        Write-Host ("  - {0} (port HTTP {1}) : UP | version {2} | connexions={3}" -f $item.Name, $item.Port, $st.version, $st.connections) -ForegroundColor Green
    } catch {
        Write-Host ("  - {0} (port HTTP {1}) : DOWN / injoignable" -f $item.Name, $item.Port) -ForegroundColor Red
    }
}

Write-Host "`n=== 5. Interfaces Web utiles ===" -ForegroundColor Cyan
Write-Host "  - TiDB Dashboard : http://127.0.0.1:2379/dashboard"
Write-Host "  - HAProxy Stats  : http://127.0.0.1:8404/stats"
Write-Host "  - MinIO Console  : http://127.0.0.1:9001"
Write-Host "  - Prometheus     : http://127.0.0.1:9090"
Write-Host "  - Grafana        : http://127.0.0.1:3000"
