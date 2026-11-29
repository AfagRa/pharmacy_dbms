# Design decisions

Short answers to "why did you do it this way?", the questions most likely in the oral exam.

## 1. One schema, rebuilt from zero

Everything lives in schema `pharmacy`; `01_schema.sql` starts with
`DROP SCHEMA IF EXISTS pharmacy CASCADE; CREATE SCHEMA pharmacy;`, so every script can be re-run
and always produces the same database. The database time zone is set to **Asia/Baku** so that
`sale_time::date` (used by the expiry and prescription rules) is always the Baku calendar day.

## 2. Keys

* **Surrogate keys** (`GENERATED ALWAYS AS IDENTITY`): short, stable, never change when business
  data changes (a phone number or barcode may be corrected).
* **Natural keys are still enforced** with `UNIQUE` (`branch_code`, `barcode`, `loyalty_card_no`,
  `license_number`, `(branch_id, shelf_code)`, `(branch_id, medication_id, batch_number)` …),
  so duplicates are impossible.
* Money is `NUMERIC(10,2)` (exact decimal; never `float`).
* Every constraint has a name (`fk_sale_branch`, `chk_batch_qty_nonneg` …), so error messages
  identify the rule that was broken.

## 3. Mapping the EER specialization

`person` → {`employee`, `customer`} (overlapping, partial) and `employee` → {`pharmacist`,
`technician`} (disjoint, partial) are mapped **one table per class**: each subtype table has
the same primary key as its supertype, which is also a foreign key to it.

| Alternative | Why not |
|---|---|
| One big `person` table with all columns | Many NULL columns (licence number for cashiers…), and NOT NULL could not be enforced per role |
| Separate tables per concrete type, no supertype table | An employee who is also a customer would have her name and phone stored twice (overlapping specialization) |

**Disjointness without a trigger.** `employee` has `UNIQUE (person_id, job_title)`.
`pharmacist` has a `job_title` column with `CHECK (job_title = 'PHARMACIST')` and the composite FK
`(person_id, job_title) → employee (person_id, job_title)`. A pharmacist row can therefore only
point to an employee whose job_title is 'PHARMACIST' — a technician can never also be a
pharmacist, and changing the employee's job_title is blocked while the subtype row exists.

## 4. Admins have no branch

Admins work for head office. Modelled as `employee.branch_id NULL` plus
`CHECK ((job_title = 'ADMIN') = (branch_id IS NULL))`: comparing two booleans with `=` means
"if and only if", so admins must have no branch **and** everyone else must have one.

## 5. Circular foreign key branch ↔ employee

`employee.branch_id → branch` and `branch.manager_id → employee`. The second FK cannot be
written in `CREATE TABLE branch` because `employee` does not exist yet, so it is added with
`ALTER TABLE` after both tables exist. It is a **composite** FK
`(manager_id, branch_id) → employee (person_id, branch_id)`, which states rule 9 declaratively:
the manager must be an employee **of this branch**. While `manager_id` is NULL (when a branch is
first created) the FK is not checked (MATCH SIMPLE), so the seed can insert branches, then
employees, then set the managers.

## 6. Composite foreign keys for "same branch" rules

A plain FK only says "the row exists". Adding the branch to the FK says "the row exists **in this
branch**":

* `inventory_batch (shelf_id, branch_id) → shelf (shelf_id, branch_id)`: a batch can only be put on
  a shelf of its own branch (rule 6).
* `stock_transfer (source_batch_id, from_branch_id) → inventory_batch (batch_id, branch_id)` (and
  the same for the destination): the transfer's branches always match its batches.

The target of a composite FK must be a declared key, hence the extra `UNIQUE (shelf_id, branch_id)`
and `UNIQUE (batch_id, branch_id)`. They look redundant (the id alone is already unique), but they
are what makes the FK possible. The price is a little controlled redundancy (the branch is
repeated), which the FK itself keeps consistent — see `normalization.md` § 5.

## 7. Constraint or trigger?

Rule of thumb: **declarative first** (it cannot be bypassed and needs no code); a trigger only when
the rule needs other rows, other tables or an "OR".

| Rule | Mechanism | Why |
|---|---|---|
| Stock ≥ 0, discount ≤ price, expiry > manufacture | `CHECK` | Only looks at the row itself |
| Batch on a shelf of its own branch; manager works at the branch | composite FK | Cross-table equality — exactly what an FK expresses |
| Admin ⇔ no branch | `CHECK` | Same row |
| Sale employee active and (same branch **OR** admin) | trigger `trg_sale_validate_employee` | An FK cannot express OR, and admins have `branch_id` NULL |
| Sale line: same branch, not expired on the sale date, enough stock, prescription valid | trigger `trg_sale_item_validate` | Needs the sale row, the batch row, the prescription, dates and sums of other lines |
| Rx medication not on OTC_FRONT | trigger `trg_batch_shelf_zone` | A CHECK cannot read `medication` or `shelf` |
| Every stock change audited | trigger `trg_inventory_audit` | Must happen automatically, whoever changes the stock |
| Sale lines never edited | trigger `trg_prevent_sale_item_update` | "Forbid UPDATE" is not a constraint |
| One lot, one set of dates | trigger `trg_batch_lot_consistency` | Compares rows of the same table |

## 8. How the sale-line trigger works

`BEFORE INSERT ON sale_item`, per row:

1. Reads the sale and **locks the batch row** (`SELECT … FOR UPDATE`). Two cashiers selling the
   last pack at the same time are serialized; the second one sees the updated stock and fails.
2. Checks same branch → not expired on the sale date → enough stock → prescription (medication,
   customer, not cancelled, validity, remaining quantity; the prescription item is locked too).
3. If `unit_price` was not given, it **snapshots** the current list price.
4. Decrements the batch stock. The audit trigger fires on that UPDATE.

Because it is a BEFORE trigger, an exception aborts the INSERT; inside a transaction the whole
sale is then rolled back.

## 9. The audit reason: `app.change_reason`

The audit trigger cannot know *why* stock changed, so the caller tells it through a
**transaction-local setting**: `SET LOCAL app.change_reason = 'WRITE_OFF'` or
`set_config('app.change_reason', 'SALE', true)` (`true` = local). It disappears at COMMIT or
ROLLBACK, so it can never leak into another transaction. The trigger reads it with
`current_setting('app.change_reason', true)` — the `true` returns NULL instead of an error if it
was never set — and falls back to `ADJUSTMENT` (`RECEIPT` for a new batch). Procedures and the
sale trigger reset the label after use, so a later manual UPDATE in the same transaction is not
mislabelled.

## 10. Procedures never COMMIT

`sp_transfer_stock`, `sp_receive_batch` and `sp_write_off_expired` do their work and raise
exceptions on errors, but leave `COMMIT`/`ROLLBACK` to the caller:

* the caller can combine several calls into one unit of work (e.g. receive a delivery and
  immediately transfer part of it), which becomes impossible if a procedure commits half-way;
* a demo can `CALL` a procedure and then `ROLLBACK`, so the database stays unchanged;
* in PostgreSQL a procedure may only COMMIT when it is called outside an explicit transaction
  block, which would make it unusable inside the application's transactions.

## 11. Custom SQLSTATE codes

Business-rule errors use their own codes (`PH001` … `PH009`, see the header of
`03_views_procs_triggers.sql`) via `RAISE EXCEPTION … USING ERRCODE = 'PH003'`. Clients can react
to the *kind* of error (e.g. "insufficient stock" → offer another batch) without parsing message
text, and the demos check that exactly the expected code is raised.

## 12. Derived, not stored

Line price, line total, receipt total, quantity dispensed and prescription status are computed by
views and functions (`v_sale_line_totals`, `v_sale_totals`, `fn_sale_total`,
`fn_remaining_prescription_qty`, `v_prescription_status`). Stored copies could disagree with the
data they summarize. `sale_item.unit_price` **is** stored, because it is the historical price at
the moment of sale, not a copy of the current price.
The audit log's `change_qty` is a `GENERATED ALWAYS AS (new_qty - old_qty) STORED` column, so
PostgreSQL computes it and it cannot disagree with `old_qty` and `new_qty`.

## 13. Indexes

* FK columns used in joins are indexed (PostgreSQL does not do this automatically).
* **Column order** in composite indexes: equality column first, range column second —
  `(branch_id, sale_time)`, `(branch_id, expiry_date)`. Then one branch's rows are contiguous and
  sorted by time, so a date range is one slice of the index.
* **Partial indexes** index only the rows that matter: batches with stock
  (`WHERE quantity_on_hand > 0`) and prescription sale lines
  (`WHERE prescription_item_id IS NOT NULL`, ~1 % of lines). They are smaller, and OTC sale
  inserts do not have to maintain the second one at all.
* **Expression index** `lower(brand_name) text_pattern_ops` for case-insensitive prefix search.
* **Covering order** `(ingredient_id, medication_id)` allows an index-only scan.
* **Costs**: every index is extra disk and extra work on every INSERT/UPDATE/DELETE of its table.
  Tiny tables (medication: 2 pages) gain nothing — the planner correctly prefers a sequential scan
  there, which the performance lab shows honestly.

## 14. DROP INDEX inside a rolled-back transaction

The performance lab measures a plan without its index by running
`BEGIN; DROP INDEX …; EXPLAIN ANALYZE …; ROLLBACK;`. DDL is transactional in PostgreSQL, so the
ROLLBACK restores the index exactly as it was (no rebuild). `DROP INDEX` takes an ACCESS EXCLUSIVE
lock on the table until the ROLLBACK, so other sessions using that table wait for a moment. That is
fine for a local demo, but it should never be done on a busy production server.

## 15. Seed data

* `setseed(0.42)` makes `random()` reproducible; dates are relative to `CURRENT_DATE`, so "expires
  in the next 90 days" and "last 18 months" still make sense on exam day.
* The seed runs **before** the triggers exist (bulk loading 100k lines through row triggers would
  be slow), so it must obey the rules by itself: lines only pick batches of the same branch that
  are received and not expired on the sale date (FEFO), Rx lines only come from valid prescription
  fills, and quantities are **reconciled** at the end
  (`quantity_received = sold + transferred + left`, `quantity_on_hand = left`).
* 11 integrity queries in `05` prove every rule holds (all return 0 rows).
* One subtle bug was found and fixed while building it: an uncorrelated
  `LATERAL (SELECT random())` is evaluated only once, which gave all 600 prescriptions the same date.

## 16. Application ↔ database interaction

* **Raw SQL only** (psycopg 3, no ORM). Rubric SQL is never duplicated in Python: the backend
  parses the `-- @id … -- @end` blocks from `/sql`, so the UI shows exactly the submitted scripts.
* Files use **psql variables** (`:branch_id`, `:'search_text'`) and psql's `\gset`, so `05` and `06`
  run unchanged in psql. Before execution the backend converts the declared names to psycopg
  placeholders `%(branch_id)s` and emulates `\gset`. Values are always sent **separately** from
  the SQL text; user input is never formatted into SQL.
* Connections run in autocommit mode and the backend sends `BEGIN`, `COMMIT` and `ROLLBACK`
  explicitly, so each boundary appears in the step log. Demos are rolled back unless "persist" is ticked.
* The SQL sandbox runs one statement per step, with `SET LOCAL statement_timeout = '5s'`, and rolls back
  by default. It executes arbitrary SQL, so it exists **only locally**.
* **Public deployments are read-only.** With `PUBLIC_DEMO=1` (or on Vercel) the backend refuses
  the sandbox, `persist=true` and the autocommit scenario (HTTP 403), and runs COMMIT scenarios
  with a final ROLLBACK. The guard is enforced in the API (`require_local()` in `main.py`), not
  only by hiding buttons, because anyone can call the API directly. Connections are opened per
  request there, since a serverless function is frozen between requests and a pool's connections
  go stale.

## 17. Data retention

Sales, prescription dispensing and the audit log are **never deleted automatically**. In
pharmacies these are legal records (dispensing of prescription and controlled medicines, tax), and
they are also referenced by other data: `v_prescription_status` derives how much of a prescription
was dispensed from past sale lines, and the audit log explains today's stock. Deleting old
sales would silently change both. If the tables became too large, the right tool is to **archive**
rather than delete — e.g. range-partition `sale`/`sale_item` by month and move old partitions to
cheaper storage — which is outside the scope of this project.
