# =============================================================================
# Section 3 - Backup COLD (à froid) du cluster TiDB vers MinIO (S3)
# =============================================================================
# Principe d'une sauvegarde à froid :
#   1. Arrêt propre des services de base de données (interruption de service)
#   2. Archivage cohérent des volumes disque bruts (PD + TiKV) en .tar.gz
#   3. Envoi de l'archive dans le bucket S3 MinIO (tidb-backups/cold/)
#   4. Redémarrage du cluster
#
# Usage :
#   .\02-cluster-ha\scripts\backup_cold.ps1
# =============================================================================
param(
    [string]$MinioUser = "minioadmin",
    [string]$MinioPass = "minioadmin123",
    [string]$Bucket = "tidb-backups",
    [string]$Network = "tidb-ha_tidb-net"
)

$ErrorActionPreference = "Stop"
$ComposeFile = Join-Path $PSScriptRoot "..\docker-compose.yml"
$Timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
$ArchiveName = "cold-backup-$Timestamp.tar.gz"
$LocalBackupDir = Join-Path $PSScriptRoot "..\..\backups"
New-Item -ItemType Directory -Force -Path $LocalBackupDir | Out-Null
$LocalBackupDirAbs = (Resolve-Path $LocalBackupDir).Path

Write-Host "=== [1/4] Arrêt propre du cluster TiDB (fenêtre de maintenance COLD) ===" -ForegroundColor Yellow
docker compose -f $ComposeFile stop tidb0 tidb1 tiflash0 tikv0 tikv1 tikv2 pd0 pd1 pd2

try {
    Write-Host "`n=== [2/4] Archivage des volumes persistants (PD + TiKV) ===" -ForegroundColor Cyan
    docker run --rm `
        -v tidb-ha_pd0_data:/src/pd0:ro `
        -v tidb-ha_pd1_data:/src/pd1:ro `
        -v tidb-ha_pd2_data:/src/pd2:ro `
        -v tidb-ha_tikv0_data:/src/tikv0:ro `
        -v tidb-ha_tikv1_data:/src/tikv1:ro `
        -v tidb-ha_tikv2_data:/src/tikv2:ro `
        -v "${LocalBackupDirAbs}:/out" `
        alpine:3.20 `
        tar -czf "/out/$ArchiveName" -C /src .

    Write-Host "`n=== [3/4] Upload de l'archive vers MinIO (s3://$Bucket/cold/$ArchiveName) ===" -ForegroundColor Cyan
    docker run --rm --network $Network `
        -v "${LocalBackupDirAbs}:/backup:ro" `
        --entrypoint /bin/sh `
        pgsty/mc:latest -c "mc alias set local http://minio:9000 $MinioUser $MinioPass && mc cp /backup/$ArchiveName local/$Bucket/cold/$ArchiveName"

    Write-Host "Archive COLD envoyée sur MinIO : s3://$Bucket/cold/$ArchiveName" -ForegroundColor Green
}
finally {
    Write-Host "`n=== [4/4] Redémarrage du cluster TiDB ===" -ForegroundColor Cyan
    docker compose -f $ComposeFile start pd0 pd1 pd2 tikv0 tikv1 tikv2 tidb0 tidb1 tiflash0
}

Write-Host "`nBackup COLD terminé et cluster redémarré." -ForegroundColor Green
