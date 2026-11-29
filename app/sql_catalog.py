"""Reads the annotated SQL blocks from /sql/*.sql.

A block looks like this:

    -- @id: q07_branch_revenue_having
    -- @title: Branches whose monthly revenue exceeds a threshold
    -- @checkpoint: 7
    -- @category: group_by_having
    -- @params: branch_id=1, min_revenue=5000
    -- @explain: ...
    SELECT ...;
    -- @end

Optional header keys: uses, mutates, expect_error, index, compare, tx_end,
after, cleanup. A block body may be split into several statements with
"-- @step: label" lines; a step ending in "\\gset" stores its first row's
columns as parameters for the following steps (psql's own \\gset).

Parameters are written as psql variables (:name for numbers, :'name' for
text) so the files run unchanged in psql. to_psycopg() converts them to
psycopg named parameters %(name)s right before execution — values are always
sent separately from the SQL text (never string-formatted into it).
"""

import re
from dataclasses import dataclass, field

from .db import SQL_DIR

HEADER_RE = re.compile(r"^--\s*@(\w+):\s*(.*?)\s*$")
STEP_RE = re.compile(r"^--\s*@step:\s*(.*?)\s*$")
END_RE = re.compile(r"^--\s*@end\s*$")
GSET_RE = re.compile(r"\\gset\s*$")

# Files that are executed in order by init_db (06 is for manual demos only).
INIT_FILES = [
    "01_schema.sql",
    "02_seed.sql",
    "03_views_procs_triggers.sql",
    "04_indexes.sql",
]


@dataclass
class Step:
    label: str | None
    sql: str           # statement without trailing ';' or '\gset'
    gset: bool = False


@dataclass
class CatalogItem:
    id: str
    title: str
    checkpoint: int
    category: str
    file: str
    sql: str                      # the block body exactly as written in the file
    steps: list[Step]
    explain: str = ""
    params: dict = field(default_factory=dict)   # name -> default value
    meta: dict = field(default_factory=dict)     # other header keys

    @property
    def is_definition(self) -> bool:
        """CREATE VIEW / FUNCTION / ... blocks: shown, not re-run by default."""
        return self.category in {"view", "function", "procedure", "trigger", "index"}

    def to_json(self) -> dict:
        return {
            "id": self.id,
            "title": self.title,
            "checkpoint": self.checkpoint,
            "category": self.category,
            "file": self.file,
            "sql": self.sql,
            "explain": self.explain,
            "params": self.params,
            "steps": [s.label for s in self.steps],
            "is_definition": self.is_definition,
            **self.meta,
        }


def _parse_default(value: str):
    """'1' -> 1, '2.5' -> 2.5, anything else stays a string."""
    value = value.strip()
    for cast in (int, float):
        try:
            return cast(value)
        except ValueError:
            pass
    return value


def _parse_params(text: str) -> dict:
    params = {}
    for part in filter(None, (p.strip() for p in text.split(","))):
        name, _, default = part.partition("=")
        params[name.strip()] = _parse_default(default) if default else None
    return params


def split_steps(body: str) -> list[Step]:
    """Split a block body on '-- @step:' markers into single statements."""
    steps: list[Step] = []
    label, lines = None, []

    def flush():
        text = "\n".join(lines).strip()
        if not text:
            return
        gset = bool(GSET_RE.search(text))
        text = GSET_RE.sub("", text).rstrip().rstrip(";").rstrip()
        steps.append(Step(label=label, sql=text, gset=gset))

    for line in body.splitlines():
        m = STEP_RE.match(line)
        if m:
            flush()
            label, lines = m.group(1), []
        else:
            lines.append(line)
    flush()
    return steps


def parse_file(path) -> list[CatalogItem]:
    items = []
    lines = path.read_text(encoding="utf-8").splitlines()
    i = 0
    while i < len(lines):
        m = HEADER_RE.match(lines[i])
        if not (m and m.group(1) == "id"):
            i += 1
            continue
        # header: consecutive "-- @key: value" lines (but not @step)
        header = {}
        while i < len(lines):
            m = HEADER_RE.match(lines[i])
            if not m or m.group(1) == "step":
                break
            header[m.group(1)] = m.group(2)
            i += 1
        body = []
        while i < len(lines) and not END_RE.match(lines[i]):
            body.append(lines[i])
            i += 1
        i += 1  # skip "-- @end"
        body_text = "\n".join(body).strip("\n")

        known = {"id", "title", "checkpoint", "category", "params", "explain"}
        items.append(CatalogItem(
            id=header["id"],
            title=header.get("title", header["id"]),
            checkpoint=int(header.get("checkpoint", 0)),
            category=header.get("category", ""),
            file=path.name,
            sql=body_text,
            steps=split_steps(body_text),
            explain=header.get("explain", ""),
            params=_parse_params(header.get("params", "")),
            meta={k: v for k, v in header.items() if k not in known},
        ))
    return items


def load_catalog() -> dict[str, CatalogItem]:
    """All blocks of all sql/*.sql files, keyed by id (file order preserved)."""
    catalog: dict[str, CatalogItem] = {}
    for path in sorted(SQL_DIR.glob("*.sql")):
        for item in parse_file(path):
            if item.id in catalog:
                raise ValueError(f"Duplicate @id {item.id} in {path.name}")
            catalog[item.id] = item
    return catalog


# ---------------------------------------------------------------------------
# psql variables  ->  psycopg named parameters
# ---------------------------------------------------------------------------
def to_psycopg(sql: str, names) -> str:
    """Replace :name and :'name' by %(name)s for the given parameter names.

    '%' characters already in the SQL (e.g. LIKE 'a%') are doubled first,
    because psycopg treats a single % as the start of a placeholder.
    The look-behind (?<![:\\w]) keeps casts like ::date untouched.
    """
    out = sql.replace("%", "%%")
    for name in sorted(names, key=len, reverse=True):
        out = re.sub(rf":'{name}'(?!\w)", f"%({name})s", out)
        out = re.sub(rf"(?<![:\w]):{name}(?!\w)", f"%({name})s", out)
    return out


def missing_params(sql: str, names) -> list[str]:
    """psql variables used in the SQL that have no value (for a clear error)."""
    quoted = r"(?<![:\w]):'([A-Za-z_]\w*)'"
    found = set(re.findall(quoted, sql))
    rest = re.sub(quoted, " ", sql)                    # remove :'name'
    rest = re.sub(r"'(?:[^']|'')*'", "''", rest)       # remove string literals ('09:00')
    rest = re.sub(r"--[^\n]*", "", rest)               # remove comments
    found |= set(re.findall(r"(?<![:\w]):([A-Za-z_]\w*)", rest))
    return sorted(found - set(names))
