"""
Section 3 - Simulation de panne : client Python d'écriture continue.

Ce script envoie des INSERT en continu vers le cluster TiDB (via HAProxy:4000)
pendant que l'on coupe un nœud (ex: docker stop tidb0 ou tikv0 ou pd0), puis
pendant une panne totale du cluster + reprise.

À l'arrêt (Ctrl+C), il affiche un bilan précis :
  - nombre de tentatives, succès et échecs (requêtes perdues)
  - durée d'interruption observée
  - vérification réelle en base (COUNT(*) sur la table failover_events)

Usage :
    python scripts/failover_writer.py --user root --password "RootTidbPass2026!"
    python scripts/failover_writer.py --interval 0.25
"""

import argparse
import os
import signal
import sys
import time
from datetime import datetime

import pymysql
from dotenv import load_dotenv

load_dotenv()

STOP_REQUESTED = False


def handle_sigint(signum, frame):
    global STOP_REQUESTED
    STOP_REQUESTED = True


def connect(host: str, port: int, user: str, password: str, database: str):
    return pymysql.connect(
        host=host,
        port=port,
        user=user,
        password=password,
        database=database,
        charset="utf8mb4",
        autocommit=True,
        connect_timeout=2,
        read_timeout=3,
        write_timeout=3,
    )


def ensure_table(conn):
    with conn.cursor() as cur:
        cur.execute(
            """
            CREATE TABLE IF NOT EXISTS failover_events (
                seq INT PRIMARY KEY,
                run_id VARCHAR(32) NOT NULL,
                payload VARCHAR(120) NOT NULL,
                created_at DATETIME(3) NOT NULL
            );
            """
        )
        cur.execute("TRUNCATE TABLE failover_events;")


def main():
    signal.signal(signal.SIGINT, handle_sigint)

    parser = argparse.ArgumentParser(description="Client d'insertion continue pour tests de panne TiDB")
    parser.add_argument("--host", default=os.getenv("TIDB_HOST", "127.0.0.1"))
    parser.add_argument("--port", type=int, default=int(os.getenv("TIDB_PORT", "4000")))
    parser.add_argument("--database", default=os.getenv("TIDB_DATABASE", "shop_db"))
    parser.add_argument("--user", default=os.getenv("TIDB_APP_USER", "root"))
    parser.add_argument("--password", default=os.getenv("TIDB_APP_PASSWORD", ""))
    parser.add_argument("--interval", type=float, default=0.3, help="Pause entre deux inserts (secondes)")
    args = parser.parse_args()

    run_id = datetime.now().strftime("%H%M%S")
    print(f"Connexion initiale à {args.host}:{args.port}/{args.database} (user={args.user})...")
    conn = connect(args.host, args.port, args.user, args.password, args.database)
    ensure_table(conn)
    print("Table failover_events prête. Démarrage des écritures continues (Ctrl+C pour arrêter et voir le bilan)...\n")

    seq = 0
    ok_count = 0
    fail_count = 0
    in_outage = False
    outage_start = None
    outages = []

    while not STOP_REQUESTED:
        seq += 1
        now_str = datetime.now().strftime("%H:%M:%S.%f")[:-3]
        t0 = time.perf_counter()

        try:
            if conn is None:
                conn = connect(args.host, args.port, args.user, args.password, args.database)

            with conn.cursor() as cur:
                cur.execute(
                    "INSERT INTO failover_events (seq, run_id, payload, created_at) VALUES (%s, %s, %s, NOW(3))",
                    (seq, run_id, f"event-{seq}"),
                )

            lat_ms = (time.perf_counter() - t0) * 1000
            ok_count += 1

            if in_outage:
                downtime = time.perf_counter() - outage_start
                outages.append(downtime)
                print(f"[{now_str}] [RECOVERY] seq={seq} OK ({lat_ms:.1f} ms) - Reprise après {downtime:.2f}s de coupure !")
                in_outage = False
                outage_start = None
            elif seq % 5 == 0 or seq <= 3:
                print(f"[{now_str}] [OK]       seq={seq} validé ({lat_ms:.1f} ms) | total OK={ok_count}, échecs={fail_count}")

        except Exception as exc:
            fail_count += 1
            if not in_outage:
                in_outage = True
                outage_start = time.perf_counter()
            short_err = str(exc).replace("\n", " ")[:90]
            print(f"[{now_str}] [FAIL]     seq={seq} PERDU -> {short_err}")
            try:
                if conn is not None:
                    conn.close()
            except Exception:
                pass
            conn = None

        time.sleep(args.interval)

    if in_outage and outage_start is not None:
        outages.append(time.perf_counter() - outage_start)

    # Vérification finale en base
    db_count = "injoignable"
    try:
        check_conn = connect(args.host, args.port, args.user, args.password, args.database)
        with check_conn.cursor() as cur:
            cur.execute("SELECT COUNT(*) FROM failover_events WHERE run_id = %s", (run_id,))
            db_count = cur.fetchone()[0]
        check_conn.close()
    except Exception:
        pass

    availability = (ok_count / seq * 100.0) if seq > 0 else 0.0
    print("\n" + "=" * 66)
    print("BILAN DU TEST DE PANNE / HAUTE DISPONIBILITÉ")
    print("=" * 66)
    print(f"  Requêtes envoyées        : {seq}")
    print(f"  Requêtes validées (OK)   : {ok_count}")
    print(f"  Requêtes perdues (FAIL)  : {fail_count}")
    print(f"  Lignes présentes en base : {db_count}")
    print(f"  Disponibilité mesurée    : {availability:.2f} %")
    print(f"  Coupures détectées       : {len(outages)}")
    for idx, dur in enumerate(outages, 1):
        print(f"    - Coupure #{idx} : {dur:.2f} s")
    print("=" * 66)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        sys.exit(0)
