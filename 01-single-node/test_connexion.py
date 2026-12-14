"""
Section 2 - Prise en main : test de connexion à TiDB depuis Python (driver PyMySQL).

TiDB étant compatible avec le protocole filaire MySQL (port 4000 par défaut),
on peut utiliser les drivers MySQL standards comme PyMySQL ou mysql-connector-python.

Usage :
    python 01-single-node/test_connexion.py
"""

import os
import pymysql
from dotenv import load_dotenv

load_dotenv()

HOST = os.getenv("TIDB_HOST", "127.0.0.1")
PORT = int(os.getenv("TIDB_PORT", "4000"))
USER = os.getenv("TIDB_TEST_USER", "root")
PASSWORD = os.getenv("TIDB_TEST_PASSWORD", "")


def main():
    print(f"Connexion à TiDB sur {HOST}:{PORT} en tant que '{USER}'...")
    conn = pymysql.connect(
        host=HOST,
        port=PORT,
        user=USER,
        password=PASSWORD,
        charset="utf8mb4",
        cursorclass=pymysql.cursors.DictCursor,
        connect_timeout=5,
    )

    try:
        with conn.cursor() as cur:
            cur.execute("SELECT VERSION() AS version, CURRENT_USER() AS utilisateur;")
            info = cur.fetchone()
            print("Connexion réussie !")
            print(f"  Version serveur : {info['version']}")
            print(f"  Utilisateur     : {info['utilisateur']}")

            cur.execute("SHOW DATABASES;")
            dbs = [row["Database"] for row in cur.fetchall()]
            print(f"  Bases existantes: {', '.join(dbs)}")

            # Vérification rapide des variables de connexion / réseau
            cur.execute(
                "SHOW VARIABLES WHERE Variable_name IN "
                "('port', 'max_connections', 'character_set_server', 'tidb_version');"
            )
            print("\nParamètres réseau / serveur :")
            for row in cur.fetchall():
                print(f"  - {row['Variable_name']} = {row['Value']}")
    finally:
        conn.close()
        print("\nConnexion fermée proprement.")


if __name__ == "__main__":
    main()
