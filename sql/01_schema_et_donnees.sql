-- =============================================================================
-- Section 2 - Prise en main : Création de la base, 3 tables, types de données,
--             insertions, manipulations et jointures.
-- =============================================================================
-- Exécution :
--   mysql -h 127.0.0.1 -P 4000 -u root < sql/01_schema_et_donnees.sql
-- =============================================================================

CREATE DATABASE IF NOT EXISTS shop_db
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;

USE shop_db;

-- Nettoyage optionnel pour rejouer le script proprement
DROP TABLE IF EXISTS commandes;
DROP TABLE IF EXISTS produits;
DROP TABLE IF EXISTS clients;

-- -----------------------------------------------------------------------------
-- Table 1 : clients
-- Types démontrés : INT, VARCHAR, BOOLEAN, JSON, DATETIME
-- -----------------------------------------------------------------------------
CREATE TABLE clients (
    id INT AUTO_INCREMENT PRIMARY KEY,
    nom VARCHAR(100) NOT NULL,
    email VARCHAR(150) NOT NULL UNIQUE,
    ville VARCHAR(80) NOT NULL,
    actif BOOLEAN NOT NULL DEFAULT TRUE,
    preferences JSON NULL,
    date_inscription DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- -----------------------------------------------------------------------------
-- Table 2 : produits
-- Types démontrés : INT, VARCHAR, TEXT, DECIMAL(10,2), ENUM, DATETIME
-- (Note : une colonne VECTOR(768) sera ajoutée en Section 4 pour Gemini)
-- -----------------------------------------------------------------------------
CREATE TABLE produits (
    id INT AUTO_INCREMENT PRIMARY KEY,
    nom VARCHAR(150) NOT NULL,
    categorie VARCHAR(80) NOT NULL,
    description TEXT NOT NULL,
    prix DECIMAL(10, 2) NOT NULL,
    stock INT NOT NULL DEFAULT 0,
    statut ENUM('disponible', 'rupture', 'archive') NOT NULL DEFAULT 'disponible',
    cree_le DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- -----------------------------------------------------------------------------
-- Table 3 : commandes
-- Types démontrés : BIGINT AUTO_RANDOM (spécificité TiDB anti-hotspot),
--                   clés étrangères, DECIMAL, ENUM, TIMESTAMP
-- -----------------------------------------------------------------------------
CREATE TABLE commandes (
    id BIGINT AUTO_RANDOM PRIMARY KEY,
    client_id INT NOT NULL,
    produit_id INT NOT NULL,
    quantite INT NOT NULL DEFAULT 1,
    montant_total DECIMAL(10, 2) NOT NULL,
    statut ENUM('en_attente', 'payee', 'expediee', 'annulee') NOT NULL DEFAULT 'en_attente',
    date_commande TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CONSTRAINT fk_commandes_client FOREIGN KEY (client_id) REFERENCES clients(id),
    CONSTRAINT fk_commandes_produit FOREIGN KEY (produit_id) REFERENCES produits(id)
);

-- -----------------------------------------------------------------------------
-- Insertions d'exemple
-- -----------------------------------------------------------------------------
INSERT INTO clients (nom, email, ville, preferences) VALUES
('Alice Martin',   'alice.martin@example.com',   'Lyon',      '{"newsletter": true, "langue": "fr"}'),
('Karim Benali',   'karim.benali@example.com',   'Paris',     '{"newsletter": false, "langue": "fr"}'),
('Claire Dubois',  'claire.dubois@example.com',  'Toulouse',  '{"newsletter": true, "theme": "clair"}'),
('Lucas Bernard',  'lucas.bernard@example.com',  'Nantes',    '{"newsletter": true}');

INSERT INTO produits (nom, categorie, description, prix, stock, statut) VALUES
('Clavier mécanique TKL',    'Informatique', 'Clavier mécanique compact switches tactiles rétroéclairé', 89.90,  45, 'disponible'),
('Écran 27 pouces 144Hz',    'Informatique', 'Moniteur IPS QHD 27 pouces adapté bureautique et jeu',    279.00, 18, 'disponible'),
('Casque audio sans fil',    'Audio',        'Casque Bluetooth à réduction de bruit active 30h',        149.50, 30, 'disponible'),
('Sac à dos PC 16 pouces',   'Accessoires',  'Sac imperméable renforcé avec compartiment ordinateur',    54.00, 60, 'disponible'),
('SSD NVMe 1 To',            'Stockage',     'Disque SSD M.2 PCIe Gen4 haute vitesse lecture 5000 Mo/s', 79.00, 25, 'disponible');

INSERT INTO commandes (client_id, produit_id, quantite, montant_total, statut) VALUES
(1, 1, 1,  89.90, 'expediee'),
(1, 5, 2, 158.00, 'payee'),
(2, 2, 1, 279.00, 'expediee'),
(3, 3, 1, 149.50, 'en_attente'),
(3, 4, 1,  54.00, 'payee'),
(4, 1, 1,  89.90, 'annulee');

-- -----------------------------------------------------------------------------
-- Manipulations de base (UPDATE / DELETE / JSON)
-- -----------------------------------------------------------------------------
-- Mise à jour du statut d'une commande
UPDATE commandes
SET statut = 'payee'
WHERE client_id = 3 AND statut = 'en_attente';

-- Décrémentation de stock
UPDATE produits
SET stock = stock - 1
WHERE id = 3 AND stock > 0;

-- Interrogation d'un champ JSON
SELECT nom, ville, JSON_EXTRACT(preferences, '$.newsletter') AS abonne_newsletter
FROM clients;

-- -----------------------------------------------------------------------------
-- Jointures entre les 3 tables
-- -----------------------------------------------------------------------------
-- 1) Liste détaillée des commandes (INNER JOIN sur les 3 tables)
SELECT
    co.id AS commande_id,
    cl.nom AS client,
    cl.ville,
    pr.nom AS produit,
    pr.categorie,
    co.quantite,
    co.montant_total,
    co.statut,
    co.date_commande
FROM commandes co
INNER JOIN clients cl  ON co.client_id  = cl.id
INNER JOIN produits pr ON co.produit_id = pr.id
ORDER BY co.date_commande DESC;

-- 2) Chiffre d'affaires par client (LEFT JOIN + agrégation)
SELECT
    cl.nom,
    cl.ville,
    COUNT(co.id) AS nb_commandes,
    COALESCE(SUM(CASE WHEN co.statut <> 'annulee' THEN co.montant_total ELSE 0 END), 0) AS ca_valide
FROM clients cl
LEFT JOIN commandes co ON cl.id = co.client_id
GROUP BY cl.id, cl.nom, cl.ville
ORDER BY ca_valide DESC;

-- 3) Ventes par catégorie de produit
SELECT
    pr.categorie,
    COUNT(co.id) AS nb_ventes,
    SUM(co.quantite) AS total_unites,
    SUM(co.montant_total) AS ca_categorie
FROM produits pr
INNER JOIN commandes co ON pr.id = co.produit_id
WHERE co.statut IN ('payee', 'expediee')
GROUP BY pr.categorie
HAVING ca_categorie > 50
ORDER BY ca_categorie DESC;
