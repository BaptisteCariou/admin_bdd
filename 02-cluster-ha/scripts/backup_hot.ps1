# =============================================================================
# Section 3 - Backup HOT (à chaud) du cluster TiDB vers MinIO (S3) via BR
# =============================================================================
# BR (Backup & Restore) s'appuie sur les snapshots MVCC de TiKV : le cluster
# reste 100% disponible en lecture et en écriture pendant toute la sauvegarde.
#
# Usage :
#   .\02-cluster-ha\scripts\backup_hot.ps1
# =============================================================================
param(
    [string]$MinioUser = "minioadmin",
    [string]$MinioPass = "minioadmin123",
    [string]$Bucket = "tidb-backups",
    [string]$Network = "tidb-ha_tidb-net"
)

$ErrorActionPreference = "Stop"
$Timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$BackupPath = "s3://$Bucket/hot-$Timestamp"
$StateDir = Join-Path $PSScriptRoot "..\.."

Write-Host "=== Backup HOT (Full Snapshot) vers $BackupPath ===" -ForegroundColor Cyan

docker run --rm --network $Network `
    -e AWS_ACCESS_KEY_ID=$MinioUser `
    -e AWS_SECRET_ACCESS_KEY=$MinioPass `
    pingcap/br:v8.5.0 /br backup full `
    --pd "pd0:2379" `
    --storage $BackupPath `
    --s3.endpoint "http://minio:9000" `
    --s3.provider "minio" `
    --send-credentials-to-tikv=true

# Récupération du timestamp de fin (end-version) pour le prochain backup incrémental
Write-Host "`nExtraction du timestamp de référence (end-version) pour les backups incrémentaux..." -ForegroundColor Cyan
$decodeOutput = docker run --rm --network $Network `
    -e AWS_ACCESS_KEY_ID=$MinioUser `
    -e AWS_SECRET_ACCESS_KEY=$MinioPass `
    pingcap/br:v8.5.0 /br validate decode `
    --field="end-version" `
    --storage $BackupPath `
    --s3.endpoint "http://minio:9000" `
    --s3.provider "minio"

$LastTs = ($decodeOutput | Where-Object { $_ -match '^\d+$' } | Select-Object -Last 1).Trim()

if ($LastTs) {
    Set-Content -Path (Join-Path $StateDir ".last_backup_ts") -Value $LastTs -NoNewline
    Set-Content -Path (Join-Path $StateDir ".last_full_backup") -Value "hot-$Timestamp" -NoNewline
    Write-Host "Backup HOT terminé avec succès !" -ForegroundColor Green
    Write-Host "  Chemin S3      : $BackupPath"
    Write-Host "  lastbackupts   : $LastTs (sauvegardé dans .last_backup_ts)"
} else {
    Write-Warning "Backup terminé mais impossible d'extraire end-version automatiquement. Sortie BR :"
    Write-Host $decodeOutput
}
