"""
Section 3 - Mini backend applicatif connecté au cluster TiDB (via HAProxy:4000).

Objectifs démontrés :
  - Connexion avec l'utilisateur restreint `app_backend` (moindre privilège)
  - Requêtes paramétrées (protection contre les injections SQL)
  - Transaction ACID lors de la création d'une commande (vérification + décrément stock)
  - Exploitation directe des indexes créés dans sql/04_optimisation_indexes.sql
  - Endpoint optionnel de recherche sémantique via Gemini + TiDB Vector Search

Lancement local :
    uvicorn backend.main:app --reload --port 8000
Swagger UI :
    http://127.0.0.1:8000/docs
"""

import json
import os
from typing import Optional

from fastapi import FastAPI, HTTPException, Query
from pydantic import BaseModel, Field

try:
    from backend.db import get_db
except ImportError:
    from db import get_db

app = FastAPI(
    title="Shop API - Projet Administration TiDB",
    description="API REST minimale illustrant la mise en service d'un backend sur un cluster TiDB HA.",
    version="1.0.0",
)


class CommandeCreate(BaseModel):
    client_id: int = Field(..., gt=0)
    produit_id: int = Field(..., gt=0)
    quantite: int = Field(1, gt=0, le=100)


@app.get("/health", tags=["Système"])
def health_check():
    """Vérifie la connexion au cluster TiDB et identifie l'utilisateur SQL connecté."""
    try:
        with get_db() as conn:
            with conn.cursor() as cur:
                cur.execute("SELECT VERSION() AS version, CURRENT_USER() AS sql_user, CONNECTION_ID() AS conn_id;")
                info = cur.fetchone()
        return {"status": "ok", "tidb": info}
    except Exception as exc:
        raise HTTPException(status_code=503, detail=f"TiDB injoignable : {exc}")


@app.get("/produits", tags=["Catalogue"])
def list_produits(
    categorie: Optional[str] = None,
    prix_min: Optional[float] = Query(None, ge=0),
    prix_max: Optional[float] = Query(None, ge=0),
    limit: int = Query(20, ge=1, le=100),
):
    """Liste les produits avec filtrage (exploite idx_produits_categorie_prix)."""
    conditions = []
    params = []

    if categorie:
        conditions.append("categorie = %s")
        params.append(categorie)
    if prix_min is not None:
        conditions.append("prix >= %s")
        params.append(prix_min)
    if prix_max is not None:
        conditions.append("prix <= %s")
        params.append(prix_max)

    where_clause = f"WHERE {' AND '.join(conditions)}" if conditions else ""
    sql = f"""
        SELECT id, nom, categorie, prix, stock, statut
        FROM produits
        {where_clause}
        ORDER BY prix ASC
        LIMIT %s
    """
    params.append(limit)

    with get_db() as conn:
        with conn.cursor() as cur:
            cur.execute(sql, params)
            return cur.fetchall()


@app.get("/clients/{client_id}/commandes", tags=["Commandes"])
def get_client_commandes(client_id: int, limit: int = Query(20, ge=1, le=100)):
    """Historique des commandes d'un client (exploite idx_commandes_client_date)."""
    sql = """
        SELECT
            co.id,
            co.produit_id,
            pr.nom AS produit,
            co.quantite,
            co.montant_total,
            co.statut,
            co.date_commande
        FROM commandes co
        INNER JOIN produits pr ON pr.id = co.produit_id
        WHERE co.client_id = %s
        ORDER BY co.date_commande DESC
        LIMIT %s
    """
    with get_db() as conn:
        with conn.cursor() as cur:
            cur.execute(sql, (client_id, limit))
            return cur.fetchall()


@app.post("/commandes", status_code=201, tags=["Commandes"])
def create_commande(payload: CommandeCreate):
    """Crée une commande dans une transaction ACID (verrouillage ligne produit + décrément stock)."""
    with get_db() as conn:
        with conn.cursor() as cur:
            # Verrouillage pessimiste de la ligne produit pendant la transaction
            cur.execute(
                "SELECT id, prix, stock FROM produits WHERE id = %s FOR UPDATE",
                (payload.produit_id,),
            )
            produit = cur.fetchone()
            if not produit:
                raise HTTPException(status_code=404, detail="Produit introuvable")
            if produit["stock"] < payload.quantite:
                raise HTTPException(status_code=409, detail="Stock insuffisant")

            montant = round(float(produit["prix"]) * payload.quantite, 2)

            cur.execute(
                "UPDATE produits SET stock = stock - %s WHERE id = %s",
                (payload.quantite, payload.produit_id),
            )
            cur.execute(
                """
                INSERT INTO commandes (client_id, produit_id, quantite, montant_total, statut)
                VALUES (%s, %s, %s, %s, 'payee')
                """,
                (payload.client_id, payload.produit_id, payload.quantite, montant),
            )
            commande_id = cur.lastrowid

    return {
        "commande_id": commande_id,
        "client_id": payload.client_id,
        "produit_id": payload.produit_id,
        "quantite": payload.quantite,
        "montant_total": montant,
        "statut": "payee",
    }


@app.get("/stats/ca-30j", tags=["Statistiques"])
def stats_ca_30j():
    """Chiffre d'affaires des commandes payées sur les 30 derniers jours (index couvrant)."""
    sql = """
        SELECT
            COUNT(*) AS nb_commandes,
            COALESCE(SUM(montant_total), 0) AS ca_30j
        FROM commandes
        WHERE statut = 'payee'
          AND date_commande >= NOW() - INTERVAL 30 DAY
    """
    with get_db() as conn:
        with conn.cursor() as cur:
            cur.execute(sql)
            return cur.fetchone()


@app.get("/produits/recherche-semantique", tags=["IA - Embeddings Gemini"])
def semantic_search(q: str = Query(..., min_length=3), top_k: int = Query(5, ge=1, le=20)):
    """Recherche vectorielle dans TiDB (HNSW) à partir d'un embedding Google Gemini."""
    api_key = os.getenv("GEMINI_API_KEY", "").strip()
    if not api_key:
        raise HTTPException(
            status_code=503,
            detail="GEMINI_API_KEY non configurée. Définissez-la dans .env pour activer la recherche sémantique.",
        )

    from google import genai
    from google.genai import types

    client = genai.Client(api_key=api_key)
    resp = client.models.embed_content(
        model="gemini-embedding-001",
        contents=[q],
        config=types.EmbedContentConfig(output_dimensionality=768, task_type="RETRIEVAL_QUERY"),
    )
    vec_str = json.dumps(resp.embeddings[0].values)

    sql = """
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
            ROUND(1 - n.distance, 4) AS similarite
        FROM nearest n
        INNER JOIN produits p ON p.id = n.produit_id
        ORDER BY n.distance ASC
    """
    with get_db() as conn:
        with conn.cursor() as cur:
            cur.execute(sql, (vec_str, top_k))
            return {"query": q, "results": cur.fetchall()}
