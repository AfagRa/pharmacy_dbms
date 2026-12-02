# Multi-Branch Pharmacy Management System

Database Management Systems — final project. A PostgreSQL database for a chain of pharmacies in Azerbaijan
(prices in AZN), with a small web app that demonstrates every part of the project live:
ER/EER model, schema, normalization, queries, views, functions, procedures, triggers,
transactions, indexes and query-performance analysis.

**Live demo:** <https://pharmacydb.vercel.app/>. This public demo is read-only: every query
and demo is rolled back, and the SQL sandbox works only in a local installation (see
[Public / serverless deployment](#public--serverless-deployment-read-only)).

### Submission contents

Afaq Ramazanlı · IT24.1 · Database Management Systems

| Deliverable (course requirement) | Path |
|---|---|
| Project report | [`docs/report/REPORT.pdf`](docs/report/REPORT.pdf) |
| Database scripts (schema, constraints, data, views, functions, procedures, triggers, indexes, queries, transactions) | [`sql/01_schema.sql`](sql) … [`sql/06_transactions.sql`](sql) |
| ER / EER / relational schema diagrams | [`er-diagram.png`](docs/diagrams/er-diagram.png), [`eer-diagram.png`](docs/diagrams/eer-diagram.png), [`relational-schema.png`](docs/diagrams/relational-schema.png) in [`docs/diagrams/`](docs/diagrams) (the `.svg` files are shown by the web app) |
| Presentation | [`docs/presentation/slides.pptx`](docs/presentation/slides.pptx) and [`slides.pdf`](docs/presentation/slides.pdf) |
| Application source code | [`app/`](app) (FastAPI backend), [`frontend/`](frontend) (web UI) |
| Supporting documents | [`docs/requirements.md`](docs/requirements.md), [`docs/normalization.md`](docs/normalization.md), [`docs/design-decisions.md`](docs/design-decisions.md) |

* **Database:** PostgreSQL 16+ (developed on 18), schema `pharmacy`, 21 tables in 3NF
* **Backend:** Python 3.11+, FastAPI, psycopg 3 — raw SQL only, no ORM
* **Frontend:** plain HTML + JavaScript, Tailwind, marked and highlight.js from CDNs, with no build step

All SQL lives in [`sql/`](sql). The web app reads the annotated blocks from those files, so
what you see in the browser is exactly the submitted SQL.

---

## 1. Prerequisites

| Tool | Version | Check with |
|---|---|---|
| PostgreSQL | 16 or newer | `psql --version` |
| Python | 3.11 or newer | `python --version` |
| A browser | any modern one | — |

### Installing PostgreSQL

* **Windows:** download the installer from <https://www.postgresql.org/download/windows/>.
  Keep the default port **5432**, remember the password you choose for the `postgres` user, and
  tick "Command Line Tools". Add `C:\Program Files\PostgreSQL\<version>\bin` to your `PATH` so
  `psql` works in a terminal.
* **macOS:** `brew install postgresql@16 && brew services start postgresql@16`
  (or Postgres.app from <https://postgresapp.com>).
* **Linux (Debian/Ubuntu):** `sudo apt install postgresql` — the service starts automatically.
  Use `sudo -u postgres psql` to connect as the superuser.

## 2. Create the database (optional — `init_db` can do it)

`python -m app.init_db` creates the database automatically if it does not exist, provided the user
in `.env` is allowed to create databases (the `postgres` superuser is). If you prefer a dedicated
user, run this once in `psql` as `postgres`:

```sql
CREATE USER pharmacy_app WITH PASSWORD 'choose-a-password';
CREATE DATABASE pharmacy_db OWNER pharmacy_app;
```

or, from a terminal: `createdb -U postgres pharmacy_db`.

## 3. Install and run

```bash
# 1. get the code, then inside the project folder:
python -m venv .venv
# Windows:  .venv\Scripts\activate        macOS/Linux:  source .venv/bin/activate
pip install -r requirements.txt

# 2. connection settings
cp .env.example .env          # Windows: copy .env.example .env
# edit .env:  DATABASE_URL=postgresql://USER:PASSWORD@localhost:5432/pharmacy_db

# 3. build the database (schema, data, views/functions/triggers, indexes) and self-test it
python -m app.init_db

# 4. start the web app
uvicorn app.main:app --reload
```

Open <http://localhost:8000>.

`init_db` runs `01 → 04` and then executes every block of `05_queries_explain.sql` inside a
rolled-back transaction as a smoke test (integrity checks must return 0 rows, "fail" demos must
raise their expected error). It is idempotent: running it again rebuilds everything from zero
(about 10 seconds). Use `python -m app.init_db --skip-checks` to only build.

## 4. Running the SQL files by hand (psql / pgAdmin)

```bash
psql -U postgres -d pharmacy_db -f sql/01_schema.sql
psql -U postgres -d pharmacy_db -f sql/02_seed.sql
psql -U postgres -d pharmacy_db -f sql/03_views_procs_triggers.sql
psql -U postgres -d pharmacy_db -f sql/04_indexes.sql
psql -U postgres -d pharmacy_db -f sql/05_queries_explain.sql     # demos, all rolled back
psql -U postgres -d pharmacy_db -f sql/06_transactions.sql        # transaction demos — COMMITs 2 changes
```

* `05` and `06` use **psql variables** (`\set branch_id 1`, then `:branch_id` in the SQL) and
  `\gset` (stores a query's result in variables). Change a parameter with e.g. `\set branch_id 3`.
* The "fail" demos in `05` raise errors **on purpose**; each is followed by `ROLLBACK`, so psql
  simply continues. You will see exactly 11 `ERROR` lines.
* In **pgAdmin**, files `01–04` run fine in the Query Tool. For `05`/`06` use pgAdmin's
  **PSQL Tool** (right-click the database → PSQL Tool), because the Query Tool does not understand
  `\set` / `\gset`.

## 5. Project structure

```
.
├── app/                     FastAPI backend
│   ├── main.py              API endpoints + serves the frontend
│   ├── db.py                connection pool, settings from .env
│   ├── sql_catalog.py       parses the -- @id … -- @end blocks in sql/*.sql
│   ├── runner.py            runs blocks step by step: BEGIN/COMMIT/ROLLBACK, EXPLAIN, sandbox
│   └── init_db.py           python -m app.init_db
├── frontend/                single-page app (index.html, app.js, styles.css)
├── sql/
│   ├── 01_schema.sql        schema, 21 tables, all constraints
│   ├── 02_seed.sql          deterministic Azerbaijani sample data (~40k sales)
│   ├── 03_views_procs_triggers.sql
│   ├── 04_indexes.sql       secondary indexes with rationale
│   ├── 05_queries_explain.sql  integrity checks, queries, demos, EXPLAIN benchmarks
│   └── 06_transactions.sql  COMMIT / ROLLBACK / autocommit scenarios
├── docs/
│   ├── requirements.md      requirements analysis
│   ├── normalization.md     FDs, UNF → 3NF walkthrough
│   ├── design-decisions.md  why things are built the way they are
│   ├── report/              REPORT.pdf
│   ├── diagrams/            ER, EER, relational schema (.png); .svg versions for the web app
│   └── presentation/        slides.pptx, slides.pdf
├── requirements.txt         Python dependencies (also used by the Vercel deployment)
└── .env.example
```


## 6. ER diagram

The conceptual model is drawn in Chen notation:

* **Shapes:** rectangles for entity types and diamonds for relationship types. To keep the
  complete diagram readable, attributes are listed in § 4.1 of the report (the web app also shows
  the model with attribute ovals, split by area).
* **Weak entity:** a double rectangle with a double diamond for its identifying relationship.
* **Lines:** 1 / N / M on each line. A double line means total participation, drawn by business
  intent (e.g. every sale has at least one line).
* **Specialization:** an IS-A box between superclass and subclasses, with the constraints in
  words, as in the EER lecture.

It contains no foreign keys and no junction tables. The full report version, with every
relationship's cardinality and participation checked against the schema, is in § 4 of
[`REPORT.pdf`](docs/report/REPORT.pdf).

![Complete ER diagram](docs/diagrams/er-diagram.png)

Colours mark the four subject areas: blue = people and branches, green = catalog,
amber = inventory, pink = prescriptions and sales. The attributes of every entity are listed in
§ 4.1 of the report.

### Relational schema

![Relational schema](docs/diagrams/relational-schema.png)

21 tables in schema `pharmacy`: the key icon marks primary keys and the lines are foreign keys.
Every relation in PK/FK notation, the data types and the constraints are in § 6 of the report.
The web app's diagrams page also shows the schema split by subject area.

## 7. EER diagram (specialization)

![EER diagram](docs/diagrams/eer-diagram.png)

As in the EER lecture, each class box lists its own attributes and IS-A lines join the
superclass to its subclasses; the constraints are written in words.


* **PERSON → {EMPLOYEE, CUSTOMER}: overlapping + partial.** A person can be both (5 employees
  are also customers), or neither of them yet.
* **EMPLOYEE → {PHARMACIST, TECHNICIAN}: disjoint + partial**, defined by `job_title`.
  Disjointness is enforced without a trigger by the composite FK `(person_id, job_title)` plus
  `CHECK (job_title = 'PHARMACIST')`. Admins, managers and cashiers have no subclass.
* **Mapping:** one relation for the superclass and one per subclass. Each subclass's primary key
  is also a foreign key to its superclass.

Normalization (functional dependencies, UNF → 3NF) is in [`docs/normalization.md`](docs/normalization.md),
the reasoning behind each design choice in [`docs/design-decisions.md`](docs/design-decisions.md).

## 8. Using the web app

* **Sidebar:** the 14 demonstration checkpoints of the rubric, in order.
* **Branch selector (top):** every branch-aware query, demo and finder search uses it.
* **Cards:** click to see the SQL, its explanation, inputs for parameters and the live result.
  Demos that change data run in a transaction that is **rolled back**, unless you tick "commit".
  **Edit & run** lets you modify any query live (5-second timeout, rolled back by default).
* **Transaction Lab:** step-by-step timelines for COMMIT, ROLLBACK and "no transaction".
* **Performance Lab:** the same query with and without its index, plans side by side.
* **Medication Finder** (top right).
* **Audit log:** every trigger, procedure and transaction demo that changes stock shows the new
  `inventory_audit_log` rows in its own result, read inside the same transaction before it is
  rolled back.

> ⚠️ Locally the app includes a SQL sandbox that executes arbitrary SQL and lets you commit changes.

### Public / serverless deployment (read-only)

When the environment variable `PUBLIC_DEMO=1` is set — or automatically on **Vercel**, which sets
`VERCEL` — the app switches to **public read-only mode**:

| | Local | Public (`PUBLIC_DEMO=1` / Vercel) |
|---|---|---|
| Database connections | connection pool | one short-lived `psycopg.connect()` per request (`connect_timeout=10`, `prepare_threshold=None`) |
| SQL sandbox / "Edit & run" | ✓ | disabled (HTTP 403) |
| "commit changes (persist)" | ✓ | disabled (HTTP 403) |
| Transaction Lab COMMIT scenarios | COMMIT | same statements, ends in **ROLLBACK** |
| Transaction Lab no-transaction scenario | ✓ (writes, then cleans up) | disabled |
| Queries, demos, EXPLAIN with/without index | ✓ (rolled back) | ✓ (rolled back) |

`/api/health` reports `"public": true` and, when the database cannot be reached, the complete
libpq error in `error_text`. Note that Vercel functions cannot reach IPv6-only hosts (e.g.
Supabase's direct `db.<project>.supabase.co`); use the provider's IPv4 pooler connection string
as `DATABASE_URL`.

## 9. Troubleshooting

| Problem | Fix |
|---|---|
| `password authentication failed for user …` | Wrong user/password in `.env`. Test with `psql "postgresql://USER:PASSWORD@localhost:5432/postgres"`. |
| `connection refused` / `could not connect to server` | PostgreSQL is not running. Windows: start the "postgresql-x64-NN" service (Services app); macOS: `brew services start postgresql@16`; Linux: `sudo systemctl start postgresql`. |
| `database "pharmacy_db" does not exist` | Run `python -m app.init_db` (creates it) or `createdb pharmacy_db`. |
| `permission denied to create database` | Use a user with CREATEDB, or create the database as `postgres` first (section 2). |
| `[Errno 10048]` / `address already in use` on port 8000 | Another server is running. Stop it, or start on another port: `uvicorn app.main:app --port 8001`. |
| `pip install` fails on `psycopg` | Upgrade pip (`python -m pip install --upgrade pip`); `psycopg[binary]` ships prebuilt wheels, so no compiler is needed. |
| `'psql' is not recognized` (Windows) | Add `C:\Program Files\PostgreSQL\<version>\bin` to `PATH`, or use the full path. |
| Odd characters (Ə, ş) in psql on Windows | Run `chcp 65001` before `psql`, or use pgAdmin; the scripts set `client_encoding = 'UTF8'`. |
| The page shows old content | Hard-refresh the browser (Ctrl + F5). |
