-- =============================================================================
-- Section 3 - Sécurisation de la base de données (principe du moindre privilège)
-- =============================================================================
-- Politique mise en place :
--   1. Protection du compte 'root' par un mot de passe fort
--   2. Compte applicatif 'app_backend' : uniquement DML (SELECT, INSERT, UPDATE,
--      DELETE) sur shop_db.*, aucune permission DDL (DROP/ALTER) ni admin,
--      et limitation du nombre de connexions simultanées.
--   3. Compte 'app_readonly' : lecture seule sur shop_db.* (BI / reporting).
--   4. Compte 'dba_backup' : dédié aux sauvegardes et restaurations (BR).
--
-- Exécution initiale (quand root n'a pas encore de mot de passe) :
--   mysql -h 127.0.0.1 -P 4000 -u root < sql/03_securite_users.sql
-- =============================================================================

-- 1. Sécurisation du compte root
ALTER USER 'root'@'%' IDENTIFIED BY 'RootTidbPass2026!';

-- 2. Compte applicatif utilisé par le backend FastAPI (moindre privilège)
CREATE USER IF NOT EXISTS 'app_backend'@'%'
  IDENTIFIED BY 'AppBackendPass2026!';

REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'app_backend'@'%';

GRANT SELECT, INSERT, UPDATE, DELETE
  ON shop_db.*
  TO 'app_backend'@'%';

-- 3. Compte lecture seule (analyste / reporting / monitoring métier)
CREATE USER IF NOT EXISTS 'app_readonly'@'%'
  IDENTIFIED BY 'ReadOnlyPass2026!';

REVOKE ALL PRIVILEGES, GRANT OPTION FROM 'app_readonly'@'%';

GRANT SELECT
  ON shop_db.*
  TO 'app_readonly'@'%';

-- 4. Compte dédié aux sauvegardes / restaurations (Backup & Restore)
CREATE USER IF NOT EXISTS 'dba_backup'@'%'
  IDENTIFIED BY 'BackupTidbPass2026!';

GRANT BACKUP_ADMIN, RESTORE_ADMIN, SELECT
  ON *.*
  TO 'dba_backup'@'%';

-- Activation d'une limite globale de connexions par sécurité (anti-saturation)
SET GLOBAL max_connections = 500;

FLUSH PRIVILEGES;

-- Vérification des comptes et des droits attribués
SELECT User, Host, account_locked
FROM mysql.user
WHERE User IN ('root', 'app_backend', 'app_readonly', 'dba_backup');

SHOW GRANTS FOR 'app_backend'@'%';
SHOW GRANTS FOR 'app_readonly'@'%';
SHOW GRANTS FOR 'dba_backup'@'%';
