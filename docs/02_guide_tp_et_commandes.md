# Guide complet pas-à-pas — Projet Administration TiDB

Ce guide reprend dans l'ordre exact toutes les manipulations à exécuter pour valider les **Sections 2, 3 et 4** du barème sur Windows (PowerShell + Docker Desktop).

> **Conseil RAM (Windows / WSL2)** : le cluster de base est configuré avec des limites strictes (`cpus` et `mem_limit`) pour tourner autour de **2,5–3 Go de RAM**. Les composants lourds (Grafana/Prometheus, TiFlash, Backend) sont activés **à la demande** via des profils Docker Compose (`--profile monitoring`, `--profile analytics`, `--profile app`).

---

## 0. Préparation initiale (une seule fois)

```powershell
# 1. Créer le fichier .env à partir du modèle
Copy-Item .env.example .env

# 2. Créer l'environnement virtuel Python et installer les dépendances
python -m venv .venv
.\.venv\Scripts\Activate.ps1
pip install -r scripts\requirements.txt
pip install -r backend\requirements.txt
```

*(Optionnel mais recommandé sous Windows)* : pour éviter que WSL2 ne monopolise la RAM, crée `C:\Users\bapti\.wslconfig` avec :
```ini
[wsl2]
memory=6GB
processors=4
swap=2GB

[experimental]
autoMemoryReclaim=gradual
```
Puis exécute `wsl --shutdown` et relance Docker Desktop.

---

## Section 2 — Prise en main (instance unique)

### 2.1 Démarrer une seule instance TiDB (mode UniStore)
```powershell
docker compose -f 01-single-node\docker-compose.yml up -d
docker compose -f 01-single-node\docker-compose.yml logs --tail=15
```

### 2.2 Tester la connexion depuis Python (`PyMySQL`)
```powershell
python 01-single-node\test_connexion.py
```

### 2.3 Tester la connexion depuis le terminal (client MySQL via Docker)
```powershell
docker run --rm -it --network 01-single-node_default mysql:8.0 mysql -h tidb-single -P 4000 -u root -e "SELECT VERSION(), CURRENT_USER();"
```

### 2.4 Créer la base `shop_db`, les 3 tables, les données et les jointures
```powershell
.\02-cluster-ha\scripts\run_sql.ps1 -File sql\01_schema_et_donnees.sql -Network 01-single-node_default -DbHost tidb-single
```

### 2.5 Nettoyer l'instance unique avant de lancer le cluster HA (libère le port `4000`)
```powershell
docker compose -f 01-single-node\docker-compose.yml down -v
```

---

## Section 3 — Application pratique (Cluster HA)

### 3.1 Démarrer le cluster HA de base
Démarre **3 PD + 3 TiKV + 2 TiDB + HAProxy (:4000) + MinIO S3 (:9000/:9001)** :
```powershell
docker compose -f 02-cluster-ha\docker-compose.yml up -d
Start-Sleep -Seconds 20
```

### 3.2 Vérifier la connectivité et l'état du cluster
```powershell
.\02-cluster-ha\scripts\check_cluster.ps1
```
**Résultat attendu** :
- 3 membres PD (`1 LEADER`, `2 FOLLOWER`)
- 3 stores TiKV en état `Up`
- `tidb0` et `tidb1` en état `UP`

Interfaces accessibles dans le navigateur :
- **TiDB Dashboard** : `http://127.0.0.1:2379/dashboard`
- **HAProxy Stats** : `http://127.0.0.1:8404/stats`
- **MinIO Console** : `http://127.0.0.1:9001` (`minioadmin` / `minioadmin123`)

### 3.3 Créer le schéma `shop_db` sur le cluster HA
```powershell
.\02-cluster-ha\scripts\run_sql.ps1 -File sql\01_schema_et_donnees.sql
```

### 3.4 Appliquer la politique de sécurité (mots de passe + comptes restreints)
```powershell
.\02-cluster-ha\scripts\run_sql.ps1 -File sql\03_securite_users.sql
```
Vérifier que l'utilisateur applicatif `app_backend` n'a **pas** le droit de supprimer une table :
```powershell
docker run --rm --network tidb-ha_tidb-net mysql:8.0 mysql -h haproxy -P 4000 -u app_backend -pAppBackendPass2026! shop_db -e "DROP TABLE clients;"
```
*Résultat attendu : `ERROR 1142 (42000): DROP command denied to user 'app_backend'@'%'`.*

### 3.5 Seeding massif avec Faker + observation des performances
```powershell
python scripts\seeder_faker.py --clients 3000 --produits 500 --commandes 50000 --user root --password "RootTidbPass2026!"
```

### 3.6 Optimisation pour le backend (étude avant / après indexes)
```powershell
# Mesure automatique des latences et des plans EXPLAIN avant et après création des 3 indexes
python scripts\benchmark_optimisation.py --user root --password "RootTidbPass2026!"
```
Puis lancer le mini backend FastAPI (connecté avec `app_backend`) :
```powershell
uvicorn backend.main:app --reload --port 8000
```
Tester les endpoints dans **Swagger UI** : `http://127.0.0.1:8000/docs`
- `GET /health`
- `GET /produits?categorie=Informatique&prix_min=50&prix_max=200`
- `GET /clients/42/commandes`
- `POST /commandes`
- `GET /stats/ca-30j`

### 3.7 Sauvegardes vers MinIO S3 (Hot, Incrémental, Cold)
```powershell
# 1) Backup HOT (à chaud, sans coupure) via pingcap/br -> MinIO S3
.\02-cluster-ha\scripts\backup_hot.ps1

# 2) Insérer une nouvelle donnée pour créer un delta
docker run --rm --network tidb-ha_tidb-net mysql:8.0 mysql -h haproxy -P 4000 -u root -pRootTidbPass2026! shop_db -e "INSERT INTO clients (nom, email, ville) VALUES ('Client Delta', 'delta@example.com', 'Bordeaux');"

# 3) Backup INCRÉMENTAL (uniquement les changements depuis .last_backup_ts) -> MinIO S3
.\02-cluster-ha\scripts\backup_incremental.ps1

# 4) Backup COLD (arrêt propre -> archive tar.gz des volumes -> upload MinIO -> redémarrage)
.\02-cluster-ha\scripts\backup_cold.ps1

# 5) Lister les sauvegardes disponibles dans MinIO
.\02-cluster-ha\scripts\restore_s3.ps1
```

### 3.8 Simulation de pannes avec écriture continue (Failover + Recovery)

Ouvrir **deux terminaux PowerShell** :

**Terminal 1** — Lancer le client Python d'insertion continue :
```powershell
python scripts\failover_writer.py --user root --password "RootTidbPass2026!" --interval 0.3
```

**Terminal 2** — Scénario 1 : Panne d'une machine (bascule automatique HA) :
```powershell
# Couper le nœud SQL tidb0 (HAProxy bascule sur tidb1)
docker stop tidb0
Start-Sleep -Seconds 10

# Couper aussi un nœud de stockage tikv0 (le quorum Raft 2/3 continue de servir)
docker stop tikv0
Start-Sleep -Seconds 10

# Vérifier l'état du cluster dégradé mais opérationnel
.\02-cluster-ha\scripts\check_cluster.ps1

# Remettre les nœuds en ligne
docker start tikv0 tidb0
Start-Sleep -Seconds 10
```

**Terminal 2** — Scénario 2 : Panne totale du cluster puis reprise :
```powershell
# Arrêt complet du cluster TiDB
docker compose -f 02-cluster-ha\docker-compose.yml stop tidb0 tidb1 tikv0 tikv1 tikv2 pd0 pd1 pd2
Start-Sleep -Seconds 12

# Redémarrage complet
docker compose -f 02-cluster-ha\docker-compose.yml start pd0 pd1 pd2 tikv0 tikv1 tikv2 tidb0 tidb1
Start-Sleep -Seconds 15
```
Arrêter le Terminal 1 avec `Ctrl+C` pour afficher le bilan complet (requêtes envoyées, validées, perdues, durée de coupure, `COUNT(*)` réel en base).

**Test de restauration complète depuis MinIO S3** :
```powershell
# Simuler une perte totale de la base shop_db
docker run --rm --network tidb-ha_tidb-net mysql:8.0 mysql -h haproxy -P 4000 -u root -pRootTidbPass2026! -e "DROP DATABASE shop_db;"

# Restaurer le backup HOT + Incrémental (adapter les noms affichés par restore_s3.ps1)
.\02-cluster-ha\scripts\restore_s3.ps1 -FullBackup "hot-YYYYMMDD-HHMMSS" -IncrementalBackup "inc-YYYYMMDD-HHMMSS"
```

---

## Section 4 — Sujets avancés (profils à la demande)

### 4.1 Observabilité Prometheus + Grafana
Activer le profil `monitoring` :
```powershell
docker compose -f 02-cluster-ha\docker-compose.yml --profile monitoring up -d
```
- **Prometheus** : `http://127.0.0.1:9090/targets`
- **Grafana** : `http://127.0.0.1:3000` (`admin` / `admin`) -> dossier **TiDB** -> **TiDB Cluster Overview**

### 4.2 Particularités TiFlash (HTAP) + IA & Embeddings Google Gemini (HNSW)
Activer le profil `analytics` (démarre `tiflash0`) :
```powershell
docker compose -f 02-cluster-ha\docker-compose.yml --profile analytics up -d
Start-Sleep -Seconds 15
```
1. Tester les particularités TiDB (HTAP TiFlash, `AUTO_RANDOM`, Time Travel, Online DDL) :
   ```powershell
   .\02-cluster-ha\scripts\run_sql.ps1 -File sql\02_particularites_tidb.sql -Password "RootTidbPass2026!"
   ```
2. Renseigner `GEMINI_API_KEY=...` dans `.env`, puis vectoriser et interroger le catalogue :
   ```powershell
   python scripts\gemini_embeddings.py --index --limit 25 --user root --password "RootTidbPass2026!"
   python scripts\gemini_embeddings.py --query "matériel audio pour isoler du bruit en voyage" --user root --password "RootTidbPass2026!"
   ```

### 4.3 Déploiement automatisé avec Ansible
Consulter [infra/ansible/README.md](file:///c:/Users/bapti/abd/infra/ansible/README.md) et [infra/ansible/playbook.yml](file:///c:/Users/bapti/abd/infra/ansible/playbook.yml).

---

## Arrêt propre en fin de session

```powershell
# Arrêter tous les services (sans perdre les données)
docker compose -f 02-cluster-ha\docker-compose.yml --profile monitoring --profile analytics --profile app stop

# Ou tout supprimer (conteneurs + volumes) pour repartir de zéro
docker compose -f 02-cluster-ha\docker-compose.yml --profile monitoring --profile analytics --profile app down -v
```
