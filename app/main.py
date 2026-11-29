"""FastAPI application: JSON API under /api, static frontend under /.

Start with:   uvicorn app.main:app --reload     then open http://localhost:8000

All rubric SQL (queries, views, demos, benchmarks, transactions) is loaded
from the annotated blocks in /sql — this file contains only "plumbing" SQL
(catalog introspection, row counts, table browsing).

!! /api/sandbox runs arbitrary SQL. Locally that is a feature (the examiner
!! may ask for live changes). In PUBLIC mode (PUBLIC_DEMO=1, or on Vercel) the
!! app is READ-ONLY: the sandbox is disabled, nothing can be committed, and every
!! demo ends in ROLLBACK — see require_local() below.
"""

from contextlib import asynccontextmanager

import psycopg
from fastapi import Body, FastAPI, HTTPException, Query
from fastapi.responses import FileResponse, JSONResponse
from fastapi.staticfiles import StaticFiles
from psycopg import sql as pgsql

from . import runner
from .db import FRONTEND_DIR, PUBLIC_MODE, SERVERLESS, SQL_DIR, get_connection, pool
from .sql_catalog import load_catalog

_catalog_cache = {"mtimes": None, "items": {}}


def get_catalog() -> dict:
    """Parsed @id blocks; re-parsed automatically when any sql/*.sql file changes,
    so a query edited in the .sql file during the demo shows up after a page refresh."""
    mtimes = tuple((p.name, p.stat().st_mtime) for p in sorted(SQL_DIR.glob("*.sql")))
    if mtimes != _catalog_cache["mtimes"]:
        _catalog_cache["items"] = load_catalog()
        _catalog_cache["mtimes"] = mtimes
    return _catalog_cache["items"]


@asynccontextmanager
async def lifespan(_app: FastAPI):
    if pool is not None:          # local runs only; serverless mode connects per request
        pool.open(wait=False)
    yield
    if pool is not None:
        pool.close()


app = FastAPI(title="Pharmacy DB demo", lifespan=lifespan)


@app.exception_handler(psycopg.Error)
async def pg_error_handler(_request, exc: psycopg.Error):
    return JSONResponse(status_code=400, content={"error": runner.pg_error(exc)})


class PublicModeError(Exception):
    """Raised when a request would change data while the app is public."""


@app.exception_handler(PublicModeError)
async def public_mode_handler(_request, exc: PublicModeError):
    return JSONResponse(status_code=403, content={"error": {
        "message": str(exc), "sqlstate": None, "detail": None,
        "hint": "Run the project locally (python -m app.init_db; uvicorn app.main:app) for the full demo.",
        "context": None}})


def require_local(what: str):
    """Public deployments are read-only: refuse anything that could persist data."""
    if PUBLIC_MODE:
        raise PublicModeError(f"{what} is disabled in the public read-only demo.")


@app.exception_handler(runner.ParamError)
async def param_error_handler(_request, exc: runner.ParamError):
    return JSONResponse(status_code=400, content={"error": runner.pg_error(exc)})


def query_all(sql_text: str, params=None) -> list[dict]:
    """Small helper for read-only plumbing queries (autocommit connection)."""
    with get_connection() as conn, conn.cursor() as cur:
        cur.execute(sql_text, params)
        cols = [d.name for d in cur.description]
        return [dict(zip(cols, (runner.jsonable(v) for v in row))) for row in cur.fetchall()]


def table_names() -> list[str]:
    rows = query_all("""
        SELECT table_name FROM information_schema.tables
        WHERE table_schema = 'pharmacy' AND table_type = 'BASE TABLE'
        ORDER BY table_name""")
    return [r["table_name"] for r in rows]


def get_item(item_id: str):
    item = get_catalog().get(item_id)
    if item is None:
        raise HTTPException(404, f"Unknown catalog item {item_id}")
    return item


# ---------------------------------------------------------------------------
# basic info
# ---------------------------------------------------------------------------
@app.get("/api/health")
def health():
    mode = "serverless (connection per request)" if SERVERLESS else "local (connection pool)"
    try:
        row = query_all("SELECT version() AS version, current_database() AS database, current_user AS db_user")[0]
        return {"ok": True, "mode": mode, "public": PUBLIC_MODE, **row}
    except Exception as exc:  # the UI shows this as "disconnected"
        # error_text = the complete exception text, e.g. libpq's multi-line
        # "connection to server at ... failed: ..." (no password is included).
        return JSONResponse(status_code=503, content={
            "ok": False, "mode": mode, "public": PUBLIC_MODE,
            "error_type": type(exc).__name__,
            "error_text": str(exc).strip(),
            "error": runner.pg_error(exc),
        })


@app.get("/api/branches")
def branches():
    return query_all("""
        SELECT b.branch_id, b.branch_code, b.name, b.city, b.address, b.phone, b.opened_on,
               p.first_name || ' ' || p.last_name AS manager
        FROM branch b LEFT JOIN person p ON p.person_id = b.manager_id
        ORDER BY b.branch_id""")


@app.get("/api/lookups")
def lookups():
    return {
        "categories": query_all("SELECT category_id, name FROM category ORDER BY name"),
        "ingredients": query_all("SELECT ingredient_id, name FROM active_ingredient ORDER BY name"),
        "employees": query_all("""
            SELECT e.person_id, e.branch_id, e.job_title, e.is_active,
                   p.first_name || ' ' || p.last_name AS name
            FROM employee e JOIN person p ON p.person_id = e.person_id
            ORDER BY e.branch_id NULLS FIRST, e.job_title, name"""),
        "admins": query_all("""
            SELECT e.person_id, p.first_name || ' ' || p.last_name AS name
            FROM employee e JOIN person p ON p.person_id = e.person_id
            WHERE e.job_title = 'ADMIN' ORDER BY name"""),
        "medications": query_all("""
            SELECT medication_id, brand_name || ' (' || lower(dosage_form) || ')' AS name
            FROM medication ORDER BY brand_name, dosage_form"""),
    }


@app.get("/api/schema")
def schema():
    """Tables, columns and constraints read live from the system catalogs."""
    columns = query_all("""
        SELECT c.table_name, c.column_name, c.ordinal_position,
               format_type(a.atttypid, a.atttypmod) AS data_type,
               c.is_nullable = 'YES' AS nullable, c.column_default, c.is_identity = 'YES' AS is_identity
        FROM information_schema.columns c
        JOIN pg_attribute a ON a.attrelid = ('pharmacy.' || c.table_name)::regclass
                           AND a.attname  = c.column_name
        WHERE c.table_schema = 'pharmacy'
          AND c.table_name IN (SELECT table_name FROM information_schema.tables
                               WHERE table_schema = 'pharmacy' AND table_type = 'BASE TABLE')
        ORDER BY c.table_name, c.ordinal_position""")
    constraints = query_all("""
        SELECT rel.relname AS table_name, con.conname AS name,
               CASE con.contype WHEN 'p' THEN 'PRIMARY KEY' WHEN 'f' THEN 'FOREIGN KEY'
                                WHEN 'u' THEN 'UNIQUE' WHEN 'c' THEN 'CHECK' ELSE con.contype::text END AS type,
               pg_get_constraintdef(con.oid) AS definition,
               ARRAY(SELECT att.attname FROM unnest(con.conkey) WITH ORDINALITY k(n, ord)
                     JOIN pg_attribute att ON att.attrelid = con.conrelid AND att.attnum = k.n
                     ORDER BY k.ord) AS columns,
               ref.relname AS ref_table,
               ARRAY(SELECT att.attname FROM unnest(con.confkey) WITH ORDINALITY k(n, ord)
                     JOIN pg_attribute att ON att.attrelid = con.confrelid AND att.attnum = k.n
                     ORDER BY k.ord) AS ref_columns
        FROM pg_constraint con
        JOIN pg_class rel       ON rel.oid = con.conrelid
        JOIN pg_namespace nsp   ON nsp.oid = rel.relnamespace
        LEFT JOIN pg_class ref  ON ref.oid = con.confrelid
        WHERE nsp.nspname = 'pharmacy' AND con.contype IN ('p', 'f', 'u', 'c')
        ORDER BY rel.relname, con.contype, con.conname""")
    tables = {}
    for col in columns:
        tables.setdefault(col["table_name"], {"name": col["table_name"], "columns": [], "constraints": []})
        tables[col["table_name"]]["columns"].append(col)
    for con in constraints:
        if con["table_name"] in tables:
            tables[con["table_name"]]["constraints"].append(con)
    return list(tables.values())


@app.get("/api/stats")
def stats():
    """Exact row count of every table (count(*), not the planner estimate)."""
    out = []
    with get_connection() as conn, conn.cursor() as cur:
        for name in table_names():
            cur.execute(pgsql.SQL("SELECT count(*) FROM {}").format(pgsql.Identifier("pharmacy", name)))
            out.append({"table": name, "rows": cur.fetchone()[0]})
    return out


@app.get("/api/table/{name}")
def table_rows(name: str, branch_id: int | None = None,
               limit: int = Query(25, ge=1, le=500), offset: int = Query(0, ge=0)):
    """Paged rows of one table; the name must be a real table of the schema."""
    if name not in table_names():
        raise HTTPException(404, f"Unknown table {name}")
    cols = [r["column_name"] for r in query_all(
        "SELECT column_name FROM information_schema.columns "
        "WHERE table_schema = 'pharmacy' AND table_name = %s ORDER BY ordinal_position", (name,))]
    pk = [r["col"] for r in query_all("""
        SELECT a.attname AS col
        FROM pg_index i JOIN pg_attribute a ON a.attrelid = i.indrelid AND a.attnum = ANY(i.indkey)
        WHERE i.indrelid = ('pharmacy.' || %s)::regclass AND i.indisprimary""", (name,))] or cols[:1]

    table = pgsql.Identifier("pharmacy", name)
    where, params = pgsql.SQL(""), {"limit": limit, "offset": offset}
    branch_col = "branch_id" if "branch_id" in cols else ("home_branch_id" if "home_branch_id" in cols else None)
    if branch_id is not None and branch_col:
        where = pgsql.SQL("WHERE {} = %(branch_id)s").format(pgsql.Identifier(branch_col))
        params["branch_id"] = branch_id
    order = pgsql.SQL(", ").join(pgsql.Identifier(c) for c in pk)

    with get_connection() as conn, conn.cursor() as cur:
        cur.execute(pgsql.SQL("SELECT count(*) FROM {} {}").format(table, where), params)
        total = cur.fetchone()[0]
        query = pgsql.SQL("SELECT * FROM {} {} ORDER BY {} LIMIT %(limit)s OFFSET %(offset)s").format(
            table, where, order)
        cur.execute(query, params)
        rows = [[runner.jsonable(v) for v in r] for r in cur.fetchall()]
        return {
            "table": name, "columns": [d.name for d in cur.description], "rows": rows,
            "total": total, "limit": limit, "offset": offset,
            "branch_filter": branch_col if branch_id is not None else None,
            "sql": query.as_string(conn),
        }


# ---------------------------------------------------------------------------
# catalog + running items
# ---------------------------------------------------------------------------
@app.get("/api/catalog")
def catalog():
    grouped: dict[int, list] = {}
    for item in get_catalog().values():
        grouped.setdefault(item.checkpoint, []).append(item.to_json())
    return {"checkpoints": {str(k): v for k, v in sorted(grouped.items())}}


@app.post("/api/run/{item_id}")
def run(item_id: str, body: dict = Body(default={})):
    item = get_item(item_id)
    if body.get("persist"):
        require_local("Committing changes (persist)")
    with get_connection() as conn:
        return runner.run_item(conn, item, body.get("params"), persist=bool(body.get("persist")))


@app.post("/api/explain/{item_id}")
def explain(item_id: str, body: dict = Body(default={})):
    item = get_item(item_id)
    mode = body.get("mode", "with_index")
    if mode not in ("with_index", "without_index"):
        raise HTTPException(400, "mode must be with_index or without_index")
    with get_connection() as conn:
        return runner.explain_item(conn, item, body.get("params"), mode)


TX_SCENARIOS = {
    "sale": {"success": "tx_sale_success",
             "insufficient_stock": "tx_sale_insufficient_stock",
             "no_transaction": "tx_sale_no_transaction"},
    "transfer": {"success": "tx_transfer_success",
                 "fail_midway": "tx_transfer_fail_midway"},
}


@app.post("/api/tx/{kind}")
def tx(kind: str, body: dict = Body(default={})):
    scenario = body.get("scenario")
    block_id = TX_SCENARIOS.get(kind, {}).get(scenario)
    if not block_id:
        raise HTTPException(400, f"Unknown scenario {kind}/{scenario}")
    catalog_items = get_catalog()
    if PUBLIC_MODE and catalog_items[block_id].meta.get("tx_end") == "autocommit":
        # autocommit really writes (an orphan header) before cleaning up
        require_local("The no-transaction (autocommit) scenario")
    with get_connection() as conn:
        # In public mode COMMIT scenarios run unchanged but end in ROLLBACK.
        return runner.run_tx_scenario(conn, catalog_items, block_id, body.get("params"),
                                      force_rollback=PUBLIC_MODE)


@app.post("/api/sandbox")
def sandbox(body: dict = Body(...)):
    require_local("The SQL sandbox (Edit & run)")
    text = (body.get("sql") or "").strip()
    if not text:
        raise HTTPException(400, "sql is required")
    defaults = {}
    catalog_items = get_catalog()
    if body.get("item_id") in catalog_items:    # editing a catalog block: reuse its defaults
        defaults = catalog_items[body["item_id"]].params
    with get_connection() as conn:
        return runner.run_sql_text(conn, text, body.get("params"), bool(body.get("persist")), defaults)


@app.get("/api/indexes")
def indexes():
    rows = query_all("""
        SELECT i.indexname, i.tablename, i.indexdef,
               pg_relation_size(('pharmacy.' || i.indexname)::regclass) AS size_bytes,
               pg_size_pretty(pg_relation_size(('pharmacy.' || i.indexname)::regclass)) AS size,
               c.contype IS NOT NULL AS from_constraint,
               s.idx_scan
        FROM pg_indexes i
        LEFT JOIN pg_constraint c ON c.conname = i.indexname
                                 AND c.connamespace = 'pharmacy'::regnamespace
        LEFT JOIN pg_stat_user_indexes s ON s.schemaname = i.schemaname AND s.indexrelname = i.indexname
        WHERE i.schemaname = 'pharmacy'
        ORDER BY from_constraint, i.tablename, i.indexname""")
    catalog_items = get_catalog()
    for r in rows:
        item = catalog_items.get(r["indexname"])
        r["rationale"] = item.explain if item else (
            "Created automatically for a PRIMARY KEY / UNIQUE constraint." if r["from_constraint"] else None)
        r["benchmarks"] = [i.id for i in catalog_items.values() if i.meta.get("index") == r["indexname"]]
    return rows


@app.get("/api/docs/{name}")
def docs(name: str):
    """Markdown documents rendered by the frontend (normalization, requirements)."""
    from .db import PROJECT_ROOT
    allowed = {"normalization": "docs/normalization.md", "requirements": "docs/requirements.md",
               "design-decisions": "docs/design-decisions.md"}
    if name not in allowed:
        raise HTTPException(404, "Unknown document")
    path = PROJECT_ROOT / allowed[name]
    if not path.exists():
        raise HTTPException(404, f"{allowed[name]} not written yet")
    return {"name": name, "markdown": path.read_text(encoding="utf-8")}


@app.get("/api/diagrams/{name}.svg")
def diagram(name: str):
    """Exported ER / EER / relational diagrams (docs/diagrams/*.svg, made by scripts/export_diagrams.py)."""
    from .db import PROJECT_ROOT
    folder = PROJECT_ROOT / "docs" / "diagrams"
    allowed = {p.stem for p in folder.glob("*.svg")}   # whitelist: only files that exist there
    if name not in allowed:
        raise HTTPException(404, "Unknown diagram")
    return FileResponse(folder / f"{name}.svg", media_type="image/svg+xml",
                        headers={"Cache-Control": "public, max-age=3600"})


# Static frontend last, so /api/* routes win.
app.mount("/", StaticFiles(directory=FRONTEND_DIR, html=True), name="frontend")
