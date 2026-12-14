"""
Helper de connexion TiDB pour le backend FastAPI.
Utilise volontairement le compte restreint `app_backend` (DML uniquement sur shop_db).
"""

import os
from contextlib import contextmanager

import pymysql
from dotenv import load_dotenv

load_dotenv()


@contextmanager
def get_db():
    conn = pymysql.connect(
        host=os.getenv("TIDB_HOST", "127.0.0.1"),
        port=int(os.getenv("TIDB_PORT", "4000")),
        user=os.getenv("TIDB_APP_USER", "app_backend"),
        password=os.getenv("TIDB_APP_PASSWORD", "AppBackendPass2026!"),
        database=os.getenv("TIDB_DATABASE", "shop_db"),
        charset="utf8mb4",
        cursorclass=pymysql.cursors.DictCursor,
        autocommit=False,
        connect_timeout=5,
    )
    try:
        yield conn
        conn.commit()
    except Exception:
        conn.rollback()
        raise
    finally:
        conn.close()
