"""Executes catalog blocks against PostgreSQL and records what happened.

Every run is logged step by step: the exact statement, its result (columns,
rows, row count, time) or its PostgreSQL error (message, SQLSTATE, detail,
hint). Transaction control is explicit: the connection is in autocommit mode
and this module itself sends BEGIN / COMMIT / ROLLBACK, so the log shows the
real transaction boundaries.

Modes (`control`):
  "rollback"   BEGIN ... ROLLBACK   (default: demos never leave changes)
  "commit"     BEGIN ... COMMIT     (only on errors: ROLLBACK)
  "autocommit" no BEGIN at all — every statement commits on its own
"""

import datetime
import decimal
import json
import re
import time
import uuid

import psycopg
from psycopg import sql as pgsql

from .sql_catalog import CatalogItem, Step, missing_params, split_steps, to_psycopg

MAX_ROWS = 1000


class ParamError(Exception):
    """A psql variable in the SQL has no value."""


# ---------------------------------------------------------------------------
# helpers
# ---------------------------------------------------------------------------
def jsonable(value):
    """Convert PostgreSQL values (NUMERIC, DATE, ...) into JSON-friendly ones."""
    if isinstance(value, decimal.Decimal):
        return str(value)                      # keep money exact: "2.61"
    if isinstance(value, (datetime.date, datetime.datetime, datetime.time)):
        return value.isoformat()
    if isinstance(value, datetime.timedelta):
        return str(value)
    if isinstance(value, uuid.UUID):
        return str(value)
    if isinstance(value, (bytes, memoryview)):
        return bytes(value).hex()
    if isinstance(value, (list, tuple)):
        return [jsonable(v) for v in value]
    if isinstance(value, dict):
        return {k: jsonable(v) for k, v in value.items()}
    return value


def pg_error(exc: Exception) -> dict:
    """PostgreSQL error as a dict for the UI (the error IS part of the demo)."""
    if isinstance(exc, psycopg.Error):
        diag = exc.diag
        return {
            "message": diag.message_primary or str(exc).strip(),
            "sqlstate": exc.sqlstate,
            "detail": diag.message_detail,
            "hint": diag.message_hint,
            "context": diag.context,
        }
    return {"message": str(exc), "sqlstate": None, "detail": None, "hint": None, "context": None}


def coerce_params(defaults: dict, given: dict | None) -> dict:
    """Start from the @params defaults; convert user input to the default's type."""
    params = dict(defaults)
    for name, value in (given or {}).items():
        default = defaults.get(name)
        if value is None or value == "":
            if name not in defaults:
                params[name] = None
            continue
        try:
            if isinstance(default, bool):
                params[name] = value
            elif isinstance(default, int):
                params[name] = int(value)
            elif isinstance(default, float):
                params[name] = float(value)
            else:
                params[name] = value
        except (TypeError, ValueError):
            raise ParamError(f"Parameter {name!r} must be a number (got {value!r})")
    return params


# ---------------------------------------------------------------------------
# running statements
# ---------------------------------------------------------------------------
def run_step(cur, step: Step, params: dict) -> dict:
    missing = missing_params(step.sql, params.keys())
    if missing:
        raise ParamError("Missing parameter(s): " + ", ".join(missing))

    query = to_psycopg(step.sql, params.keys())
    started = time.perf_counter()
    cur.execute(query, params)
    ms = round((time.perf_counter() - started) * 1000, 2)

    result = {
        "kind": "step",
        "label": step.label,
        "sql": step.sql + (" \\gset" if step.gset else ";"),
        "status": "ok",
        "ms": ms,
        "statusmessage": cur.statusmessage,
        "columns": [],
        "rows": [],
        "row_count": cur.rowcount,
        "truncated": False,
    }
    if cur.description:
        columns = [d.name for d in cur.description]
        raw = cur.fetchmany(MAX_ROWS + 1)
        result["columns"] = columns
        result["truncated"] = len(raw) > MAX_ROWS
        result["rows"] = [[jsonable(v) for v in r] for r in raw[:MAX_ROWS]]
        result["row_count"] = len(raw) if not result["truncated"] else cur.rowcount
        if step.gset:
            # psql's \gset: first row's columns become variables for later steps
            if not raw:
                raise ParamError("\\gset: the query returned no rows, nothing to store")
            params.update(zip(columns, raw[0]))
            result["gset"] = {c: jsonable(v) for c, v in zip(columns, raw[0])}
    return result


def _control(cur, log: list, statement: str):
    cur.execute(statement)
    log.append({"kind": "control", "sql": statement, "status": "ok"})


def run_steps(conn, steps: list[Step], params: dict, control: str = "rollback",
              timeout: str | None = "30s") -> dict:
    """Run steps in order; stop at the first error. Returns the full log."""
    log: list[dict] = []
    error = None
    started = time.perf_counter()
    with conn.cursor() as cur:
        if control != "autocommit":
            _control(cur, log, "BEGIN")
            if timeout:
                # SET LOCAL lasts only until the end of this transaction
                _control(cur, log, f"SET LOCAL statement_timeout = '{timeout}'")
        for step in steps:
            try:
                log.append(run_step(cur, step, params))
            except (psycopg.Error, ParamError) as exc:
                error = pg_error(exc)
                log.append({"kind": "step", "label": step.label,
                            "sql": step.sql + (" \\gset" if step.gset else ";"),
                            "status": "error", "error": error})
                break
        if control == "autocommit":
            outcome = "AUTOCOMMIT"
        elif control == "commit" and error is None:
            _control(cur, log, "COMMIT")
            outcome = "COMMIT"
        else:
            _control(cur, log, "ROLLBACK")
            outcome = "ROLLBACK"

    results = [s for s in log if s["kind"] == "step" and s["status"] == "ok"]
    last = results[-1] if results else None
    return {
        "steps": log,
        "outcome": outcome,
        "error": error,
        "params": {k: jsonable(v) for k, v in params.items()},
        "columns": last["columns"] if last else [],
        "rows": last["rows"] if last else [],
        "row_count": last["row_count"] if last else 0,
        "ms": round((time.perf_counter() - started) * 1000, 2),
    }


def run_item(conn, item: CatalogItem, given_params: dict | None = None, persist: bool = False) -> dict:
    """Run one catalog block. Rolled back unless persist=True."""
    params = coerce_params(item.params, given_params)
    result = run_steps(conn, item.steps, params, control="commit" if persist else "rollback")
    result.update({"id": item.id, "sql": item.sql, "persisted": result["outcome"] == "COMMIT"})
    expected = item.meta.get("expect_error")
    if expected:
        got = result["error"]["sqlstate"] if result["error"] else None
        result["expected_error"] = expected
        result["expectation_met"] = got == expected
    return result


def count_statements(sql_text: str) -> int:
    """Count ';'-separated statements, ignoring ';' inside quotes, comments
    and $tag$...$tag$ bodies. Used to keep the sandbox to one statement per step."""
    count, i, n, has_content = 0, 0, len(sql_text), False
    while i < n:
        ch = sql_text[i]
        if sql_text.startswith("--", i):                      # line comment
            i = sql_text.find("\n", i)
            i = n if i == -1 else i
            continue
        if sql_text.startswith("/*", i):                      # block comment
            end = sql_text.find("*/", i + 2)
            i = n if end == -1 else end + 2
            continue
        if ch in ("'", '"'):                                  # quoted literal / identifier
            j = i + 1
            while j < n:
                if sql_text[j] == ch:
                    if j + 1 < n and sql_text[j + 1] == ch:   # doubled quote = escaped
                        j += 2
                        continue
                    break
                j += 1
            i, has_content = j + 1, True
            continue
        m = re.match(r"\$[A-Za-z_]*\$", sql_text[i:])          # dollar-quoted body
        if m:
            end = sql_text.find(m.group(0), i + len(m.group(0)))
            i, has_content = (n if end == -1 else end + len(m.group(0))), True
            continue
        if ch == ";":
            count += has_content
            has_content = False
        elif not ch.isspace():
            has_content = True
        i += 1
    return count + has_content


def run_sql_text(conn, text: str, given_params: dict | None, persist: bool,
                 defaults: dict | None = None) -> dict:
    """Sandbox: run user-edited SQL (one statement per @step), 5 s timeout."""
    steps = split_steps(text)
    if not steps:
        raise ParamError("Nothing to run")
    for step in steps:
        if count_statements(step.sql) > 1:
            raise ParamError("The sandbox runs ONE statement per step. Separate statements "
                             "with '-- @step: label' lines, or run them one at a time.")
    params = coerce_params(defaults or {}, given_params)
    result = run_steps(conn, steps, params, control="commit" if persist else "rollback", timeout="5s")
    result.update({"sql": text, "persisted": result["outcome"] == "COMMIT"})
    return result


# ---------------------------------------------------------------------------
# EXPLAIN with / without an index
# ---------------------------------------------------------------------------
EXPLAIN_PREFIX = re.compile(r"^\s*EXPLAIN\s*(\([^)]*\))?\s*", re.IGNORECASE)


def _walk(node: dict, depth: int = 0, out: list | None = None) -> list:
    """Flatten the JSON plan tree into a list of nodes (for highlighting)."""
    out = [] if out is None else out
    out.append({
        "depth": depth,
        "node_type": node.get("Node Type"),
        "relation": node.get("Relation Name"),
        "index": node.get("Index Name"),
        "join_type": node.get("Join Type"),
        "startup_cost": node.get("Startup Cost"),
        "total_cost": node.get("Total Cost"),
        "plan_rows": node.get("Plan Rows"),
        "actual_rows": node.get("Actual Rows"),
        "actual_ms": node.get("Actual Total Time"),
        "loops": node.get("Actual Loops"),
        "shared_hit": node.get("Shared Hit Blocks"),
        "shared_read": node.get("Shared Read Blocks"),
        "filter": node.get("Filter") or node.get("Index Cond") or node.get("Recheck Cond") or node.get("Hash Cond"),
        "rows_removed": node.get("Rows Removed by Filter"),
    })
    for child in node.get("Plans", []) or []:
        _walk(child, depth + 1, out)
    return out


def explain_item(conn, item: CatalogItem, given_params: dict | None, mode: str) -> dict:
    """EXPLAIN (ANALYZE, BUFFERS) a benchmark, optionally with its index dropped.

    without_index runs:  BEGIN; DROP INDEX ...; EXPLAIN ...; ROLLBACK;
    DDL is transactional in PostgreSQL, so ROLLBACK brings the index back and
    other sessions never see it missing (they wait on its lock meanwhile).
    """
    index = item.meta.get("index")
    params = coerce_params(item.params, given_params)
    inner_sql = EXPLAIN_PREFIX.sub("", item.steps[-1].sql, count=1)
    if missing_params(inner_sql, params.keys()):
        raise ParamError("Missing parameter(s): " + ", ".join(missing_params(inner_sql, params.keys())))
    inner = to_psycopg(inner_sql, params.keys())

    executed: list[str] = []
    with conn.cursor() as cur:
        cur.execute("BEGIN"); executed.append("BEGIN;")
        cur.execute("SET LOCAL statement_timeout = '120s'")
        executed.append("SET LOCAL statement_timeout = '120s';")
        try:
            if mode == "without_index":
                if not index:
                    raise ParamError(f"{item.id} declares no @index")
                cur.execute("SELECT 1 FROM pg_indexes WHERE schemaname = 'pharmacy' AND indexname = %s", (index,))
                if cur.fetchone() is None:
                    raise ParamError(f"Index {index} does not exist")
                cur.execute(pgsql.SQL("DROP INDEX {}").format(pgsql.Identifier("pharmacy", index)))
                executed.append(f"DROP INDEX pharmacy.{index};")

            # 1) warm-up run (fills the buffer cache so both modes are compared fairly)
            cur.execute("EXPLAIN (ANALYZE, FORMAT JSON) " + inner, params)
            cur.fetchall()
            executed.append(f"EXPLAIN (ANALYZE, FORMAT JSON) {inner_sql};   -- warm-up, discarded")
            # 2) measured run, JSON for the UI
            cur.execute("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) " + inner, params)
            plan_json = cur.fetchone()[0]
            executed.append(f"EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) {inner_sql};")
            # 3) PostgreSQL's own text output
            cur.execute("EXPLAIN (ANALYZE, BUFFERS) " + inner, params)
            plan_text = "\n".join(r[0] for r in cur.fetchall())
            executed.append(f"EXPLAIN (ANALYZE, BUFFERS) {inner_sql};")
        finally:
            cur.execute("ROLLBACK"); executed.append("ROLLBACK;")

    if isinstance(plan_json, str):
        plan_json = json.loads(plan_json)
    top = plan_json[0]
    root = top["Plan"]
    nodes = _walk(root)
    return {
        "id": item.id,
        "mode": mode,
        "index": index,
        "params": {k: jsonable(v) for k, v in params.items()},
        "planning_ms": top.get("Planning Time"),
        "execution_ms": top.get("Execution Time"),
        "shared_hit": root.get("Shared Hit Blocks"),
        "shared_read": root.get("Shared Read Blocks"),
        "total_cost": root.get("Total Cost"),
        "nodes": nodes,
        "uses_index": any(n["index"] == index for n in nodes) if index else None,
        "plan_text": plan_text,
        "plan_json": plan_json,
        "statements": executed,
    }


# ---------------------------------------------------------------------------
# Transaction Lab scenarios
# ---------------------------------------------------------------------------
def run_tx_scenario(conn, catalog: dict, block_id: str, given_params: dict | None,
                    force_rollback: bool = False) -> dict:
    """Run a transaction block, then its @after snapshot and optional @cleanup.

    force_rollback (public read-only mode): a COMMIT scenario runs the same
    statements but ends in ROLLBACK instead.
    """
    item = catalog[block_id]
    control = item.meta.get("tx_end", "rollback")
    forced = force_rollback and control == "commit"
    if forced:
        control = "rollback"
    params = coerce_params(item.params, given_params)
    main = run_steps(conn, item.steps, params, control=control, timeout="30s")

    before = [s for s in main["steps"]
              if s["kind"] == "step" and (s.get("label") or "").lower().startswith("before")]

    after = None
    if item.meta.get("after"):
        after_item = catalog[item.meta["after"]]
        after = run_steps(conn, after_item.steps, dict(params), control="rollback")
        after["id"] = after_item.id

    cleanup = None
    if item.meta.get("cleanup"):
        cleanup_item = catalog[item.meta["cleanup"]]
        cleanup = run_steps(conn, cleanup_item.steps, dict(params), control="commit")
        cleanup["id"] = cleanup_item.id

    expected = item.meta.get("expect_error")
    got = main["error"]["sqlstate"] if main["error"] else None
    return {
        "id": item.id,
        "title": item.title,
        "explain": item.explain,
        "mode": control,
        "sql": item.sql,
        "steps": main["steps"],
        "outcome": main["outcome"],
        "error": main["error"],
        "expected_error": expected,
        "expectation_met": (got == expected) if expected else main["error"] is None,
        "before": before,
        "after": after,
        "cleanup": cleanup,
        "params": main["params"],
        "forced_rollback": forced,
    }
