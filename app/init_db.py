"""Build the database from zero:   python -m app.init_db

1. Creates the database named in DATABASE_URL if it does not exist yet.
2. Runs sql/01 → 04 in order (schema, seed, programmability, indexes).
3. Runs every block of sql/05 as a smoke test — each inside BEGIN … ROLLBACK,
   so nothing is changed — and checks that integrity checks return 0 rows and
   "fail" demos raise exactly the expected SQLSTATE.
sql/06_transactions.sql is NOT run (it COMMITs on purpose; run it by hand).

Options:  --skip-checks   only build, do not run the 05 smoke test
"""

import sys
import time

import psycopg
from psycopg.conninfo import conninfo_to_dict, make_conninfo

from . import runner
from .db import CONNECT_KWARGS, DATABASE_URL, SQL_DIR
from .sql_catalog import INIT_FILES, load_catalog


def ensure_database():
    params = conninfo_to_dict(DATABASE_URL)
    dbname = params.get("dbname", "pharmacy_db")
    admin = make_conninfo(DATABASE_URL, dbname="postgres")
    with psycopg.connect(admin, autocommit=True) as conn:
        exists = conn.execute("SELECT 1 FROM pg_database WHERE datname = %s", (dbname,)).fetchone()
        if not exists:
            # identifiers cannot be parameters; sql.Identifier quotes the name safely
            conn.execute(psycopg.sql.SQL("CREATE DATABASE {}").format(psycopg.sql.Identifier(dbname)))
            print(f"Created database {dbname}")


def run_files(conn):
    for name in INIT_FILES:
        text = (SQL_DIR / name).read_text(encoding="utf-8")
        started = time.perf_counter()
        # No parameters -> simple query protocol -> the whole file (many
        # statements, $$-quoted function bodies) is sent in one go.
        conn.execute(text)
        print(f"  {name:<32} ok  ({time.perf_counter() - started:5.1f} s)")


def smoke_test(conn) -> int:
    catalog = load_catalog()
    items = [i for i in catalog.values() if i.file == "05_queries_explain.sql"]
    failures = 0
    for item in items:
        res = runner.run_item(conn, item)              # always rolled back
        err = res["error"]
        expected = item.meta.get("expect_error")
        if expected:
            ok = err is not None and err["sqlstate"] == expected
            note = f"raised {err['sqlstate'] if err else 'nothing'} (expected {expected})"
        elif item.category == "integrity":
            ok = err is None and res["row_count"] == 0
            note = f"{res['row_count']} violating rows"
        else:
            ok = err is None
            note = f"{res['row_count']} rows" if ok else f"ERROR {err['sqlstate']}: {err['message']}"
        failures += not ok
        print(f"  [{'ok' if ok else 'FAIL'}] {item.id:<40} {note}  ({res['ms']} ms)")
    return failures


def main():
    skip_checks = "--skip-checks" in sys.argv
    ensure_database()
    print("Building schema and data:")
    with psycopg.connect(DATABASE_URL, **CONNECT_KWARGS) as conn:
        conn.add_notice_handler(lambda n: None)   # silence "schema does not exist, skipping"
        run_files(conn)
        if skip_checks:
            return
        print("Smoke-testing sql/05 (every block rolled back):")
        failures = smoke_test(conn)
    if failures:
        print(f"{failures} check(s) failed")
        sys.exit(1)
    print("All checks passed.")


if __name__ == "__main__":
    main()
