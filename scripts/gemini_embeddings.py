"""
Section 4 - IA & Embeddings vectoriels avec Google Gemini API + TiDB Vector Search (HNSW).

Ce script :
  1. Crée la table `catalogue_embeddings` avec une colonne `VECTOR(768)` et un
     index vectoriel HNSW (`VEC_COSINE_DISTANCE`) géré par TiFlash.
  2. Récupère des produits depuis `shop_db.produits` et génère leurs embeddings
     via le SDK officiel `google-genai` (modèle `gemini-embedding-001`, dim=768).
  3. Effectue une recherche sémantique (Approximate Nearest Neighbor) en SQL pur
     dans TiDB via `VEC_COSINE_DISTANCE`.

Prérequis :
  - Cluster HA démarré avec `tiflash0` actif
  - Variable d'environnement GEMINI_API_KEY définie dans `.env`

Usage :
    python scripts/gemini_embeddings.py --index --limit 30
    python scripts/gemini_embeddings.py --query "matériel silencieux pour travailler dans le train"
"""

import argparse
import json
import os
import sys
import time

import pymysql
from dotenv import load_dotenv
from google import genai
from google.genai import types

load_dotenv()

EMBEDDING_MODEL = "gemini-embedding-001"
EMBEDDING_DIM = 768


def get_tidb_connection(user: str, password: str):
    return pymysql.connect(
        host=os.getenv("TIDB_HOST", "127.0.0.1"),
        port=int(os.getenv("TIDB_PORT", "4000")),
        user=user,
        password=password,
        database=os.getenv("TIDB_DATABASE", "shop_db"),
        charset="utf8mb4",
        cursorclass=pymysql.cursors.DictCursor,
        autocommit=True,
    )


def get_gemini_client() -> genai.Client:
    api_key = os.getenv("GEMINI_API_KEY", "").strip()
    if not api_key:
        print(
            "Erreur : GEMINI_API_KEY n'est pas définie.\n"
            "Créez une clé sur https://aistudio.google.com/apikey et ajoutez-la dans votre fichier .env."
        )
        sys.exit(1)
    return genai.Client(api_key=api_key)


def init_vector_table(conn):
    with conn.cursor() as cur:
        cur.execute(
            f"""
            CREATE TABLE IF NOT EXISTS catalogue_embeddings (
                produit_id INT PRIMARY KEY,
                texte_source TEXT NOT NULL,
                embedding VECTOR({EMBEDDING_DIM}) NOT NULL,
                VECTOR INDEX idx_catalogue_vec ((VEC_COSINE_DISTANCE(embedding))) USING HNSW
            );
            """
        )
        # S'assurer qu'un réplica TiFlash est activé (requis pour l'index HNSW)
        cur.execute("ALTER TABLE catalogue_embeddings SET TIFLASH REPLICA 1;")

    print("Table `catalogue_embeddings` (VECTOR(768) + index HNSW TiFlash) prête.")


def embed_texts(client: genai.Client, texts: list[str], task_type: str) -> list[list[float]]:
    response = client.models.embed_content(
        model=EMBEDDING_MODEL,
        contents=texts,
        config=types.EmbedContentConfig(
            output_dimensionality=EMBEDDING_DIM,
            task_type=task_type,
        ),
    )
    return [emb.values for emb in response.embeddings]


def index_products(conn, client: genai.Client, limit: int):
    init_vector_table(conn)

    with conn.cursor() as cur:
        cur.execute(
            "SELECT id, nom, categorie, description, prix FROM produits ORDER BY id ASC LIMIT %s;",
            (limit,),
        )
        produits = cur.fetchall()

    if not produits:
        print("Aucun produit trouvé dans `shop_db.produits`. Exécutez d'abord sql/01_schema_et_donnees.sql.")
        return

    print(f"Génération des embeddings Gemini ({EMBEDDING_MODEL}, dim={EMBEDDING_DIM}) pour {len(produits)} produits...")
    t0 = time.perf_counter()

    # Traitement par lots de 20 textes pour limiter le nombre d'appels API
    batch_size = 20
    with conn.cursor() as cur:
        for i in range(0, len(produits), batch_size):
            chunk = produits[i : i + batch_size]
            textes = [
                f"{p['nom']} | Catégorie : {p['categorie']} | {p['description']} | Prix : {p['prix']} EUR"
                for p in chunk
            ]
            vectors = embed_texts(client, textes, task_type="RETRIEVAL_DOCUMENT")

            for prod, texte, vec in zip(chunk, textes, vectors):
                vec_str = json.dumps(vec)
                cur.execute(
                    """
                    INSERT INTO catalogue_embeddings (produit_id, texte_source, embedding)
                    VALUES (%s, %s, %s)
                    ON DUPLICATE KEY UPDATE
                        texte_source = VALUES(texte_source),
                        embedding = VALUES(embedding);
                    """,
                    (prod["id"], texte, vec_str),
                )

    elapsed = time.perf_counter() - t0
    print(f"{len(produits)} produits vectorisés et stockés dans TiDB en {elapsed:.2f}s.")


def semantic_search(conn, client: genai.Client, query: str, top_k: int = 5):
    print(f"\nRecherche sémantique : \"{query}\"")
    query_vec = embed_texts(client, [query], task_type="RETRIEVAL_QUERY")[0]
    query_vec_str = json.dumps(query_vec)

    with conn.cursor() as cur:
        t0 = time.perf_counter()
        cur.execute(
            """
            WITH nearest AS (
                SELECT
                    produit_id,
                    VEC_COSINE_DISTANCE(embedding, %s) AS distance
                FROM catalogue_embeddings
                ORDER BY distance ASC
                LIMIT %s
            )
            SELECT
                p.id,
                p.nom,
                p.categorie,
                p.prix,
                p.description,
                n.distance
            FROM nearest n
            INNER JOIN produits p ON p.id = n.produit_id
            ORDER BY n.distance ASC;
            """,
            (query_vec_str, top_k),
        )
        rows = cur.fetchall()
        elapsed_ms = (time.perf_counter() - t0) * 1000

    print(f"Résultats (top {top_k}, exécuté en {elapsed_ms:.1f} ms) :")
    for rank, row in enumerate(rows, 1):
        similarity = 1.0 - float(row["distance"])
        print(
            f"  {rank}. [{row['categorie']}] {row['nom']} ({row['prix']} EUR) "
            f"| similarité={similarity:.3f} (distance={row['distance']:.4f})"
        )
        print(f"     -> {row['description']}")


def main():
    parser = argparse.ArgumentParser(description="Embeddings Google Gemini + Vector Search TiDB")
    parser.add_argument("--index", action="store_true", help="Vectoriser les produits et les stocker dans TiDB")
    parser.add_argument("--limit", type=int, default=25, help="Nombre max de produits à vectoriser")
    parser.add_argument("--query", type=str, default="", help="Requête de recherche sémantique en langage naturel")
    parser.add_argument("--top-k", type=int, default=5, help="Nombre de résultats à retourner")
    parser.add_argument("--user", default="root")
    parser.add_argument("--password", default=os.getenv("TIDB_ROOT_PASSWORD", ""))
    args = parser.parse_args()

    if not args.index and not args.query:
        parser.print_help()
        return

    client = get_gemini_client()
    conn = get_tidb_connection(args.user, args.password)
    try:
        if args.index:
            index_products(conn, client, args.limit)
        if args.query:
            semantic_search(conn, client, args.query, args.top_k)
    finally:
        conn.close()


if __name__ == "__main__":
    main()
