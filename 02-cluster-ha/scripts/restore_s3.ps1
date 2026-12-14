# =============================================================================
# Section 3 - Restauration depuis MinIO (S3) via BR (Full + Incrémental)
# =============================================================================
# Usage :
#   1) Lister les sauvegardes disponibles dans MinIO :
#      .\02-cluster-ha\scripts\restore_s3.ps1
#   2) Restaurer un backup complet (ex: hot-20261214-160000) :
#      .\02-cluster-ha\scripts\restore_s3.ps1 -FullBackup "hot-20261214-160000"
#   3) Restaurer un backup complet + un incrémental par-dessus :
#      .\02-cluster-ha\scripts\restore_s3.ps1 -FullBackup "hot-20261214-160000" -IncrementalBackup "inc-20261214-160500"
# =============================================================================
param(
    [string]$FullBackup = "",
    [string]$IncrementalBackup = "",
    [string]$MinioUser = "minioadmin",
    [string]$MinioPass = "minioadmin123",
    [string]$Bucket = "tidb-backups",
    [string]$Network = "tidb-ha_tidb-net"
)

$ErrorActionPreference = "Stop"

if (-not $FullBackup) {
    Write-Host "=== Sauvegardes disponibles dans MinIO (bucket $Bucket) ===" -ForegroundColor Cyan
    docker run --rm --network $Network `
        --entrypoint /bin/sh `
        pgsty/mc:latest -c "mc alias set local http://minio:9000 $MinioUser $MinioPass >/dev/null && mc ls local/$Bucket/"
    Write-Host "`nRelancez avec : .\restore_s3.ps1 -FullBackup <dossier_hot> [-IncrementalBackup <dossier_inc>]" -ForegroundColor Yellow
    exit 0
}

Write-Host "=== [1] Restauration du backup complet : s3://$Bucket/$FullBackup ===" -ForegroundColor Cyan
docker run --rm --network $Network `
    -e AWS_ACCESS_KEY_ID=$MinioUser `
    -e AWS_SECRET_ACCESS_KEY=$MinioPass `
    pingcap/br:v8.5.0 /br restore full `
    --pd "pd0:2379" `
    --storage "s3://$Bucket/$FullBackup" `
    --s3.endpoint "http://minio:9000" `
    --s3.provider "minio" `
    --send-credentials-to-tikv=true

if ($IncrementalBackup) {
    Write-Host "`n=== [2] Application du backup incrémental : s3://$Bucket/$IncrementalBackup ===" -ForegroundColor Cyan
    docker run --rm --network $Network `
        -e AWS_ACCESS_KEY_ID=$MinioUser `
        -e AWS_SECRET_ACCESS_KEY=$MinioPass `
        pingcap/br:v8.5.0 /br restore full `
        --pd "pd0:2379" `
        --storage "s3://$Bucket/$IncrementalBackup" `
        --s3.endpoint "http://minio:9000" `
        --s3.provider "minio" `
        --send-credentials-to-tikv=true
}

Write-Host "`nRestauration terminée avec succès !" -ForegroundColor Green
