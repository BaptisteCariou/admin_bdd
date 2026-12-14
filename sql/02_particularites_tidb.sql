-- =============================================================================
-- Section 2 - Particularités de TiDB avec tests pratiques
-- =============================================================================
-- Ce script démontre 5 fonctionnalités propres à TiDB :
--   1. AUTO_RANDOM (répartition des écritures pour éviter les write hotspots)
--   2. Inspection distribuée des Regions et des nœuds du cluster en SQL
--   3. HTAP : réplica colonnaire TiFlash pour accélérer les requêtes analytiques
--   4. Time Travel / Stale Read via AS OF TIMESTAMP (grâce au MVCC)
--   5. Online DDL non bloquant + suivi via ADMIN SHOW DDL JOBS
-- =============================================================================

USE shop_db;

-- -----------------------------------------------------------------------------
-- 1. AUTO_RANDOM vs AUTO_INCREMENT (anti-hotspot sur stockage distribué TiKV)
-- -----------------------------------------------------------------------------
-- Dans une base distribuée par plages de clés (Regions), une clé primaire
-- auto-incrémentée concentre toutes les nouvelles écritures sur la dernière
-- Region (= hotspot). AUTO_RANDOM place des bits aléatoires en poids fort.
SELECT id, client_id, montant_total
FROM commandes
LIMIT 5;

-- Observation de la répartition physique des Regions de la table commandes
SHOW TABLE commandes REGIONS;

-- -----------------------------------------------------------------------------
-- 2. Introspection du cluster distribué directement en SQL
-- -----------------------------------------------------------------------------
SELECT TYPE, INSTANCE, STATUS_ADDRESS, VERSION, START_TIME
FROM INFORMATION_SCHEMA.CLUSTER_INFO
ORDER BY TYPE, INSTANCE;

-- -----------------------------------------------------------------------------
-- 3. HTAP avec TiFlash (stockage ligne TiKV + stockage colonne TiFlash)
--    (Nécessite le cluster HA avec le conteneur tiflash0 démarré)
-- -----------------------------------------------------------------------------
ALTER TABLE commandes SET TIFLASH REPLICA 1;

-- Vérifier que la synchronisation du réplica colonnaire atteint PROGRESS = 1
SELECT TABLE_SCHEMA, TABLE_NAME, REPLICA_COUNT, AVAILABLE, PROGRESS
FROM INFORMATION_SCHEMA.TIFLASH_REPLICA
WHERE TABLE_SCHEMA = 'shop_db' AND TABLE_NAME = 'commandes';

-- Comparaison du plan d'exécution entre TiKV (ligne) et TiFlash (colonne)
EXPLAIN ANALYZE
SELECT /*+ READ_FROM_STORAGE(TIKV[commandes]) */
    statut, COUNT(*) AS nb, SUM(montant_total) AS ca
FROM commandes
GROUP BY statut;

EXPLAIN ANALYZE
SELECT /*+ READ_FROM_STORAGE(TIFLASH[commandes]) */
    statut, COUNT(*) AS nb, SUM(montant_total) AS ca
FROM commandes
GROUP BY statut;

-- -----------------------------------------------------------------------------
-- 4. Time Travel / Stale Read (lecture dans le passé via MVCC)
-- -----------------------------------------------------------------------------
-- On mémorise l'horodatage avant modification (fenêtre par défaut = 10 min)
SET @ts_avant = NOW(3);
SELECT @ts_avant AS instant_capture;

-- On effectue une modification temporaire sur un produit
UPDATE produits SET prix = 999.99 WHERE id = 1;

-- Valeur actuelle (modifiée)
SELECT id, nom, prix FROM produits WHERE id = 1;

-- Lecture dans le passé à l'instant @ts_avant : on retrouve l'ancien prix !
SELECT id, nom, prix
FROM produits AS OF TIMESTAMP @ts_avant
WHERE id = 1;

-- On remet le prix d'origine
UPDATE produits SET prix = 89.90 WHERE id = 1;

-- -----------------------------------------------------------------------------
-- 5. Online DDL (changement de schéma sans bloquer les lectures/écritures)
-- -----------------------------------------------------------------------------
-- TiDB implémente l'algorithme Google F1 : les ALTER TABLE s'exécutent en ligne.
ALTER TABLE clients ADD COLUMN IF NOT EXISTS code_postal VARCHAR(10) NULL;

-- Historique des opérations DDL exécutées sur le cluster
ADMIN SHOW DDL JOBS 5;
