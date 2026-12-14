# =============================================================================
# Section 3 - Backup INCRÉMENTAL du cluster TiDB vers MinIO (S3) via BR
# =============================================================================
# Sauvegarde uniquement les modifications (clées/valeurs + DDL) survenues depuis
# le timestamp --lastbackupts enregistré lors du dernier backup HOT/incrémental.
#
# Prérequis : avoir exécuté backup_hot.ps1 au moins une fois.
# Usage :
#   .\02-cluster-ha\scripts\backup_incremental.ps1
# =============================================================================
param(
    [string]$LastBackupTs = "",
    [string]$MinioUser = "minioadmin",
    [string]$MinioPass = "minioadmin123",
    [string]$Bucket = "tidb-backups",
    [string]$Network = "tidb-ha_tidb-net"
)

$ErrorActionPreference = "Stop"
$StateDir = Join-Path $PSScriptRoot "..\.."
$TsFile = Join-Path $StateDir ".last_backup_ts"

if (-not $LastBackupTs) {
    if (-not (Test-Path $TsFile)) {
        Write-Error "Fichier .last_backup_ts introuvable. Lancez d'abord backup_hot.ps1 ou passez -LastBackupTs."
        exit 1
    }
    $LastBackupTs = (Get-Content -Raw $TsFile).Trim()
}

$Timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$BackupPath = "s3://$Bucket/inc-$Timestamp"

Write-Host "=== Backup INCRÉMENTAL depuis TS=$LastBackupTs vers $BackupPath ===" -ForegroundColor Cyan

docker run --rm --network $Network `
    -e AWS_ACCESS_KEY_ID=$MinioUser `
    -e AWS_SECRET_ACCESS_KEY=$MinioPass `
    pingcap/br:v8.5.0 /br backup full `
    --pd "pd0:2379" `
    --lastbackupts $LastBackupTs `
    --storage $BackupPath `
    --s3.endpoint "http://minio:9000" `
    --s3.provider "minio" `
    --send-credentials-to-tikv=true

# Mise à jour du timestamp pour chaîner un autre backup incrémental ensuite
$decodeOutput = docker run --rm --network $Network `
    -e AWS_ACCESS_KEY_ID=$MinioUser `
    -e AWS_SECRET_ACCESS_KEY=$MinioPass `
    pingcap/br:v8.5.0 /br validate decode `
    --field="end-version" `
    --storage $BackupPath `
    --s3.endpoint "http://minio:9000" `
    --s3.provider "minio"

$NewTs = ($decodeOutput | Where-Object { $_ -match '^\d+$' } | Select-Object -Last 1).Trim()
if ($NewTs) {
    Set-Content -Path $TsFile -Value $NewTs -NoNewline
    Write-Host "Backup INCRÉMENTAL terminé avec succès !" -ForegroundColor Green
    Write-Host "  Chemin S3          : $BackupPath"
    Write-Host "  Nouveau lastbackupts: $NewTs"
}
