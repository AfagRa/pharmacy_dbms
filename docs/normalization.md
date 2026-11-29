# Normalization

## 1. Goal and definitions

A relation is in **3NF** when, for every non-trivial functional dependency (FD) `X → A`,
either `X` is a superkey, or `A` is a prime attribute (part of some candidate key).
Equivalently: it is in 2NF (no non-key attribute depends on *part* of a key) and has no
**transitive** dependency (non-key → non-key).
**BCNF** is stricter: every determinant `X` must be a superkey.

Why we care: a dependency that is not "on the key" means the same fact is stored many
times, which causes **update anomalies** (change it in one row but not another),
**insertion anomalies** (cannot record a fact without an unrelated one) and
**deletion anomalies** (deleting one fact destroys another).

## 2. Worked example — from a paper sales receipt to our tables

### UNF (unnormalized): one record per receipt

```
SalesReceipt(
  receipt_no, sale_time, branch_code, branch_name, branch_city, branch_phone,
  cashier_name, cashier_job_title, customer_card_no, customer_name, customer_phone,
  payment_method,
  { barcode, brand_name, category_name, manufacturer_name, manufacturer_country,
    { ingredient_name, strength_value, strength_unit },        -- repeating group in a repeating group
    batch_number, expiry_date, shelf_code, shelf_zone,
    quantity, list_price, discount_per_unit, line_total },     -- repeating group: one per line
  receipt_total )
```

Problems: repeating groups `{…}`; derived values (`line_total`, `receipt_total`) stored;
the medication's name, category and composition are repeated on every receipt that sells it.

### 1NF — atomic values, no repeating groups

Flatten both repeating groups into one row per (receipt, line, ingredient) and drop the
derived columns (`line_total`, `receipt_total` can be computed from the others):

```
Receipt1NF(receipt_no, barcode, batch_number, ingredient_name,
           sale_time, branch_code, branch_name, branch_city, branch_phone,
           cashier_name, cashier_job_title, customer_card_no, customer_name, customer_phone,
           payment_method, brand_name, category_name, manufacturer_name, manufacturer_country,
           strength_value, strength_unit, expiry_date, shelf_code, shelf_zone,
           quantity, list_price, discount_per_unit)
Key: (receipt_no, barcode, batch_number, ingredient_name)
```

### 2NF — remove partial dependencies (attributes that depend on part of the key)

| Partial FD | New relation |
|---|---|
| `receipt_no → sale_time, branch_code, branch_name, branch_city, branch_phone, cashier_name, cashier_job_title, customer_card_no, customer_name, customer_phone, payment_method` | **Sale** |
| `barcode → brand_name, category_name, manufacturer_name, manufacturer_country` | **Medication** |
| `(barcode, ingredient_name) → strength_value, strength_unit` | **MedicationIngredient** |
| `(receipt_no, barcode, batch_number) → quantity, list_price, discount_per_unit` | **SaleItem** |
| `(branch_code, barcode, batch_number) → expiry_date, shelf_code, shelf_zone` | **InventoryBatch** |

### 3NF — remove transitive dependencies (non-key → non-key)

| Relation | Transitive FD | Fix |
|---|---|---|
| Sale | `branch_code → branch_name, branch_city, branch_phone` | **branch** table; sale keeps `branch_id` |
| Sale | `cashier → name, job_title` (name is not even a key — two people can share it) | **person** + **employee**; sale keeps `employee_id` |
| Sale | `customer_card_no → customer_name, customer_phone` | **person** + **customer**; sale keeps `customer_id` |
| Medication | `category_name → (category description)` | **category** table |
| Medication | `manufacturer_name → manufacturer_country` | **manufacturer** table |
| MedicationIngredient | ingredient described by its name only | **active_ingredient** table, M:N via `medication_ingredient` |
| InventoryBatch | `(branch, shelf_code) → shelf_zone` | **shelf** table; batch keeps `shelf_id` |

Surrogate keys (`*_id`, identity columns) replace the natural keys, and the natural keys stay
as `UNIQUE` constraints (`branch_code`, `barcode`, `loyalty_card_no`, `(branch_id, shelf_code)` …).
The remaining tables of the schema (`prescription`, `prescription_item`, `prescriber`,
`supplier`, `stock_transfer`, `inventory_audit_log`, the employee subtypes) come from the
other business documents (a prescription form, a delivery note, a transfer note) by the same steps.

## 3. Functional dependencies of the final schema

`→ *` means "determines every other column of the table".

| Table | Functional dependencies | Candidate keys | NF |
|---|---|---|---|
| branch | `branch_id → *`; `branch_code → *`; `phone → *` | branch_id, branch_code, phone | BCNF |
| person | `person_id → *`; `phone → *`; `email → *` (when not NULL) | person_id, phone, email | BCNF |
| employee | `person_id → branch_id, job_title, hire_date, salary, is_active` | person_id | BCNF |
| pharmacist | `person_id → license_number, license_expiry, job_title`; `license_number → *` | person_id, license_number | 3NF ¹ |
| technician | `person_id → certification_number, supervisor_id, job_title`; `certification_number → *` | person_id, certification_number | 3NF ¹ |
| customer | `person_id → loyalty_card_no, home_branch_id, registered_at`; `loyalty_card_no → *` | person_id, loyalty_card_no | BCNF |
| category | `category_id → name, description`; `name → *` | category_id, name | BCNF |
| manufacturer | `manufacturer_id → name, country`; `name → *` | manufacturer_id, name | BCNF |
| medication | `medication_id → *`; `barcode → *`; `(manufacturer_id, brand_name, dosage_form, pack_size) → *` | the three on the left | BCNF |
| active_ingredient | `ingredient_id → name`; `name → ingredient_id` | ingredient_id, name | BCNF |
| medication_ingredient | `(medication_id, ingredient_id) → strength_value, strength_unit` | (medication_id, ingredient_id) | BCNF |
| supplier | `supplier_id → *`; `name → *` | supplier_id, name | BCNF |
| prescriber | `prescriber_id → *`; `license_number → *` | prescriber_id, license_number | BCNF |
| shelf | `shelf_id → branch_id, shelf_code, zone`; `(branch_id, shelf_code) → shelf_id` | shelf_id, (branch_id, shelf_code) | BCNF |
| inventory_batch | `batch_id → *`; `(branch_id, medication_id, batch_number) → *`; `shelf_id → branch_id`; `(medication_id, batch_number) → manufacture_date, expiry_date` | batch_id, (branch_id, medication_id, batch_number) | see § 5 |
| prescription | `prescription_id → customer_id, prescriber_id, issue_date, valid_until, is_cancelled` | prescription_id | BCNF |
| prescription_item | `prescription_item_id → *`; `(prescription_id, medication_id) → *` | both | BCNF |
| sale | `sale_id → branch_id, employee_id, customer_id, sale_time, payment_method` | sale_id | BCNF |
| sale_item | `sale_item_id → *`; `(sale_id, batch_id) → *` | both | BCNF |
| stock_transfer | `transfer_id → *`; `source_batch_id → from_branch_id`; `destination_batch_id → to_branch_id` | transfer_id | see § 5 |
| inventory_audit_log | `audit_id → *`; `(old_qty, new_qty) → change_qty` ² | audit_id | BCNF ² |

¹ `job_title` in `pharmacist` / `technician` is a constant (`CHECK (job_title = 'PHARMACIST')`).
It carries no information of its own; it exists only so the composite FK
`(person_id, job_title) → employee(person_id, job_title)` can make the subtypes disjoint.

² `change_qty = new_qty − old_qty` is a transitive dependency. It is a
`GENERATED ALWAYS AS (new_qty - old_qty) STORED` column: PostgreSQL computes it and it cannot be
written, so it can never disagree with `old_qty` and `new_qty`. Without it as a free column the
relation is in BCNF.

## 4. Values that are derived instead of stored

| Value | Why it is not a column | Where it is computed |
|---|---|---|
| Sale line price `unit_price − discount_amount`, line total `quantity × (unit_price − discount_amount)` | Fully determined by other columns of the same row; storing it is redundant and can disagree with them. | `v_sale_line_totals` |
| Receipt total | `sale_id → total` would be determined by the *other table* (`sale_item`): adding a line would require updating the header too (update anomaly). | `v_sale_totals`, `fn_sale_total()` |
| Quantity dispensed per prescription item | Equals `SUM(sale_item.quantity)` of the linked lines; a stored copy could drift from the sales. | `fn_remaining_prescription_qty()`, `v_prescription_status` |
| Prescription status (ACTIVE / PARTIALLY_FILLED / FULFILLED / EXPIRED / CANCELLED) | Depends on today's date and on dispensed sums, so a stored status would become wrong by itself overnight. | `v_prescription_status` |
| Audit change `new_qty − old_qty` | Determined by two other columns of the same row. | Generated column `inventory_audit_log.change_qty` (computed by PostgreSQL) |

### Why `sale_item.unit_price` IS stored

It is the list price **at the moment of the sale**. `medication.unit_price` is the *current*
price and changes over time (prices in the data rose ~7 % a year ago). The line price is
therefore not determined by `medication_id` (no FD `medication_id → sale_item.unit_price`);
it is a historical fact of that line: `sale_item_id → unit_price`. Without the snapshot, a
price change would silently rewrite every old receipt.

### Why strength lives in `medication_ingredient`

Strength belongs to a (medication, ingredient) **pair**: Panadol Extra contains
Paracetamol 500 mg *and* Caffeine 65 mg. A `strength` column in `medication` would either be
a non-atomic text ("500 mg + 65 mg", violates 1NF) or force repeating columns
(`strength1`, `strength2`, …). In `medication_ingredient` it depends on the whole key
`(medication_id, ingredient_id)` — exactly 2NF/3NF.

## 5. Controlled redundancy (deliberate, and protected by constraints)

Some columns depend on a non-key column. Two of them are **transitive dependencies** on the key:

* `inventory_batch`: `batch_id → shelf_id` and `shelf_id → branch_id` (a shelf belongs to one
  branch), so `branch_id` depends on the key only through `shelf_id`.
* `stock_transfer`: `transfer_id → source_batch_id → from_branch_id` and
  `transfer_id → destination_batch_id → to_branch_id` (a batch belongs to one branch).

Strict 3NF would drop these branch columns and look the branch up through the shelf or the batch.
They are kept as **deliberate, controlled redundancy**:

* **No anomaly is possible.** The composite foreign keys `(shelf_id, branch_id) → shelf` and
  `(source_batch_id, from_branch_id)`, `(destination_batch_id, to_branch_id) → inventory_batch`
  only accept a branch that matches the shelf or the batch. An inconsistent value cannot be
  stored, so the update anomaly that 3NF is meant to prevent cannot occur.
* **The rules become declarative.** "A batch lies on a shelf of its own branch" (rule 6) is
  enforced by that foreign key, without a trigger.
* **Queries and indexes stay simple.** Almost every stock query filters by branch. With the
  column in the table, it is a plain `WHERE branch_id = …` that the indexes
  `(branch_id, expiry_date)` and `(branch_id, medication_id, …)` can serve. Without it, every query
  would need a join to `shelf`, and an index cannot span two tables.

All columns kept this way:

| Column | Dependency | Why it is kept | What prevents inconsistency |
|---|---|---|---|
| `inventory_batch.branch_id` | `shelf_id → branch_id` | Rule 6: "the shelf is in the same branch as the batch", and fast branch filtering of stock | `FOREIGN KEY (shelf_id, branch_id) REFERENCES shelf (shelf_id, branch_id)` — a shelf of another branch is rejected |
| `stock_transfer.from_branch_id`, `to_branch_id` | `source_batch_id → from_branch_id`, `destination_batch_id → to_branch_id` | The transfer note names both branches; `CHECK (from_branch_id <> to_branch_id)` | `FOREIGN KEY (source_batch_id, from_branch_id) REFERENCES inventory_batch (batch_id, branch_id)` and the same for the destination |
| `pharmacist.job_title`, `technician.job_title` | constant | Disjoint specialization | `CHECK` + composite FK to `employee (person_id, job_title)` |
| `inventory_batch.manufacture_date`, `expiry_date` | `(medication_id, batch_number) → manufacture_date, expiry_date` (a manufacturer lot has one set of dates) | See below — performance | trigger `trg_batch_lot_consistency` (+ integrity check `i11`) |

**Lot dates — deliberate denormalization.** A lot that is transferred to another branch gets
its own `inventory_batch` row there, so its two dates are stored once per branch.
`(medication_id, batch_number)` is not a key of `inventory_batch`, so strictly this
dependency is not 3NF. The fully normalized design would move the dates into a separate
`medication_lot (medication_id, batch_number, manufacture_date, expiry_date)` table.
The dates stay on the branch row on purpose:

* the most frequent stock questions ("what expires soon **at this branch**", FEFO picking,
  the sale-line expiry check) filter on branch **and** expiry together; with both columns in
  one table they are served by the partial index `idx_batch_expiry_in_stock (branch_id,
  expiry_date) WHERE quantity_on_hand > 0` — an index cannot span two tables;
* the redundancy is small (only transferred lots have more than one copy) and is **guarded**:
  `trg_batch_lot_consistency` rejects any insert/update that would give one lot two different
  dates (SQLSTATE PH009), and `sp_transfer_stock` copies the dates from the source row.

So the update anomaly the normal forms protect against cannot occur — it is the same
"controlled redundancy" pattern as the rows above, protected by a trigger instead of an FK
because the rule compares rows of the same table.

## 6. Conclusion

Every table has a single-theme key, all non-key attributes depend on "the key, the whole
key and nothing but the key", and repeating groups and derived totals are gone. The schema is
in **3NF** (most tables in **BCNF**) except for the few deliberately repeated columns of § 5.
Each of those is either constant or locked to its determinant by a composite foreign key or a
trigger, so none of them can produce an update anomaly.
