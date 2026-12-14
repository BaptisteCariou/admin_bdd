"""
Section 3 - Benchmark d'optimisation (mesure de latence et plans EXPLAIN
avant et après création des indexes sur shop_db).

Usage :
    python scripts/benchmark_optimisation.py --user root --password "RootTidbPass2026!"
"""

import argparse
import os
import statistics
import time

import pymysql
from dotenv import load_dotenv

load_dotenv()

QUERIES = [
    (
        "Historique client (ORDER BY + LIMIT)",
        """
        SELECT id, produit_id, quantite, montant_total, statut, date_commande
        FROM commandes
        WHERE client_id = 42
        ORDER BY date_commande DESC
        LIMIT 20
        """,
    ),
    (
        "CA 30 derniers jours (commandes payées)",
        """
        SELECT COUNT(*) AS nb_commandes, SUM(montant_total) AS ca_30j
        FROM commandes
        WHERE statut = 'payee'
          AND date_commande >= NOW() - INTERVAL 30 DAY
        """,
    ),
    (
        "Catalogue par catégorie + plage de prix",
        """
        SELECT id, nom, prix, stock
        FROM produits
        WHERE categorie = 'Informatique'
          AND prix BETWEEN 50 AND 200
        ORDER BY prix ASC
        LIMIT 20
        """,
    ),
]


def get_conn(user: str, password: str):
    return pymysql.connect(
        host=os.getenv("TIDB_HOST", "127.0.0.1"),
        port=int(os.getenv("TIDB_PORT", "4000")),
        user=user,
        password=password,
        database=os.getenv("TIDB_DATABASE", "shop_db"),
        charset="utf8mb4",
        autocommit=True,
    )


def get_scan_operator(cur, sql: str) -> str:
    cur.execute(f"EXPLAIN FORMAT='brief' {sql}")
    rows = cur.fetchall()
    operators = [str(r[0]) for r in rows]
    for op in operators:
        if any(k in op for k in ("TableFullScan", "IndexRangeScan", "IndexFullScan", "Point_Get")):
            return op.strip()
    return operators[-1].strip() if operators else "N/A"


def run_benchmark(conn, runs: int, label: str):
    print(f"\n=== Benchmark : {label} ({runs} exécutions / requête) ===")
    results = {}
    with conn.cursor() as cur:
        for name, sql in QUERIES:
            # 1 requête de chauffe
            cur.execute(sql)
            cur.fetchall()

            times_ms = []
            for _ in range(runs):
                t0 = time.perf_counter()
                cur.execute(sql)
                cur.fetchall()
                times_ms.append((time.perf_counter() - t0) * 1000)

            avg_ms = statistics.mean(times_ms)
            med_ms = statistics.median(times_ms)
            scan_op = get_scan_operator(cur, sql)
            results[name] = avg_ms
            print(f"  - {name:<42} | moy={avg_ms:7.2f} ms | méd={med_ms:7.2f} ms | opérateur={scan_op}")
    return results


def drop_indexes(conn):
    with conn.cursor() as cur:
        for table, idx in [
            ("commandes", "idx_commandes_client_date"),
            ("commandes", "idx_commandes_statut_date_montant"),
            ("produits", "idx_produits_categorie_prix"),
        ]:
            try:
                cur.execute(f"DROP INDEX {idx} ON {table};")
            except pymysql.err.OperationalError:
                pass


def create_indexes(conn):
    print("\nCréation des indexes composites / couvrants + ANALYZE TABLE...")
    with conn.cursor() as cur:
        cur.execute("CREATE INDEX idx_commandes_client_date ON commandes (client_id, date_commande);")
        cur.execute("CREATE INDEX idx_commandes_statut_date_montant ON commandes (statut, date_commande, montant_total);")
        cur.execute("CREATE INDEX idx_produits_categorie_prix ON produits (categorie, prix);")
        cur.execute("ANALYZE TABLE clients;")
        cur.execute("ANALYZE TABLE produits;")
        cur.execute("ANALYZE TABLE commandes;")


def main():
    parser = argparse.ArgumentParser(description="Benchmark avant/après indexes sur TiDB")
    parser.add_argument("--user", default="root")
    parser.add_argument("--password", default=os.getenv("TIDB_ROOT_PASSWORD", ""))
    parser.add_argument("--runs", type=int, default=8)
    args = parser.parse_args()

    conn = get_conn(args.user, args.password)
    try:
        drop_indexes(conn)
        before = run_benchmark(conn, args.runs, "AVANT indexation")
        create_indexes(conn)
        after = run_benchmark(conn, args.runs, "APRÈS indexation")

        print("\n=== Synthèse des gains ===")
        for name in before:
            b = before[name]
            a = after[name]
            ratio = b / a if a > 0 else 0
            print(f"  - {name:<42} : {b:7.2f} ms -> {a:7.2f} ms (x{ratio:.1f} plus rapide)")
    finally:
        conn.close()


if __name__ == "__main__":
    main()
