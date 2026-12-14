# =============================================================================
# Helper : Exécuter un script SQL sur le cluster TiDB via un conteneur mysql
# (Utile si le client CLI `mysql` n'est pas installé localement sous Windows)
#
# Usage :
#   .\02-cluster-ha\scripts\run_sql.ps1 -File sql\01_schema_et_donnees.sql
#   .\02-cluster-ha\scripts\run_sql.ps1 -File sql\04_optimisation_indexes.sql -Password "RootTidbPass2026!"
# =============================================================================
param(
    [Parameter(Mandatory=$true)]
    [string]$File,
    [string]$User = "root",
    [string]$Password = "",
    [string]$Network = "tidb-ha_tidb-net",
    [string]$DbHost = "haproxy",
    [int]$Port = 4000
)

if (-not (Test-Path $File)) {
    Write-Error "Fichier SQL introuvable : $File"
    exit 1
}

$sqlContent = Get-Content -Raw -Encoding UTF8 $File
$mysqlArgs = @("-h", $DbHost, "-P", "$Port", "-u", $User, "--comments")
if ($Password -ne "") {
    $mysqlArgs += "-p$Password"
}

Write-Host "Exécution de $File sur ${DbHost}:${Port} (user=$User)..." -ForegroundColor Cyan
$sqlContent | docker run --rm -i --network $Network mysql:8.0 mysql @mysqlArgs
