-- =============================================================================
-- Section 3 - Optimisation des bases de données pour l'application backend
-- =============================================================================
-- À exécuter APRÈS le seeding Faker (scripts/seeder_faker.py) pour observer
-- un vrai écart entre TableFullScan et IndexRangeScan sur ~50 000+ commandes.
-- =============================================================================

USE shop_db;

-- -----------------------------------------------------------------------------
-- ÉTAPE 1 : Étude des requêtes du backend AVANT optimisation
-- -----------------------------------------------------------------------------
-- Requête A : Historique des commandes récentes d'un client (page profil)
EXPLAIN ANALYZE
SELECT id, produit_id, quantite, montant_total, statut, date_commande
FROM commandes
WHERE client_id = 42
ORDER BY date_commande DESC
LIMIT 20;

-- Requête B : Tableau de bord admin - commandes payées sur les 30 derniers jours
EXPLAIN ANALYZE
SELECT COUNT(*) AS nb_commandes, SUM(montant_total) AS ca_30j
FROM commandes
WHERE statut = 'payee'
  AND date_commande >= NOW() - INTERVAL 30 DAY;

-- Requête C : Filtrage catalogue par catégorie et plage de prix
EXPLAIN ANALYZE
SELECT id, nom, prix, stock
FROM produits
WHERE categorie = 'Informatique'
  AND prix BETWEEN 50 AND 200
ORDER BY prix ASC
LIMIT 20;

-- -----------------------------------------------------------------------------
-- ÉTAPE 2 : Création des indexes ciblés (composites et couvrants)
-- -----------------------------------------------------------------------------
-- Index composite (client_id, date_commande) : élimine le scan complet et le tri
CREATE INDEX idx_commandes_client_date
  ON commandes (client_id, date_commande);

-- Index couvrant (statut, date_commande, montant_total) : évite même le double
-- accès table (IndexLookUp) pour le calcul du chiffre d'affaires !
CREATE INDEX idx_commandes_statut_date_montant
  ON commandes (statut, date_commande, montant_total);

-- Index composite pour le filtrage catalogue du backend
CREATE INDEX idx_produits_categorie_prix
  ON produits (categorie, prix);

-- Mise à jour des statistiques de l'optimiseur CBO (Cost-Based Optimizer)
ANALYZE TABLE clients;
ANALYZE TABLE produits;
ANALYZE TABLE commandes;

-- -----------------------------------------------------------------------------
-- ÉTAPE 3 : Vérification APRÈS optimisation (EXPLAIN ANALYZE)
-- -----------------------------------------------------------------------------
-- Requête A : doit utiliser idx_commandes_client_date (IndexRangeScan)
EXPLAIN ANALYZE
SELECT id, produit_id, quantite, montant_total, statut, date_commande
FROM commandes
WHERE client_id = 42
ORDER BY date_commande DESC
LIMIT 20;

-- Requête B : doit utiliser idx_commandes_statut_date_montant (IndexReader seul)
EXPLAIN ANALYZE
SELECT COUNT(*) AS nb_commandes, SUM(montant_total) AS ca_30j
FROM commandes
WHERE statut = 'payee'
  AND date_commande >= NOW() - INTERVAL 30 DAY;

-- Requête C : doit utiliser idx_produits_categorie_prix
EXPLAIN ANALYZE
SELECT id, nom, prix, stock
FROM produits
WHERE categorie = 'Informatique'
  AND prix BETWEEN 50 AND 200
ORDER BY prix ASC
LIMIT 20;
