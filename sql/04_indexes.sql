-- =============================================================================
-- 04_indexes.sql — secondary indexes (checkpoint 13).
--
-- Already indexed automatically (no extra index needed):
--   * every PRIMARY KEY and UNIQUE constraint creates a B-tree index, e.g.
--     uq_sale_item_batch (sale_id, batch_id) already serves "lines of a sale"
--     lookups because sale_id is its FIRST column;
--     uq_batch_number (branch_id, medication_id, batch_number) already serves
--     "batches of medication X at branch Y";
--     pk_medication_ingredient (medication_id, ingredient_id) serves
--     "ingredients of medication X" — but NOT "medications containing
--     ingredient Y" (see idx_med_ingr_ingredient below).
--   * PostgreSQL does NOT index foreign-key columns automatically — that is
--     why the FK columns used in joins are indexed here.
--
-- General cost of every index: each INSERT/UPDATE/DELETE on the table must
-- also update the index (write overhead), and it takes disk/RAM. So we only
-- index columns that real, frequent queries filter, join or sort on.
-- =============================================================================

SET search_path = pharmacy, public;

-- @id: idx_sale_branch_time
-- @title: sale (branch_id, sale_time)
-- @checkpoint: 13
-- @category: index
-- @explain: Serves branch sales reports for a date range (q_branch_sales_range, running revenue, dashboards): WHERE branch_id = ? AND sale_time BETWEEN ? AND ?. Column order: equality column (branch_id) first, range column (sale_time) second — so all rows for one branch are contiguous and sorted by time, and the range becomes one index slice. The reverse order would force scanning every branch inside the time range. Cost: one extra B-tree entry per sale (~40k rows, ~1–2 MB).
CREATE INDEX idx_sale_branch_time ON sale (branch_id, sale_time);
-- @end

-- @id: idx_sale_customer
-- @title: sale (customer_id)
-- @checkpoint: 13
-- @category: index
-- @explain: Serves customer purchase history and the "customers spending above their branch average" query: WHERE customer_id = ?. FK column, not indexed automatically. About half the sales are walk-ins (NULL); B-tree still stores NULLs, which is acceptable here. Cost: small (one int per sale).
CREATE INDEX idx_sale_customer ON sale (customer_id);
-- @end

-- @id: idx_sale_employee
-- @title: sale (employee_id)
-- @checkpoint: 13
-- @category: index
-- @explain: Serves "sales per employee" reports and makes deleting/deactivating an employee check fk_sale_employee without a full scan of sale. Cost: small.
CREATE INDEX idx_sale_employee ON sale (employee_id);
-- @end

-- @id: idx_sale_item_batch
-- @title: sale_item (batch_id)
-- @checkpoint: 13
-- @category: index
-- @explain: Serves joins from inventory_batch to its sale lines (units sold per batch / per medication, top sellers per branch) and FK checks on fk_sale_item_batch. The UNIQUE (sale_id, batch_id) index cannot be used for batch_id alone because batch_id is its SECOND column. Cost: ~100k entries — the largest index we add; every sale line insert pays for it.
CREATE INDEX idx_sale_item_batch ON sale_item (batch_id);
-- @end

-- @id: idx_sale_item_rx_item
-- @title: sale_item (prescription_item_id) — partial
-- @checkpoint: 13
-- @category: index
-- @explain: Serves "how much was already dispensed for this prescription item" (fn_remaining_prescription_qty, run by the sale-line trigger on every Rx sale, and v_prescription_status). PARTIAL index: only ~1 % of lines have a prescription, so WHERE prescription_item_id IS NOT NULL keeps it tiny and OTC inserts don't pay for it at all.
CREATE INDEX idx_sale_item_rx_item ON sale_item (prescription_item_id)
    WHERE prescription_item_id IS NOT NULL;
-- @end

-- @id: idx_batch_expiry_in_stock
-- @title: inventory_batch (branch_id, expiry_date) — partial, in-stock only
-- @checkpoint: 13
-- @category: index
-- @explain: Serves expiring-stock queries (v_expiring_soon, fn_expiring_batches, FEFO picking): WHERE branch_id = ? AND quantity_on_hand > 0 AND expiry_date < ?. PARTIAL (WHERE quantity_on_hand > 0): empty batches are never interesting here, so they are left out of the index. Equality column first, range column second. Note: rows move in/out of a partial index when their stock goes to/from 0 — a small write cost.
CREATE INDEX idx_batch_expiry_in_stock ON inventory_batch (branch_id, expiry_date)
    WHERE quantity_on_hand > 0;
-- @end

-- @id: idx_batch_medication
-- @title: inventory_batch (medication_id)
-- @checkpoint: 13
-- @category: index
-- @explain: Serves "where is medication X in the whole chain" and joins from medication to batches when the branch is not fixed. The unique (branch_id, medication_id, batch_number) index leads with branch_id, so it cannot serve medication-only lookups.
CREATE INDEX idx_batch_medication ON inventory_batch (medication_id);
-- @end

-- @id: idx_medication_brand_lower
-- @title: medication (lower(brand_name) text_pattern_ops) — expression index
-- @checkpoint: 13
-- @category: index
-- @explain: Serves the case-insensitive prefix search of the Medication Finder: WHERE lower(brand_name) LIKE 'pan%'. Expression index: it indexes the RESULT of lower(), so the query must use exactly lower(brand_name). text_pattern_ops makes LIKE 'prefix%' usable regardless of the database collation (a plain index only supports LIKE in the C collation). A leading wildcard ('%pan%') can never use a B-tree.
CREATE INDEX idx_medication_brand_lower ON medication (lower(brand_name) text_pattern_ops);
-- @end

-- @id: idx_med_ingr_ingredient
-- @title: medication_ingredient (ingredient_id, medication_id)
-- @checkpoint: 13
-- @category: index
-- @explain: Serves "all medications containing ingredient Y" (EXISTS subquery, Finder filter). The primary key is (medication_id, ingredient_id): great for "ingredients of medication X", useless for ingredient-first lookups because a composite B-tree is sorted by its first column. This index reverses the order; including medication_id makes it covering (index-only scan, no table visit).
CREATE INDEX idx_med_ingr_ingredient ON medication_ingredient (ingredient_id, medication_id);
-- @end

-- @id: idx_prescription_customer
-- @title: prescription (customer_id)
-- @checkpoint: 13
-- @category: index
-- @explain: Serves "prescriptions of this customer" at the counter and FK checks for fk_prescription_customer. Cost: tiny (600 rows today, grows with time).
CREATE INDEX idx_prescription_customer ON prescription (customer_id);
-- @end

-- @id: idx_audit_batch
-- @title: inventory_audit_log (batch_id, changed_at)
-- @checkpoint: 13
-- @category: index
-- @explain: Serves "history of this batch" (trigger demos, investigations) ordered by time. The audit log grows with every stock change, so without it the lookup becomes a full scan over time. Cost: one entry per audit row — paid on every stock change.
CREATE INDEX idx_audit_batch ON inventory_audit_log (batch_id, changed_at);
-- @end

-- Refresh planner statistics so EXPLAIN sees the real row counts.
ANALYZE;
