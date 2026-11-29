"""Database connection settings and the shared connection pool.

DATABASE_URL comes from the .env file in the project root, e.g.
    DATABASE_URL=postgresql://postgres:secret@localhost:5432/pharmacy_db

Every connection is opened with:
  * search_path = pharmacy, public  -> we can write `sale` instead of `pharmacy.sale`
  * timezone    = Asia/Baku         -> sale_time::date is the Baku calendar day
  * autocommit  = True              -> the code sends BEGIN / COMMIT / ROLLBACK
                                       itself, explicitly, exactly like psql,
                                       so every transaction boundary is visible.
"""

import os
from contextlib import contextmanager
from pathlib import Path

import psycopg
from dotenv import load_dotenv
from psycopg_pool import ConnectionPool

PROJECT_ROOT = Path(__file__).resolve().parent.parent
SQL_DIR = PROJECT_ROOT / "sql"
FRONTEND_DIR = PROJECT_ROOT / "frontend"

load_dotenv(PROJECT_ROOT / ".env")

DATABASE_URL = os.environ.get("DATABASE_URL", "postgresql://postgres@localhost:5432/pharmacy_db")

# libpq "options" sets server parameters for the whole session.
CONNECT_KWARGS = {
    "options": "-c search_path=pharmacy,public -c timezone=Asia/Baku",
    "autocommit": True,
}

def _flag(name: str) -> bool:
    return os.environ.get(name, "").strip().lower() in ("1", "true", "yes", "on")


# Serverless / public-demo mode: PUBLIC_DEMO=1, or automatically on Vercel
# (Vercel sets VERCEL=1 in every deployment). A serverless function is frozen
# between requests, so a pool's background connections go stale and the pool
# only reports "couldn't get a connection after 30 sec". Instead we open one
# short-lived connection per request: a failure surfaces at once, with the
# full libpq message.
SERVERLESS = _flag("PUBLIC_DEMO") or bool(os.environ.get("VERCEL"))

# A serverless deployment is reachable from the internet, so the same switch
# makes the app READ-ONLY (no sandbox, no commits) — enforced in main.py.
PUBLIC_MODE = SERVERLESS

# Local runs: a shared pool (opened by FastAPI's lifespan handler in main.py).
pool = None if SERVERLESS else ConnectionPool(
    DATABASE_URL,
    kwargs=CONNECT_KWARGS,
    min_size=1,
    max_size=10,
    open=False,
)


@contextmanager
def get_connection():
    """A connection for one request: from the pool locally, freshly opened
    (and closed afterwards) in serverless mode."""
    if pool is not None:
        with pool.connection() as conn:
            yield conn
        return
    conn = psycopg.connect(
        DATABASE_URL,
        connect_timeout=10,        # fail fast instead of hanging the function
        prepare_threshold=None,    # no server-side prepared statements (safe behind PgBouncer/Supavisor)
        **CONNECT_KWARGS,
    )
    try:
        yield conn
    finally:
        conn.close()
