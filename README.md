# Projet Administration de Base de Données — TiDB

Mise en œuvre complète d'un cluster **TiDB v8.5 LTS** (Distributed SQL / NewSQL compatible MySQL) couvrant l'étude théorique, la prise en main, la haute disponibilité, la sécurité, les sauvegardes S3 (MinIO), les tests de panne, l'optimisation backend, l'observabilité Prometheus/Grafana, la recherche vectorielle avec Google Gemini et le déploiement Ansible.

---

## Architecture du cluster HA (`02-cluster-ha/`)

```text
          Client Python / Backend FastAPI (app_backend)
                             │
                       HAProxy (:4000)         [Stats :8404/stats]
                        /           \
             tidb0 (:4001)       tidb1 (:4002)   <-- Couche SQL stateless
                  \                 /
      ┌────────────┴───────────────┴────────────┐
      ▼                                         ▼
  PD Cluster (Quorum Raft x3)         TiKV Cluster (Stockage Raft x3)
  pd0 (:2379/dashboard), pd1, pd2     tikv0, tikv1, tikv2 (tikv.toml borné)
                                                │
                                                ▼ (Raft Learner)
                                           tiflash0 (HTAP + HNSW Vector)

  Services transverses :
  - MinIO S3 (:9000 / Console :9001)  -> Backups Hot (BR), Incrémental (BR), Cold (tar.gz)
  - Prometheus (:9090) + Grafana (:3000) -> Métriques temps réel PD, TiKV, TiDB, TiFlash
```

---

## Structure du dépôt

```text
.
├── docs/
│   ├── 01_presentation_tidb.md         # Section 1 : Étude complète (Use cases, Archi, vs Oracle, On-Prem vs Cloud)
│   └── 02_guide_tp_et_commandes.md     # Guide pas-à-pas exécutable pour toutes les démos (Sections 2, 3, 4)
├── 01-single-node/
│   ├── docker-compose.yml              # Section 2 : Instance unique TiDB (mode UniStore)
│   └── test_connexion.py               # Test de connexion Python (PyMySQL) et paramètres serveur
├── 02-cluster-ha/
│   ├── docker-compose.yml              # Section 3 & 4 : Cluster complet HA + TiFlash + MinIO + Monitoring
│   ├── config/                         # tikv.toml, tiflash*.toml, haproxy.cfg, prometheus.yml, Grafana dashboard
│   └── scripts/                        # check_cluster, run_sql, backup_hot, backup_incremental, backup_cold, restore_s3
├── sql/
│   ├── 01_schema_et_donnees.sql        # Base shop_db, 3 tables (clients, produits, commandes), types & jointures
│   ├── 02_particularites_tidb.sql      # Tests AUTO_RANDOM, HTAP TiFlash, Time Travel, Online DDL
│   ├── 03_securite_users.sql           # Politique moindre privilège (root, app_backend, app_readonly, dba_backup)
│   └── 04_optimisation_indexes.sql     # EXPLAIN ANALYZE avant/après + indexes composites et couvrants
├── scripts/
│   ├── seeder_faker.py                 # Seeding massif Faker + mesure débit d'insertion
│   ├── failover_writer.py              # Client d'insertion continue pour mesurer les pertes pendant les pannes
│   ├── benchmark_optimisation.py       # Comparaison chiffrée avant/après indexes
│   └── gemini_embeddings.py            # Section 4 : Embeddings Google Gemini + TiDB Vector Search (HNSW)
├── backend/
│   ├── main.py & db.py                 # Mini API REST FastAPI (Swagger UI sur :8000/docs, user app_backend)
│   └── Dockerfile
└── infra/ansible/
    ├── inventory.ini                   # Inventaire cible VM Linux
    └── playbook.yml                    # Section 4 : Déploiement automatisé Docker + TiDB + cron backup S3
```

---

## Correspondance avec le barème

| Section | Point du cahier des charges | Fichiers correspondants |
| :--- | :--- | :--- |
| **1. Présentation** | Présentation, Use cases, Architecture interne, Particularités, vs Oracle, On-Prem vs Cloud | `docs/01_presentation_tidb.md` |
| **2. Prise en main** | Instance unique + connexion CLI/driver | `01-single-node/docker-compose.yml`, `01-single-node/test_connexion.py` |
| **2. Prise en main** | 3 tables, types de données, manipulation, jointures | `sql/01_schema_et_donnees.sql` |
| **2. Prise en main** | Particularités de TiDB avec tests pratiques | `sql/02_particularites_tidb.sql` |
| **3. Pratique** | Cluster HA (3 PD, 3 TiKV, 2 TiDB, HAProxy) + vérification état | `02-cluster-ha/docker-compose.yml`, `02-cluster-ha/scripts/check_cluster.ps1` |
| **3. Pratique** | Sécurisation backend / base, users, privilèges limités | `sql/03_securite_users.sql`, `backend/db.py` |
| **3. Pratique** | Backups Hot, Cold et Incrémental vers MinIO (S3) + Restore | `02-cluster-ha/scripts/backup_*.ps1`, `restore_s3.ps1` |
| **3. Pratique** | Seeding massif avec Faker + observation perf | `scripts/seeder_faker.py` |
| **3. Pratique** | Simulation de panne (1 nœud puis cluster complet) + recovery | `scripts/failover_writer.py`, `docs/02_guide_tp_et_commandes.md` |
| **3. Pratique** | Optimisation backend (étude requêtes, indexes, `EXPLAIN ANALYZE`) | `sql/04_optimisation_indexes.sql`, `scripts/benchmark_optimisation.py`, `backend/main.py` |
| **4. Avancé** | IA & Embeddings avec API Google Gemini + TiDB Vector HNSW | `scripts/gemini_embeddings.py`, `backend/main.py` |
| **4. Avancé** | Script de déploiement Ansible | `infra/ansible/playbook.yml` |
| **4. Avancé** | Observabilité Prometheus + Grafana avec TiDB | `02-cluster-ha/config/prometheus.yml`, `02-cluster-ha/config/grafana/` |

---

## Démarrage rapide (Cluster HA)

```powershell
# 1. Configurer l'environnement
Copy-Item .env.example .env

# 2. Démarrer le cluster TiDB HA + MinIO + Prometheus + Grafana
docker compose -f 02-cluster-ha\docker-compose.yml up -d

# 3. Vérifier l'état du cluster
.\02-cluster-ha\scripts\check_cluster.ps1

# 4. Créer la base, sécuriser les comptes et charger des données
.\02-cluster-ha\scripts\run_sql.ps1 -File sql\01_schema_et_donnees.sql
.\02-cluster-ha\scripts\run_sql.ps1 -File sql\03_securite_users.sql
```

Pour le déroulé détaillé de toutes les manipulations et scénarios de panne, consulter [`docs/02_guide_tp_et_commandes.md`](docs/02_guide_tp_et_commandes.md).
