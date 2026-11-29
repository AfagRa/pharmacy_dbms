# Requirements analysis

## 1. Problem domain

A pharmacy chain in **Azerbaijan** (currency **AZN**) operates several branches — two in Baku
(Nizami, Yasamal) and one in Ganja. Today each branch keeps its own spreadsheets, so nobody can
answer simple chain-wide questions: *Where else is this product in stock? Which lots expire next
month? Has this prescription already been dispensed elsewhere? Why does the stock count not match
the shelf?*

The system replaces this with one PostgreSQL database that keeps **shared master data centrally**
and **operational data per branch**:

| Shared (central) | Per branch |
|---|---|
| medication catalog, categories, active ingredients and their strengths | employees (except admins) |
| manufacturers, suppliers | shelves and storage zones |
| prescribers (doctors), customers | batch-level stock with expiry dates |
| | sales, prescription fulfilment, stock transfers, audit trail |

## 2. System objectives

1. Never sell what is not there: stock per batch, never negative, never expired.
2. Dispense prescription-only medication only against a valid prescription of the same customer,
   without exceeding the prescribed quantity, also across several visits (partial fills).
3. Keep a complete, automatic audit trail of every stock movement.
4. Move stock between branches safely (no packs lost half-way).
5. Give managers reports: revenue, top sellers, discounts, expiring and low stock.
6. Help staff find a product quickly: by name, category or active ingredient, with shelf location.

## 3. Users

| Role | Branch | Main tasks |
|---|---|---|
| **Admin** | none (head office) — `branch_id IS NULL` | Any operation at any branch: sales, transfers, receipts, write-offs; reporting |
| **Manager** | exactly one; is `branch.manager_id` | Runs the branch; sales; receives deliveries; transfers stock out |
| **Pharmacist** | exactly one | Dispenses prescriptions; OTC sales; supervises technicians; has a licence |
| **Technician** | exactly one | Stock handling and shelving under a supervising pharmacist; has a certification |
| **Cashier** | exactly one | Over-the-counter sales |
| *Customer* (not a system user) | optional home branch | Buys, holds a loyalty card, receives prescriptions |

A person may be **both** an employee and a customer (staff shopping in their own pharmacy).

## 4. Functional requirements

| # | Requirement | Implemented by |
|---|---|---|
| F1 | Maintain the catalog: medications, categories, manufacturers, composition with strengths | `medication`, `category`, `manufacturer`, `active_ingredient`, `medication_ingredient`, `v_medication_composition` |
| F2 | Track stock per branch per batch with expiry, shelf, supplier and cost | `inventory_batch`, `shelf`, `v_branch_inventory` |
| F3 | Record sales with several lines and per-unit discounts | `sale`, `sale_item`, `trg_sale_item_validate`, `v_sale_totals` |
| F4 | Dispense prescriptions, possibly in several partial fills | `prescription`, `prescription_item`, `fn_remaining_prescription_qty`, `v_prescription_status` |
| F5 | Transfer stock between branches | `sp_transfer_stock`, `stock_transfer` |
| F6 | Receive deliveries | `sp_receive_batch` |
| F7 | Write off expired stock | `sp_write_off_expired` |
| F8 | Audit every stock change | `inventory_audit_log`, `trg_inventory_audit` |
| F9 | Reports: revenue, top sellers, discounts, expiring / low stock | queries `q10`–`q22`, `v_expiring_soon`, `v_low_stock`, `fn_expiring_batches` |
| F10 | Find a medication by name / category / ingredient with stock and shelf at a branch | `fn_find_medications`, Medication Finder |

## 5. Business rules

| # | Rule | Enforced by |
|---|---|---|
| 1 | Stock is per batch per branch; `quantity_on_hand` ≥ 0. Expiry belongs to the batch. | `CHECK chk_batch_qty_nonneg`; `expiry_date` on `inventory_batch` |
| 2 | A sale line takes stock only from a batch of the **same branch**, **not expired** on the sale date, with **enough quantity**. | trigger `trg_sale_item_validate` |
| 3 | Regular employees belong to exactly one branch; admins to none. A sale's employee is active and works at that branch or is an admin. | `CHECK chk_employee_admin_no_branch`; trigger `trg_sale_validate_employee` |
| 4 | Rx medication needs a prescription item for the same medication and customer, not cancelled, still valid, not over-dispensed. | trigger `trg_sale_item_validate` |
| 5 | A line stores the list price at sale time and a per-unit discount, 0 ≤ discount ≤ price. Prices and totals are derived. | `CHECK chk_sale_item_discount`; views |
| 6 | Every batch sits on a shelf of its own branch; Rx medication never on `OTC_FRONT`. | composite FK `fk_batch_shelf_same_branch`; trigger `trg_batch_shelf_zone` |
| 7 | Every change to `quantity_on_hand` is logged with a reason. | trigger `trg_inventory_audit` |
| 8 | A transfer moves quantity to the batch with the same lot number in the other branch, atomically. | `sp_transfer_stock` inside the caller's transaction |
| 9 | A branch manager works at that branch. | composite FK `fk_branch_manager` |
| + | One manufacturer lot has one set of dates in every branch. | trigger `trg_batch_lot_consistency` |

## 6. Data requirements (volumes)

3 branches · 30 employees (2 admins) · ~300 customers · 40 prescribers · 13 categories ·
15 manufacturers · 130 active ingredients · 141 medications · 36 shelves · ~1,200 batches ·
600 prescriptions · ~40,000 sales with ~96,000 lines over 18 months. That is large enough for
`EXPLAIN ANALYZE` to show real differences between plans.

## 7. Non-functional requirements

* Rules are enforced **in the database** (constraints, triggers), not only in the application.
* Every SQL statement used by the application is visible, explainable, and parameterized: no ORM,
  and no user value is ever formatted into SQL text.
* The whole database can be rebuilt from scratch with one command (`python -m app.init_db`).

## 8. Assumptions

* Quantities are packs; `unit_price` / `unit_cost` are per pack in AZN.
* Time zone Asia/Baku; a batch can be sold up to and including its expiry date.
* Returns and corrections are new transactions; sale lines are never edited.
* "Low stock" = fewer than 20 usable packs of a product at a branch (a fixed threshold).
* Sales history is kept indefinitely (pharmacy and tax records must be retained); no automatic deletion.
* Prescribers are external doctors, not employees; prescriptions are entered by pharmacy staff.
