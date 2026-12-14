"""
Section 3 - Seeding massif de la base TiDB avec Faker + mesure des performances.

Génère des clients, des produits et des commandes en lot (executemany) pour
tester le débit d'insertion du cluster TiDB et préparer un volume réaliste
avant l'étude d'optimisation (indexation).

Usage :
    python scripts/seeder_faker.py
    python scripts/seeder_faker.py --clients 5000 --produits 500 --commandes 50000
"""

import argparse
import json
import os
import random
import time
from datetime import datetime, timedelta

import pymysql
from dotenv import load_dotenv
from faker import Faker

load_dotenv()

CATEGORIES = [
    "Informatique",
    "Audio",
    "Accessoires",
    "Stockage",
    "Réseau",
    "Périphériques",
    "Bureautique",
]
STATUTS_COMMANDE = ["en_attente", "payee", "expediee", "annulee"]
POIDS_STATUTS = [0.10, 0.45, 0.35, 0.10]


def get_connection(user: str, password: str):
    return pymysql.connect(
        host=os.getenv("TIDB_HOST", "127.0.0.1"),
        port=int(os.getenv("TIDB_PORT", "4000")),
        user=user,
        password=password,
        database=os.getenv("TIDB_DATABASE", "shop_db"),
        charset="utf8mb4",
        autocommit=False,
    )


def seed_clients(conn, fake: Faker, total: int, batch_size: int) -> list[int]:
    sql = (
        "INSERT INTO clients (nom, email, ville, actif, preferences, date_inscription) "
        "VALUES (%s, %s, %s, %s, %s, %s)"
    )
    t0 = time.perf_counter()
    inserted = 0

    with conn.cursor() as cur:
        batch = []
        for i in range(total):
            email = f"client_{int(time.time())}_{i}_{fake.user_name()}@example.com"
            prefs = json.dumps(
                {"newsletter": random.choice([True, False]), "langue": "fr"}
            )
            date_ins = fake.date_time_between(start_date="-2y", end_date="now")
            batch.append((fake.name(), email, fake.city(), True, prefs, date_ins))

            if len(batch) >= batch_size:
                cur.executemany(sql, batch)
                conn.commit()
                inserted += len(batch)
                batch.clear()

        if batch:
            cur.executemany(sql, batch)
            conn.commit()
            inserted += len(batch)

        cur.execute("SELECT id FROM clients;")
        client_ids = [row[0] for row in cur.fetchall()]

    elapsed = time.perf_counter() - t0
    print(f"[clients]   {inserted:>7} lignes insérées en {elapsed:6.2f}s ({inserted / elapsed:8.1f} lignes/s)")
    return client_ids


def seed_produits(conn, fake: Faker, total: int, batch_size: int) -> list[tuple[int, float]]:
    sql = (
        "INSERT INTO produits (nom, categorie, description, prix, stock, statut) "
        "VALUES (%s, %s, %s, %s, %s, %s)"
    )
    t0 = time.perf_counter()
    inserted = 0

    with conn.cursor() as cur:
        batch = []
        for i in range(total):
            cat = random.choice(CATEGORIES)
            nom = f"{cat} {fake.word().capitalize()} {random.randint(100, 999)}"
            desc = fake.sentence(nb_words=12)
            prix = round(random.uniform(9.90, 899.90), 2)
            stock = random.randint(0, 200)
            statut = "disponible" if stock > 0 else "rupture"
            batch.append((nom, cat, desc, prix, stock, statut))

            if len(batch) >= batch_size:
                cur.executemany(sql, batch)
                conn.commit()
                inserted += len(batch)
                batch.clear()

        if batch:
            cur.executemany(sql, batch)
            conn.commit()
            inserted += len(batch)

        cur.execute("SELECT id, prix FROM produits;")
        produits = [(row[0], float(row[1])) for row in cur.fetchall()]

    elapsed = time.perf_counter() - t0
    print(f"[produits]  {inserted:>7} lignes insérées en {elapsed:6.2f}s ({inserted / elapsed:8.1f} lignes/s)")
    return produits


def seed_commandes(
    conn,
    client_ids: list[int],
    produits: list[tuple[int, float]],
    total: int,
    batch_size: int,
):
    sql = (
        "INSERT INTO commandes (client_id, produit_id, quantite, montant_total, statut, date_commande) "
        "VALUES (%s, %s, %s, %s, %s, %s)"
    )
    t0 = time.perf_counter()
    now = datetime.now()
    inserted = 0

    with conn.cursor() as cur:
        batch = []
        for _ in range(total):
            c_id = random.choice(client_ids)
            p_id, prix = random.choice(produits)
            qte = random.randint(1, 5)
            montant = round(prix * qte, 2)
            statut = random.choices(STATUTS_COMMANDE, weights=POIDS_STATUTS, k=1)[0]
            delta_s = random.randint(0, 365 * 24 * 3600)
            date_cmd = now - timedelta(seconds=delta_s)
            batch.append((c_id, p_id, qte, montant, statut, date_cmd))

            if len(batch) >= batch_size:
                cur.executemany(sql, batch)
                conn.commit()
                inserted += len(batch)
                batch.clear()
                if inserted % 10000 == 0:
                    cur_rate = inserted / (time.perf_counter() - t0)
                    print(f"  ... {inserted}/{total} commandes ({cur_rate:.0f} lignes/s)")

        if batch:
            cur.executemany(sql, batch)
            conn.commit()
            inserted += len(batch)

    elapsed = time.perf_counter() - t0
    print(f"[commandes] {inserted:>7} lignes insérées en {elapsed:6.2f}s ({inserted / elapsed:8.1f} lignes/s)")


def main():
    parser = argparse.ArgumentParser(description="Seeding massif de shop_db dans TiDB avec Faker")
    parser.add_argument("--clients", type=int, default=3000, help="Nombre de clients à générer")
    parser.add_argument("--produits", type=int, default=500, help="Nombre de produits à générer")
    parser.add_argument("--commandes", type=int, default=50000, help="Nombre de commandes à générer")
    parser.add_argument("--batch-size", type=int, default=1000, help="Taille des lots executemany")
    parser.add_argument("--user", default=os.getenv("TIDB_APP_USER", "root"), help="Utilisateur SQL")
    parser.add_argument("--password", default=os.getenv("TIDB_APP_PASSWORD", ""), help="Mot de passe SQL")
    args = parser.parse_args()

    fake = Faker("fr_FR")
    Faker.seed(42)
    random.seed(42)

    print(
        f"Démarrage du seeding ({args.clients} clients, {args.produits} produits, "
        f"{args.commandes} commandes | batch={args.batch_size})..."
    )
    t_global = time.perf_counter()
    conn = get_connection(args.user, args.password)
    try:
        client_ids = seed_clients(conn, fake, args.clients, args.batch_size)
        produits = seed_produits(conn, fake, args.produits, args.batch_size)
        seed_commandes(conn, client_ids, produits, args.commandes, args.batch_size)
    finally:
        conn.close()

    total_rows = args.clients + args.produits + args.commandes
    total_time = time.perf_counter() - t_global
    print("-" * 68)
    print(f"Total : {total_rows} lignes insérées en {total_time:.2f}s ({total_rows / total_time:.1f} lignes/s)")


if __name__ == "__main__":
    main()
