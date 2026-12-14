# Section 1 — Présentation technique de TiDB

Ce document regroupe les éléments d'analyse de la **Section 1** du projet (présentation, cas d'usage réels, architecture interne, particularités, comparaison avec Oracle Database et étude On-Premise vs Cloud).

---

## 1. Présentation de la base de données

**TiDB** (*Titanium Database*) est un SGBD relationnel distribué open-source (licence Apache 2.0), développé par **PingCAP** depuis 2015 et inspiré par les architectures de Google Spanner et Google F1. Il appartient à la famille des bases **NewSQL / Distributed SQL** : il combine la garantie transactionnelle **ACID** et le langage **SQL** d'une base relationnelle classique avec la **scalabilité horizontale** et la tolérance aux pannes habituellement associées au NoSQL.

Ses caractéristiques principales :
- **Compatible avec le protocole MySQL 8.0** (port par défaut `4000`) : les drivers (`PyMySQL`, `mysql-connector`, JDBC, ORM) et outils classiques fonctionnent sans réécriture applicative lourde.
- **Séparation calcul / stockage** : la couche SQL (stateless) et la couche de stockage (stateful) montent en charge indépendamment.
- **HTAP (*Hybrid Transactional and Analytical Processing*)** : capable de traiter sur un même cluster des écritures transactionnelles rapides (OLTP) et des requêtes analytiques lourdes (OLAP) sans pipeline ETL intermédiaire.

---

## 2. Cas d'usage réels en entreprise (Use Cases)

TiDB est principalement adopté par des entreprises qui atteignent les limites d'un serveur MySQL unique (ou d'un sharding MySQL manuel devenu trop lourd à maintenir) :

| Entreprise | Secteur | Problème initial | Utilisation de TiDB et résultats observés |
| :--- | :--- | :--- | :--- |
| **Bolt** | Mobilité / VTC (100M+ utilisateurs) | Saturation de MySQL, couplage calcul/stockage et complexité de maintenance sur des milliers de microservices. | Migration des microservices critiques (commandes, paiements) vers TiDB : **35 000+ QPS** en moyenne, suppression du sharding manuel et baisse des coûts d'infra. |
| **Flipkart** | E-commerce Inde (400M+ utilisateurs) | Pics massifs lors des ventes flash (*Big Billion Days*) sur des clusters MySQL monolithiques. | Utilisation de TiDB sur les services de fidélité et commandes : montée en charge validée jusqu'à **1M QPS** et **82 % de réduction d'empreinte disque** grâce à la compression TiKV. |
| **Pinterest** | Réseau social / Pub | Clusters Apache HBase coûteux sur des milliers de VM, sans transactions ACID ni index secondaires natifs. | Adoption de TiDB après benchmark de >10 moteurs sur du trafic réel : gains ACID + indexation secondaire et **réduction des coûts >80 %** sur certains workloads. |
| **Square (Block)** | Fintech / Paiements | Croissance rapide de *Square Message* sur MySQL, latence croissante et migrations de schéma risquées. | Remplacement par TiDB pour les transactions distribuées sans sharding applicatif et les changements de schéma en ligne (Online DDL) sans coupure. |
| **Databricks** | Plateforme Data / IA | Besoin de gérer un nombre massif de tables de métadonnées avec une forte concurrence. | TiDB auto-hébergé sur Kubernetes : baisse des coûts matériels et **QPS multiplié jusqu'à 10x** selon leur retour d'expérience public. |
| **Shopee** | E-commerce Asie | Très fort volume transactionnel et saisonnalité forte sur les ventes. | Cluster distribué TiDB utilisé pour absorber les pics sans ré-architecture applicative. |

*Sources : études de cas officielles PingCAP (`pingcap.com/case-studies`), conférences TiDB User Day / KubeCon et blogs d'ingénierie des entreprises citées.*

---

## 3. Architecture interne (processus, fichiers de configuration et de données)

Un cluster TiDB repose sur **quatre types de processus** distincts, qui communiquent en gRPC / HTTP :

```text
          Clients / Backend (protocole MySQL :4000)
                             │
                       [ HAProxy ]
                        /       \
               [ tidb0 ]         [ tidb1 ]        <-- Couche SQL (stateless, Go)
                   │                 │
         ┌─────────┴─────────────────┴─────────┐
         ▼                                     ▼
  [ PD0 / PD1 / PD2 ]               [ TiKV0 / TiKV1 / TiKV2 ]   <-- Stockage ligne (Rust + RocksDB + Raft)
  (Placement Driver,                          │
   etcd + TSO + Scheduler)                    ▼ (réplication Raft Learner asynchrone)
                                         [ TiFlash0 ]           <-- Stockage colonne (C++ / OLAP + HNSW)
```

### 3.1 Rôle des processus
1. **TiDB Server (`tidb-server`, écrit en Go)** — *Couche SQL stateless* :
   - Écoute sur le port `4000` (MySQL) et `10080` (statut HTTP / métriques Prometheus).
   - Parse les requêtes SQL, optimise le plan d'exécution (CBO : *Cost-Based Optimizer*), traduit les opérations en lectures/écritures clé-valeur distribuées vers TiKV/TiFlash.
   - Ne stocke aucune donnée métier sur disque : on peut ajouter ou supprimer des nœuds TiDB à chaud.
2. **PD (`pd-server`, écrit en Go)** — *Placement Driver (cerveau du cluster)* :
   - Déployé en 3 nœuds minimum (quorum Raft basé sur **etcd** embarqué, ports `2379` client / `2380` peer).
   - Distribue les timestamps globaux strictement croissants (**TSO** — *Timestamp Oracle*) nécessaires au MVCC et aux transactions distribuées (protocole Percolator 2PC).
   - Suit la topologie et déclenche l'équilibrage automatique des données (déplacement des *Regions* et des *Leaders* Raft).
   - Héberge aussi l'interface d'administration **TiDB Dashboard** (`http://pd0:2379/dashboard`).
3. **TiKV (`tikv-server`, écrit en Rust)** — *Moteur de stockage distribué transactionnel* :
   - Ports `20160` (gRPC interne) et `20180` (métriques Prometheus).
   - Stocke les données sous forme de paires `(clé, valeur)` triées et découpées en plages appelées **Regions** (~96 Mo par défaut).
   - Chaque Region est répliquée sur 3 nœuds TiKV différents via un groupe **Raft** (1 Leader + 2 Followers).
   - Persiste localement sur disque via **RocksDB** (arbre LSM) en utilisant 3 *Column Families* : `default` (valeurs), `write` (versions MVCC validées), `lock` (verrous de transactions en cours).
4. **TiFlash (`tiflash`, écrit en C++ + proxy Rust)** — *Moteur colonnaire HTAP & Vectoriel* :
   - Reçoit les écritures de TiKV en temps réel en tant que **Raft Learner** (ne ralentit donc pas le quorum OLTP).
   - Stocke les tables en format colonne (DeltaTree), idéal pour les agrégations (`SUM`, `GROUP BY`) et les index vectoriels **HNSW**.

### 3.2 Fichiers de configuration et fichiers de données

| Composant | Fichier de configuration | Fichiers de données sur disque (`--data-dir`) |
| :--- | :--- | :--- |
| **TiDB** | `tidb.toml` (ports, limites mémoire requête, sécurité TLS, logs) | Aucun fichier de données métier (uniquement logs / fichiers temporaires de tri). |
| **PD** | `pd.toml` (seuils de rééquilibrage, nombre de réplicas Raft, TSO) | `member/wal/` (journaux WAL etcd), `member/snap/` (snapshots métadonnées cluster). |
| **TiKV** | `tikv.toml` (`memory-usage-limit`, `storage.block-cache.capacity`, timers Raft) | `db/` (fichiers `.sst` RocksDB, `MANIFEST`, `CURRENT`), `raft/` ou `raft-engine/` (logs Raft persistés), `snap/` (snapshots de transfert de Region). |
| **TiFlash** | `tiflash.toml` + `tiflash-learner.toml` (chemins stockage, port métriques `8234`) | `data/t_*` (segments colonnaires DeltaTree + index HNSW), `tiflash-learner/` (état Raft proxy). |

---

## 4. Particularités qui poussent les entreprises à choisir TiDB

1. **Scalabilité horizontale transparente (fin du sharding manuel)** : le découpage en Regions et leur rééquilibrage sont entièrement automatiques. L'application continue de voir une seule base SQL classique.
2. **Haute disponibilité native (RPO = 0, RTO quelques secondes)** : la réplication synchrone Raft (3 copies) garantit qu'un nœud TiKV ou PD peut tomber sans perte de données validées.
3. **HTAP sur le même cluster (TiKV + TiFlash)** : possibilité d'exécuter de l'analytique en temps réel sur les données opérationnelles sans impacter les temps de réponse OLTP ni gérer un ETL séparé.
4. **Compatibilité MySQL** : courbe d'apprentissage réduite pour les développeurs et les DBA connaissant MySQL/MariaDB.
5. **Online DDL non bloquant** : les `ALTER TABLE` (ajout de colonne ou d'index) suivent l'algorithme Google F1 sans verrouiller la table en production.
6. **Fonctionnalités modernes intégrées** : `AUTO_RANDOM` (suppression des points chauds d'écriture), *Time Travel* (`AS OF TIMESTAMP` grâce au MVCC), et **Vector Search HNSW** natif depuis v8.4/v8.5 pour les cas d'usage IA/RAG.

---

## 5. Comparaison avec Oracle Database

Oracle Database reste la référence historique dans les grands comptes (banques, assurances, ERP critiques), mais son modèle économique et architectural diffère fortement de TiDB.

| Critère | TiDB (Open Source / Enterprise) | Oracle Database (Enterprise Edition) |
| :--- | :--- | :--- |
| **Coût et licences** | **Gratuit en open-source (Apache 2.0)**. Support commercial ou TiDB Cloud facturé à l'usage. Très accessible aux startups/PME. | **Très élevé** : licences par cœur processeur (souvent >40 000 \$ par processeur en Enterprise Edition) + options payantes (RAC, Partitioning, Diagnostics) + maintenance annuelle (~22 %). |
| **Scalabilité** | **Horizontale native (scale-out)** sur des serveurs standards (x86/ARM) : il suffit d'ajouter des nœuds TiKV/TiDB. | Principalement **verticale (scale-up)** ; la haute disponibilité multi-nœuds passe par **Oracle RAC** (stockage partagé SAN coûteux et complexe). |
| **Maturité & écosystème** | Produit moderne (~10 ans), très fort en cloud-native / Kubernetes / microservices. Moins de fonctions procédurales héritées (pas de PL/SQL). | **45+ ans de maturité**, écosystème énorme (PL/SQL, RMAN, Data Guard, GoldenGate, outils d'audit avancés), très fort pour les progiciels legacy. |
| **Compatibilité SQL** | Compatible MySQL 8.0 (procédures stockées très limitées, pas de triggers complexes). | Dialecte Oracle SQL + PL/SQL complet, triggers, packages et vues matérialisées très riches. |
| **Administration** | Automatisée via **TiUP**, **TiDB Operator (K8s)** et métriques Prometheus/Grafana natives. | Nécessite souvent des DBA Oracle spécialisés ; outillage très complet mais lourd. |

**En résumé** :
- **Avantages Oracle** : richesse fonctionnelle inégalée (PL/SQL, sécurité/audit avancé, optimisation très fine pour les applications legacy), fiabilité éprouvée sur des décennies.
- **Inconvénients Oracle** : coût prohibitif pour les startups/PME, risque d'audit de licence (*vendor lock-in*), complexité de mise à l'échelle horizontale.
- **Avantages TiDB** : coût d'entrée nul en open-source, scale-out natif, HTAP intégré, cloud-native.
- **Inconvénients TiDB** : latence unitaire légèrement supérieure sur de toutes petites bases (coût du réseau + consensus Raft), pas de PL/SQL ni de triggers.

---

## 6. Comparaison On-Premise vs Cloud (Self-Managed vs TiDB Cloud / Amazon Aurora)

Pour déployer une base distribuée comme TiDB (ou un équivalent managé comme Amazon Aurora pour MySQL), trois approches existent :

| Dimension | Local / Bare-Metal On-Premise | VM Cloud (IaaS auto-géré : EC2, OVH) | DBaaS Managé (TiDB Cloud / Amazon Aurora) |
| :--- | :--- | :--- | :--- |
| **Modèle de coût** | **CapEx** élevé (achat serveurs NVMe, réseau 10GbE, salle, électricité) amorti sur 3–5 ans. | **OpEx** mensuel prévisible (prix des VM + disques SSD + trafic réseau). | **OpEx** à l'usage : TiDB Cloud *Serverless* démarre gratuit (free tier jusqu'à 25 GiB + 250M RU/mois) et scale à zéro ; *Dedicated* facturé à l'heure (~0,40–1 \$+/h par nœud selon gabarit). |
| **Coût caché (TCO)** | **Élevé** : temps DBA/SRE pour mises à jour, pannes matérielles, sauvegardes, sur-dimensionnement pour les pics. | **Moyen à élevé** : le matériel est géré par le cloud, mais toute l'administration TiDB (patching, HA, backups, monitoring) reste à la charge de l'équipe. | **Faible** : sauvegardes automatiques, PITR, mises à jour sans coupure, monitoring et auto-healing inclus. |
| **Performance** | Excellente et stable si disques NVMe locaux + réseau faible latence dédiés. | Dépend des IOPS des disques réseau (EBS gp3/io2) et du type d'instance. | Très bonne élasticité : Aurora et TiDB Cloud séparent le stockage distribué du calcul et s'adaptent aux pics de charge en quelques secondes. |
| **Élasticité** | Faible (commander et installer des serveurs prend des semaines). | Moyenne (ajout de VM en quelques minutes via Ansible/Terraform + TiUP). | **Maximale** (auto-scaling à la demande, voire scale-to-zero en Serverless). |
| **Souveraineté / Contrôle** | Contrôle total (données en interne, exigences réglementaires strictes / air-gapped). | Bon compromis contrôle OS + localisation régionale choisie. | Dépendance au fournisseur cloud (atténuable via l'offre *TiDB Cloud BYOC*). |

**Conclusion pratique** :
- Pour une **startup, une PME ou un trafic très variable**, un service managé (**TiDB Cloud Serverless/Dedicated** ou **Amazon Aurora**) revient presque toujours moins cher en TCO réel car il évite le sur-dimensionnement matériel et le coût d'une équipe DBA d'astreinte 24/7.
- Pour une **charge massive constante 24/7** ou des **contraintes strictes de souveraineté**, un déploiement **On-Premise / Kubernetes auto-géré** devient économiquement plus rentable à moyen terme.
