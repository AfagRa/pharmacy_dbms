-- =============================================================================
-- 05_queries_explain.sql — everything we DEMONSTRATE:
--   checkpoint 6  integrity checks on the sample data (must return 0 rows)
--   checkpoint 7  SQL queries (basic → advanced)
--   checkpoint 8–11 demos that use the views / functions / procedures / triggers
--   checkpoint 14 EXPLAIN (ANALYZE, BUFFERS) benchmarks
--
-- HOW TO RUN IN psql:   psql -d pharmacy_db -f sql/05_queries_explain.sql
--   * Parameters are psql variables (:branch_id, :'search_text'), defaults below.
--   * "\gset" stores the columns of a one-row result into psql variables, which
--     later steps use (e.g. a batch picked in step 1 is used in step 2).
--   * Time windows on sales ("last N days") are counted back from the latest
--     sale in the data, (SELECT max(sale_time) FROM sale), not from now(), so
--     the results do not drift between the day the data was built and the day
--     the query is run. Expiry checks still use CURRENT_DATE ("expired today").
--   * Demos that CHANGE data are wrapped in BEGIN ... ROLLBACK, so running this
--     file never leaves changes behind. "Fail" demos raise an ERROR on purpose;
--     the following ROLLBACK closes the aborted transaction and psql continues.
--
-- HOW THE WEB APP USES IT: the backend reads the @id ... @end blocks, turns
-- :name / :'name' into psycopg parameters %(name)s, emulates \gset, and runs
-- data-changing blocks inside a transaction that is rolled back by default.
-- Lines between blocks (the BEGIN / ROLLBACK, \set) are for psql only.
-- =============================================================================

SET search_path = pharmacy, public;
SET timezone = 'Asia/Baku';

\set branch_id 1
\set days 30
\set report_days 7
\set category_id 1
\set min_price 5
\set max_price 30
\set search_text 'Pan'
\set ingredient_name 'Paracetamol'
\set ingredient_id ''
\set medication_id 3
\set requested_qty 300
\set min_ingredients 2
\set min_revenue 20000
\set min_monthly_revenue 18000
\set sale_id 100
\set customer_id 40
\set limit 20

-- =============================================================================
-- CHECKPOINT 6 — SAMPLE DATA INTEGRITY (each query must return 0 rows)
-- =============================================================================

-- @id: i01_cross_branch_sale_lines
-- @title: Sale lines taking stock from another branch's batch
-- @checkpoint: 6
-- @category: integrity
-- @explain: Rule 2: a line may only use a batch stored at the sale's branch. Joins line → sale and line → batch and compares the two branch_ids. Expected: 0 rows.
SELECT si.sale_item_id, s.sale_id, s.branch_id AS sale_branch, b.branch_id AS batch_branch
FROM sale_item si
JOIN sale s            ON s.sale_id  = si.sale_id
JOIN inventory_batch b ON b.batch_id = si.batch_id
WHERE b.branch_id <> s.branch_id;
-- @end

-- @id: i02_cross_branch_shelves
-- @title: Batches stored on a shelf of another branch
-- @checkpoint: 6
-- @category: integrity
-- @explain: Rule 6. Already impossible thanks to the composite FK (shelf_id, branch_id) → shelf; this query proves it. Expected: 0 rows.
SELECT b.batch_id, b.branch_id, s.shelf_id, s.branch_id AS shelf_branch
FROM inventory_batch b
JOIN shelf s ON s.shelf_id = b.shelf_id
WHERE s.branch_id <> b.branch_id;
-- @end

-- @id: i03_negative_or_unreconciled_stock
-- @title: Negative stock or stock that does not reconcile
-- @checkpoint: 6
-- @category: integrity
-- @explain: Rule 1: on_hand must be ≥ 0 and equal received − sold − transferred out. Correlated subqueries compute sold and transferred per batch. Expected: 0 rows.
SELECT b.batch_id, b.quantity_received, b.quantity_on_hand
FROM inventory_batch b
WHERE b.quantity_on_hand < 0
   OR b.quantity_on_hand <> b.quantity_received
        - COALESCE((SELECT sum(si.quantity) FROM sale_item si WHERE si.batch_id = b.batch_id), 0)
        - COALESCE((SELECT sum(t.quantity) FROM stock_transfer t WHERE t.source_batch_id = b.batch_id), 0);
-- @end

-- @id: i04_sold_expired
-- @title: Lines sold from a batch that was expired or not yet received
-- @checkpoint: 6
-- @category: integrity
-- @explain: Rule 2: the batch must be usable on the sale date (received_date ≤ sale date ≤ expiry_date). Expected: 0 rows.
SELECT si.sale_item_id, s.sale_time::date AS sale_date, b.received_date, b.expiry_date
FROM sale_item si
JOIN sale s            ON s.sale_id  = si.sale_id
JOIN inventory_batch b ON b.batch_id = si.batch_id
WHERE b.expiry_date < s.sale_time::date
   OR b.received_date > s.sale_time::date;
-- @end

-- @id: i05_rx_without_valid_prescription
-- @title: Prescription-only medication sold without a valid prescription
-- @checkpoint: 6
-- @category: integrity
-- @explain: Rule 4. LEFT JOINs to the prescription so a missing link shows up as NULL; then any mismatch (medication, customer, cancelled, outside validity) is flagged. Expected: 0 rows.
SELECT si.sale_item_id, m.brand_name, si.prescription_item_id
FROM sale_item si
JOIN sale s            ON s.sale_id  = si.sale_id
JOIN inventory_batch b ON b.batch_id = si.batch_id
JOIN medication m      ON m.medication_id = b.medication_id
LEFT JOIN prescription_item pi ON pi.prescription_item_id = si.prescription_item_id
LEFT JOIN prescription p       ON p.prescription_id = pi.prescription_id
WHERE m.requires_prescription
  AND (pi.prescription_item_id IS NULL
       OR pi.medication_id <> b.medication_id
       OR p.customer_id IS DISTINCT FROM s.customer_id
       OR p.is_cancelled
       OR s.sale_time::date NOT BETWEEN p.issue_date AND p.valid_until);
-- @end

-- @id: i06_over_dispensed
-- @title: Prescription items dispensed more than prescribed
-- @checkpoint: 6
-- @category: integrity
-- @explain: Rule 4: Σ dispensed ≤ quantity_prescribed. GROUP BY item, HAVING compares the sum. Expected: 0 rows.
SELECT pi.prescription_item_id, pi.quantity_prescribed, sum(si.quantity) AS dispensed
FROM prescription_item pi
JOIN sale_item si ON si.prescription_item_id = pi.prescription_item_id
GROUP BY pi.prescription_item_id, pi.quantity_prescribed
HAVING sum(si.quantity) > pi.quantity_prescribed;
-- @end

-- @id: i07_rx_on_otc_front
-- @title: Prescription-only medication on an OTC_FRONT shelf
-- @checkpoint: 6
-- @category: integrity
-- @explain: Rule 6 (enforced live by trg_batch_shelf_zone). Expected: 0 rows.
SELECT b.batch_id, m.brand_name, s.shelf_code, s.zone
FROM inventory_batch b
JOIN medication m ON m.medication_id = b.medication_id
JOIN shelf s      ON s.shelf_id      = b.shelf_id
WHERE m.requires_prescription AND s.zone = 'OTC_FRONT';
-- @end

-- @id: i08_foreign_branch_seller
-- @title: Non-admin employees selling at a branch they don't work at
-- @checkpoint: 6
-- @category: integrity
-- @explain: Rule 3 (enforced live by trg_sale_validate_employee). Admins are allowed everywhere, so they are excluded. Expected: 0 rows.
SELECT s.sale_id, s.branch_id, e.person_id, e.job_title, e.branch_id AS employee_branch
FROM sale s
JOIN employee e ON e.person_id = s.employee_id
WHERE e.job_title <> 'ADMIN' AND e.branch_id <> s.branch_id;
-- @end

-- @id: i09_discount_over_price
-- @title: Discounts larger than the price
-- @checkpoint: 6
-- @category: integrity
-- @explain: Rule 5 (also a CHECK constraint, so this must be empty). Expected: 0 rows.
SELECT sale_item_id, unit_price, discount_amount
FROM sale_item
WHERE discount_amount > unit_price OR discount_amount < 0;
-- @end

-- @id: i10_manager_of_other_branch
-- @title: Branch managers who don't work at their branch
-- @checkpoint: 6
-- @category: integrity
-- @explain: Rule 9 (guaranteed by the composite FK fk_branch_manager). Expected: 0 rows.
SELECT br.branch_id, br.manager_id, e.branch_id AS employee_branch
FROM branch br
JOIN employee e ON e.person_id = br.manager_id
WHERE e.branch_id IS DISTINCT FROM br.branch_id;
-- @end


-- @id: i11_lot_dates_differ
-- @title: The same lot stored with different dates in two branches
-- @checkpoint: 6
-- @category: integrity
-- @explain: Controlled redundancy check: copies of one manufacturer lot (same medication_id + batch_number, different branches) must carry identical manufacture and expiry dates (guarded live by trg_batch_lot_consistency). Self-join; b1.batch_id < b2.batch_id lists each pair once. Expected: 0 rows.
SELECT b1.medication_id, b1.batch_number, b1.branch_id, b1.expiry_date, b2.branch_id AS other_branch, b2.expiry_date AS other_expiry
FROM inventory_batch b1
JOIN inventory_batch b2 ON b2.medication_id = b1.medication_id
                       AND b2.batch_number  = b1.batch_number
                       AND b2.batch_id      > b1.batch_id
WHERE b1.manufacture_date <> b2.manufacture_date OR b1.expiry_date <> b2.expiry_date;
-- @end


-- =============================================================================
-- CHECKPOINT 7 — SQL QUERIES
-- =============================================================================

-- ---------- Basic ----------

-- @id: q01_basic_catalog
-- @title: Medication catalog (basic SELECT)
-- @checkpoint: 7
-- @category: basic
-- @params: limit=20
-- @explain: The simplest form: choose columns from one table, rename one with AS, limit the output.
SELECT medication_id, brand_name, generic_name, dosage_form, pack_size,
       unit_price AS price_azn
FROM medication
LIMIT :limit;
-- @end

-- @id: q02_basic_branches
-- @title: Branches and their phone numbers (basic SELECT with expression)
-- @checkpoint: 7
-- @category: basic
-- @explain: Basic SELECT with a computed column: age of each branch in years from opened_on. age() returns an interval; extract(year ...) takes the years part.
SELECT branch_code, name, city, phone, opened_on,
       extract(year FROM age(CURRENT_DATE, opened_on))::int AS years_open
FROM branch;
-- @end

-- ---------- Filtering & sorting ----------

-- @id: q03_filter_category_price
-- @title: Medications in a category within a price range, most expensive first
-- @checkpoint: 7
-- @category: filter_sort
-- @params: category_id=1, min_price=5, max_price=30
-- @explain: WHERE combines an equality filter with BETWEEN (inclusive on both ends); ORDER BY sorts by price descending, then by name to make ties deterministic.
SELECT brand_name, dosage_form, pack_size, requires_prescription, unit_price
FROM medication
WHERE category_id = :category_id
  AND unit_price BETWEEN :min_price AND :max_price
ORDER BY unit_price DESC, brand_name;
-- @end

-- @id: q04_filter_recent_card_sales
-- @title: Latest card payments at a branch in the last N days
-- @checkpoint: 7
-- @category: filter_sort
-- @params: branch_id=1, days=30, limit=20
-- @explain: Filters on branch, payment method and a time window (the last N days of the data set, counted back from the latest sale), newest first. The (branch_id, sale_time) index serves exactly this shape.
SELECT sale_id, sale_time, employee_id, customer_id, payment_method
FROM sale
WHERE branch_id = :branch_id
  AND payment_method = 'CARD'
  AND sale_time >= (SELECT max(sale_time) FROM sale) - :days * INTERVAL '1 day'
ORDER BY sale_time DESC
LIMIT :limit;
-- @end

-- ---------- Multi-table ----------

-- @id: q05_multi_receipt
-- @title: Full receipt of one sale (6 tables)
-- @checkpoint: 7
-- @category: multi_table
-- @params: sale_id=100
-- @explain: Reconstructs a printed receipt: sale header → branch, seller (employee → person), customer (person, optional), each line → batch → medication. The net amount per line is computed, not stored.
SELECT s.sale_id, s.sale_time, br.name AS branch,
       ep.first_name || ' ' || ep.last_name AS sold_by,
       COALESCE(cp.first_name || ' ' || cp.last_name, 'walk-in') AS customer,
       m.brand_name, b.batch_number, si.quantity, si.unit_price, si.discount_amount,
       si.quantity * (si.unit_price - si.discount_amount) AS line_total
FROM sale s
JOIN branch br         ON br.branch_id   = s.branch_id
JOIN person ep         ON ep.person_id   = s.employee_id
LEFT JOIN person cp    ON cp.person_id   = s.customer_id
JOIN sale_item si      ON si.sale_id     = s.sale_id
JOIN inventory_batch b ON b.batch_id     = si.batch_id
JOIN medication m      ON m.medication_id = b.medication_id
WHERE s.sale_id = :sale_id
ORDER BY si.sale_item_id;
-- @end

-- @id: q06_multi_batch_origin
-- @title: Batches at a branch with supplier, manufacturer and shelf
-- @checkpoint: 7
-- @category: multi_table
-- @params: branch_id=1, limit=20
-- @explain: Five-table join answering "who made it, who delivered it, where is it". Only batches with stock, soonest expiry first.
SELECT m.brand_name, mf.name AS manufacturer, sp.name AS supplier,
       b.batch_number, b.expiry_date, b.quantity_on_hand, sh.shelf_code, sh.zone
FROM inventory_batch b
JOIN medication m    ON m.medication_id    = b.medication_id
JOIN manufacturer mf ON mf.manufacturer_id = m.manufacturer_id
JOIN supplier sp     ON sp.supplier_id     = b.supplier_id
JOIN shelf sh        ON sh.shelf_id        = b.shelf_id
WHERE b.branch_id = :branch_id AND b.quantity_on_hand > 0
ORDER BY b.expiry_date
LIMIT :limit;
-- @end

-- ---------- Joins (INNER / LEFT) ----------

-- @id: q07_left_never_sold_at_branch
-- @title: Medications not sold at this branch in the last N days (LEFT JOIN … IS NULL)
-- @checkpoint: 7
-- @category: join
-- @params: branch_id=1, days=30
-- @explain: Anti-join pattern: LEFT JOIN every medication to the set of medications sold at the branch in the window; where no match exists the right side is NULL, so "IS NULL" keeps exactly the slow movers. (Over the full 18 months every product has sold at least once, so the window makes the question useful.)
SELECT m.medication_id, m.brand_name, m.dosage_form, m.requires_prescription
FROM medication m
LEFT JOIN (
    SELECT DISTINCT b.medication_id
    FROM sale_item si
    JOIN sale s            ON s.sale_id  = si.sale_id
    JOIN inventory_batch b ON b.batch_id = si.batch_id
    WHERE b.branch_id = :branch_id
      AND s.sale_time >= (SELECT max(sale_time) FROM sale) - :days * INTERVAL '1 day'
) sold ON sold.medication_id = m.medication_id
WHERE sold.medication_id IS NULL
ORDER BY m.brand_name;
-- @end

-- @id: q08_join_where_is_medication
-- @title: Where is it? Shelf, zone and nearest expiry at this branch
-- @checkpoint: 7
-- @category: join
-- @params: branch_id=1, search_text=Pan
-- @explain: INNER JOINs keep only batches that exist at the branch and have stock. Case-insensitive prefix match on the brand (lower(...) LIKE 'pan%'). Grouping by shelf gives one row per place the product sits, with the nearest expiry there.
SELECT m.brand_name, m.dosage_form, sh.shelf_code, sh.zone,
       sum(b.quantity_on_hand) AS packs, min(b.expiry_date) AS nearest_expiry
FROM medication m
JOIN inventory_batch b ON b.medication_id = m.medication_id
JOIN shelf sh          ON sh.shelf_id     = b.shelf_id
WHERE b.branch_id = :branch_id
  AND b.quantity_on_hand > 0
  AND b.expiry_date >= CURRENT_DATE
  AND lower(m.brand_name) LIKE lower(:'search_text') || '%'
GROUP BY m.brand_name, m.dosage_form, sh.shelf_code, sh.zone
ORDER BY m.brand_name, nearest_expiry;
-- @end

-- @id: q09_left_staff_activity
-- @title: All staff of a branch with their number of sales (LEFT JOIN keeps zeros)
-- @checkpoint: 7
-- @category: join
-- @params: branch_id=1
-- @explain: LEFT JOIN from employee to sale keeps technicians (who never sell) with 0 — an INNER JOIN would silently drop them. count(s.sale_id) counts only non-NULL matches.
SELECT p.first_name || ' ' || p.last_name AS employee, e.job_title, e.is_active,
       count(s.sale_id) AS sales_count
FROM employee e
JOIN person p      ON p.person_id = e.person_id
LEFT JOIN sale s   ON s.employee_id = e.person_id AND s.branch_id = e.branch_id
WHERE e.branch_id = :branch_id
GROUP BY p.first_name, p.last_name, e.job_title, e.is_active
ORDER BY sales_count DESC;
-- @end

-- ---------- Aggregates ----------

-- @id: q10_agg_branch_kpis
-- @title: KPIs per branch: receipts, revenue, average basket
-- @checkpoint: 7
-- @category: aggregate
-- @explain: count(DISTINCT sale_id) counts receipts (a receipt has many lines); sum of derived line totals gives revenue; dividing gives the average basket. round(…, 2) for money.
SELECT br.name AS branch,
       count(DISTINCT s.sale_id)                                         AS receipts,
       sum(si.quantity)                                                  AS packs_sold,
       round(sum(si.quantity * (si.unit_price - si.discount_amount)), 2) AS revenue_azn,
       round(sum(si.quantity * (si.unit_price - si.discount_amount))
             / count(DISTINCT s.sale_id), 2)                             AS avg_basket_azn
FROM branch br
JOIN sale s       ON s.branch_id = br.branch_id
JOIN sale_item si ON si.sale_id  = s.sale_id
GROUP BY br.name
ORDER BY revenue_azn DESC;
-- @end

-- @id: q11_agg_inventory_value
-- @title: Inventory value and expiry range per branch
-- @checkpoint: 7
-- @category: aggregate
-- @explain: Aggregates over batches with stock: count, sum of packs, value at cost (Σ qty × unit_cost), earliest/latest expiry. FILTER counts expired batches separately inside the same pass.
SELECT br.name AS branch,
       count(*)                                         AS batches_in_stock,
       sum(b.quantity_on_hand)                          AS packs,
       round(sum(b.quantity_on_hand * b.unit_cost), 2)  AS value_at_cost_azn,
       min(b.expiry_date)                               AS earliest_expiry,
       max(b.expiry_date)                               AS latest_expiry,
       count(*) FILTER (WHERE b.expiry_date < CURRENT_DATE) AS expired_batches
FROM inventory_batch b
JOIN branch br ON br.branch_id = b.branch_id
WHERE b.quantity_on_hand > 0
GROUP BY br.name
ORDER BY br.name;
-- @end

-- ---------- GROUP BY + HAVING ----------

-- @id: q12_having_combination_products
-- @title: Combination products (≥ N active ingredients)
-- @checkpoint: 7
-- @category: group_by_having
-- @params: min_ingredients=2
-- @explain: GROUP BY medication counts its ingredients; HAVING filters groups AFTER aggregation (WHERE cannot use count(*) because it runs before grouping).
SELECT m.brand_name, m.dosage_form, count(*) AS ingredient_count,
       string_agg(ai.name, ' + ' ORDER BY ai.name) AS ingredients
FROM medication m
JOIN medication_ingredient mi ON mi.medication_id = m.medication_id
JOIN active_ingredient ai     ON ai.ingredient_id = mi.ingredient_id
GROUP BY m.medication_id, m.brand_name, m.dosage_form
HAVING count(*) >= :min_ingredients
ORDER BY ingredient_count DESC, m.brand_name;
-- @end

-- @id: q13_having_category_revenue
-- @title: Categories above a revenue threshold at a branch (last 12 months)
-- @checkpoint: 7
-- @category: group_by_having
-- @params: branch_id=1, min_revenue=20000
-- @explain: WHERE first restricts rows to one branch and 12 months; GROUP BY category; HAVING keeps categories whose aggregated revenue exceeds the threshold.
SELECT c.name AS category,
       round(sum(si.quantity * (si.unit_price - si.discount_amount)), 2) AS revenue_azn,
       sum(si.quantity) AS packs
FROM sale s
JOIN sale_item si      ON si.sale_id       = s.sale_id
JOIN inventory_batch b ON b.batch_id       = si.batch_id
JOIN medication m      ON m.medication_id  = b.medication_id
JOIN category c        ON c.category_id    = m.category_id
WHERE s.branch_id = :branch_id
  AND s.sale_time >= (SELECT max(sale_time) FROM sale) - INTERVAL '12 months'
GROUP BY c.name
HAVING sum(si.quantity * (si.unit_price - si.discount_amount)) > :min_revenue
ORDER BY revenue_azn DESC;
-- @end

-- @id: q14_having_branch_monthly_revenue
-- @title: Months in which a branch's revenue exceeded a threshold
-- @checkpoint: 7
-- @category: group_by_having
-- @params: branch_id=1, min_monthly_revenue=18000
-- @explain: Groups sales of one branch by calendar month (date_trunc), and HAVING keeps only the strong months.
SELECT date_trunc('month', s.sale_time)::date AS month,
       count(DISTINCT s.sale_id) AS receipts,
       round(sum(si.quantity * (si.unit_price - si.discount_amount)), 2) AS revenue_azn
FROM sale s
JOIN sale_item si ON si.sale_id = s.sale_id
WHERE s.branch_id = :branch_id
GROUP BY date_trunc('month', s.sale_time)
HAVING sum(si.quantity * (si.unit_price - si.discount_amount)) > :min_monthly_revenue
ORDER BY month;
-- @end

-- ---------- Nested / correlated subqueries ----------

-- @id: q15_exists_ingredient
-- @title: All medications containing an ingredient (EXISTS)
-- @checkpoint: 7
-- @category: subquery
-- @params: ingredient_name=Paracetamol
-- @explain: Correlated EXISTS: for each medication, the inner query looks for a composition row with that ingredient. EXISTS stops at the first match and never duplicates a medication (unlike a JOIN). The composition string comes from v_medication_composition.
SELECT m.brand_name, m.dosage_form, m.requires_prescription, vc.composition
FROM medication m
JOIN v_medication_composition vc ON vc.medication_id = m.medication_id
WHERE EXISTS (
    SELECT 1
    FROM medication_ingredient mi
    JOIN active_ingredient ai ON ai.ingredient_id = mi.ingredient_id
    WHERE mi.medication_id = m.medication_id          -- correlation with the outer row
      AND ai.name = :'ingredient_name'
)
ORDER BY m.brand_name;
-- @end

-- @id: q16_customers_above_branch_avg
-- @title: Customers who spend more than the average customer of their home branch
-- @checkpoint: 7
-- @category: subquery
-- @params: branch_id=1, limit=20
-- @explain: The CTE computes total spend per customer. The correlated subquery in WHERE recomputes the average for the SAME home branch as the outer row (c2.home_branch_id = c1.home_branch_id).
WITH spend AS (
    SELECT c.person_id, c.home_branch_id,
           sum(si.quantity * (si.unit_price - si.discount_amount)) AS total
    FROM customer c
    JOIN sale s       ON s.customer_id = c.person_id
    JOIN sale_item si ON si.sale_id    = s.sale_id
    GROUP BY c.person_id, c.home_branch_id
)
SELECT p.first_name || ' ' || p.last_name AS customer, c1.home_branch_id,
       round(c1.total, 2) AS total_spent,
       round((SELECT avg(c2.total) FROM spend c2
              WHERE c2.home_branch_id = c1.home_branch_id), 2) AS branch_avg
FROM spend c1
JOIN person p ON p.person_id = c1.person_id
WHERE c1.home_branch_id = :branch_id
  AND c1.total > (SELECT avg(c2.total) FROM spend c2
                  WHERE c2.home_branch_id = c1.home_branch_id)
ORDER BY c1.total DESC
LIMIT :limit;
-- @end

-- @id: q17_in_subquery_prescribers
-- @title: Prescribers who prescribed antibiotics (IN subquery)
-- @checkpoint: 7
-- @category: subquery
-- @explain: Nested (non-correlated) subquery: the inner query runs once and returns the set of prescriber ids; IN keeps prescribers in that set.
SELECT pr.full_name, pr.specialty, pr.clinic_name
FROM prescriber pr
WHERE pr.prescriber_id IN (
    SELECT p.prescriber_id
    FROM prescription p
    JOIN prescription_item pi ON pi.prescription_id = p.prescription_id
    JOIN medication m         ON m.medication_id    = pi.medication_id
    JOIN category c           ON c.category_id      = m.category_id
    WHERE c.name = 'Antibiotics'
)
ORDER BY pr.full_name;
-- @end

-- ---------- Advanced ----------

-- @id: q18_window_top3_per_branch
-- @title: Top-3 medications per branch by packs sold (RANK window)
-- @checkpoint: 7
-- @category: advanced
-- @params: days=90
-- @explain: Aggregate first (packs per branch × medication), then RANK() OVER (PARTITION BY branch ORDER BY packs DESC) numbers the products inside each branch. A window function cannot be used in WHERE, so we filter rank ≤ 3 in the outer query. RANK gives ties the same number.
WITH sold AS (
    SELECT s.branch_id, b.medication_id, sum(si.quantity) AS packs
    FROM sale s
    JOIN sale_item si      ON si.sale_id = s.sale_id
    JOIN inventory_batch b ON b.batch_id = si.batch_id
    WHERE s.sale_time >= (SELECT max(sale_time) FROM sale) - :days * INTERVAL '1 day'
    GROUP BY s.branch_id, b.medication_id
), ranked AS (
    SELECT sold.*, RANK() OVER (PARTITION BY branch_id ORDER BY packs DESC) AS rnk
    FROM sold
)
SELECT br.name AS branch, r.rnk, m.brand_name, m.dosage_form, r.packs
FROM ranked r
JOIN branch br    ON br.branch_id    = r.branch_id
JOIN medication m ON m.medication_id = r.medication_id
WHERE r.rnk <= 3
ORDER BY br.name, r.rnk;
-- @end

-- @id: q19_cte_fefo_picking
-- @title: FEFO picking list — which batches to take for an order
-- @checkpoint: 7
-- @category: advanced
-- @params: branch_id=1, medication_id=3, requested_qty=300
-- @explain: First-Expiry-First-Out. The CTE orders usable batches by expiry and computes a running total (SUM OVER). A batch is needed while the stock BEFORE it (cumulative − own qty) is still below the request; take = min(own qty, what is still missing).
WITH usable AS (
    SELECT b.batch_id, b.batch_number, b.expiry_date, sh.shelf_code, b.quantity_on_hand,
           sum(b.quantity_on_hand) OVER (ORDER BY b.expiry_date, b.batch_id) AS cumulative
    FROM inventory_batch b
    JOIN shelf sh ON sh.shelf_id = b.shelf_id
    WHERE b.branch_id = :branch_id
      AND b.medication_id = :medication_id
      AND b.quantity_on_hand > 0
      AND b.expiry_date >= CURRENT_DATE
)
SELECT batch_id, batch_number, expiry_date, shelf_code, quantity_on_hand,
       LEAST(quantity_on_hand, :requested_qty - (cumulative - quantity_on_hand)) AS take_qty
FROM usable
WHERE cumulative - quantity_on_hand < :requested_qty
ORDER BY expiry_date, batch_id;
-- @end

-- @id: q20_filter_discounted_revenue
-- @title: Discounted vs full-price revenue per branch (FILTER clause)
-- @checkpoint: 7
-- @category: advanced
-- @explain: aggregate FILTER (WHERE …) computes several conditional sums in ONE pass over the data — cleaner than SUM(CASE WHEN … END).
SELECT br.name AS branch,
       round(sum(si.quantity * (si.unit_price - si.discount_amount))
             FILTER (WHERE si.discount_amount > 0), 2)  AS discounted_revenue,
       round(sum(si.quantity * si.unit_price)
             FILTER (WHERE si.discount_amount = 0), 2)  AS full_price_revenue,
       count(*) FILTER (WHERE si.discount_amount > 0)   AS discounted_lines,
       count(*)                                         AS all_lines
FROM sale s
JOIN sale_item si ON si.sale_id = s.sale_id
JOIN branch br    ON br.branch_id = s.branch_id
GROUP BY br.name
ORDER BY br.name;
-- @end

-- @id: q21_running_revenue
-- @title: Daily revenue with running total and 7-day moving average
-- @checkpoint: 7
-- @category: advanced
-- @params: branch_id=1, days=30
-- @explain: Window frames: SUM(...) OVER (ORDER BY day) is cumulative from the first day; AVG(...) OVER (ORDER BY day ROWS BETWEEN 6 PRECEDING AND CURRENT ROW) averages the current and 6 previous days.
WITH daily AS (
    SELECT s.sale_time::date AS day,
           sum(si.quantity * (si.unit_price - si.discount_amount)) AS revenue
    FROM sale s
    JOIN sale_item si ON si.sale_id = s.sale_id
    WHERE s.branch_id = :branch_id
      AND s.sale_time >= (SELECT max(sale_time) FROM sale)::date - :days
    GROUP BY s.sale_time::date
)
SELECT day,
       round(revenue, 2)                                             AS revenue,
       round(sum(revenue) OVER (ORDER BY day), 2)                    AS running_total,
       round(avg(revenue) OVER (ORDER BY day
                                ROWS BETWEEN 6 PRECEDING AND CURRENT ROW), 2) AS moving_avg_7d
FROM daily
ORDER BY day;
-- @end

-- @id: q22_discount_impact_monthly
-- @title: Discount impact per branch and month
-- @checkpoint: 7
-- @category: advanced
-- @params: branch_id=1
-- @explain: For each month: gross (list price) revenue, money given away as discount, net revenue and the discount share in %. NULLIF avoids division by zero. LAG() compares each month's discount with the previous month.
WITH m AS (
    SELECT date_trunc('month', s.sale_time)::date AS month,
           sum(si.quantity * si.unit_price)       AS gross,
           sum(si.quantity * si.discount_amount)  AS discount
    FROM sale s
    JOIN sale_item si ON si.sale_id = s.sale_id
    WHERE s.branch_id = :branch_id
    GROUP BY 1
)
SELECT month,
       round(gross, 2)                                  AS gross_azn,
       round(discount, 2)                               AS discount_azn,
       round(gross - discount, 2)                       AS net_azn,
       round(100 * discount / NULLIF(gross, 0), 2)      AS discount_pct,
       round(discount - LAG(discount) OVER (ORDER BY month), 2) AS change_vs_prev_month
FROM m
ORDER BY month;
-- @end


-- =============================================================================
-- CHECKPOINT 8 — VIEW DEMOS
-- =============================================================================

-- @id: d_v_branch_inventory
-- @title: Stock overview of the selected branch
-- @checkpoint: 8
-- @category: view_demo
-- @uses: v_branch_inventory
-- @params: branch_id=1, limit=20
-- @explain: A view is queried like a table. The complex join + aggregation lives once in the view definition.
SELECT brand_name, dosage_form, category, usable_qty, expired_qty, nearest_expiry, shelves
FROM v_branch_inventory
WHERE branch_id = :branch_id
ORDER BY category, brand_name
LIMIT :limit;
-- @end

-- @id: d_v_expiring_soon
-- @title: What expires in the next 90 days at this branch
-- @checkpoint: 8
-- @category: view_demo
-- @uses: v_expiring_soon
-- @params: branch_id=1
-- @explain: Sorted by days left; value_at_cost shows how much money is at risk.
SELECT brand_name, batch_number, expiry_date, days_left, quantity_on_hand, shelf_code, value_at_cost
FROM v_expiring_soon
WHERE branch_id = :branch_id
ORDER BY days_left, brand_name;
-- @end

-- @id: d_v_sale_line_totals
-- @title: Derived prices of the lines of one sale
-- @checkpoint: 8
-- @category: view_demo
-- @uses: v_sale_line_totals
-- @params: sale_id=100
-- @explain: net_unit_price and line_total are computed on the fly from the stored snapshot price and discount.
SELECT sale_item_id, medication_id, quantity, unit_price, discount_amount,
       net_unit_price, gross_amount, discount_total, line_total
FROM v_sale_line_totals
WHERE sale_id = :sale_id;
-- @end

-- @id: d_v_sale_totals
-- @title: Biggest receipts of the last N days at this branch
-- @checkpoint: 8
-- @category: view_demo
-- @uses: v_sale_totals
-- @params: branch_id=1, days=30, limit=20
-- @explain: The receipt total is derived, so it can never disagree with its lines.
SELECT sale_id, sale_time, payment_method, line_count, units, gross_amount, discount_total, total_amount
FROM v_sale_totals
WHERE branch_id = :branch_id AND sale_time >= (SELECT max(sale_time) FROM sale) - :days * INTERVAL '1 day'
ORDER BY total_amount DESC
LIMIT :limit;
-- @end

-- @id: d_v_prescription_status
-- @title: Prescription status distribution and open prescriptions
-- @checkpoint: 8
-- @category: view_demo
-- @uses: v_prescription_status
-- @explain: Counts per derived status. No status column exists anywhere — the view derives it from dates, the cancelled flag and dispensed quantities.
SELECT status, count(*) AS prescriptions,
       sum(total_prescribed) AS packs_prescribed, sum(total_dispensed) AS packs_dispensed
FROM v_prescription_status
GROUP BY status
ORDER BY prescriptions DESC;
-- @end

-- @id: d_v_low_stock
-- @title: Low-stock products at this branch
-- @checkpoint: 8
-- @category: view_demo
-- @uses: v_low_stock
-- @params: branch_id=1
-- @explain: Products whose usable stock is below the threshold of 20 packs — the reorder list.
SELECT brand_name, dosage_form, category, usable_qty, threshold, nearest_expiry
FROM v_low_stock
WHERE branch_id = :branch_id
ORDER BY usable_qty, brand_name;
-- @end

-- @id: d_v_medication_composition
-- @title: Combination products with readable composition
-- @checkpoint: 8
-- @category: view_demo
-- @uses: v_medication_composition
-- @params: min_ingredients=2
-- @explain: The M:N table rendered as one human-readable string per product.
SELECT brand_name, dosage_form, ingredient_count, composition
FROM v_medication_composition
WHERE ingredient_count >= :min_ingredients
ORDER BY ingredient_count DESC, brand_name;
-- @end


-- =============================================================================
-- CHECKPOINT 9 — FUNCTION DEMOS
-- =============================================================================

-- @id: d_fn_branch_stock
-- @title: Usable stock of each analgesic at this branch
-- @checkpoint: 9
-- @category: function_demo
-- @uses: fn_branch_stock
-- @params: branch_id=1, category_id=1
-- @explain: A scalar function called once per row in the SELECT list.
SELECT medication_id, brand_name, dosage_form,
       fn_branch_stock(:branch_id, medication_id) AS usable_stock
FROM medication
WHERE category_id = :category_id
ORDER BY usable_stock DESC;
-- @end

-- @id: d_fn_sale_total
-- @title: Receipt totals via fn_sale_total (latest 10 sales of the branch)
-- @checkpoint: 9
-- @category: function_demo
-- @uses: fn_sale_total
-- @params: branch_id=1
-- @explain: The function returns exactly what v_sale_totals.total_amount shows — two interfaces, one formula.
SELECT sale_id, sale_time, payment_method, fn_sale_total(sale_id) AS total_azn
FROM sale
WHERE branch_id = :branch_id
ORDER BY sale_time DESC
LIMIT 10;
-- @end

-- @id: d_fn_expiring_batches
-- @title: Batches expiring within N days at this branch
-- @checkpoint: 9
-- @category: function_demo
-- @uses: fn_expiring_batches
-- @params: branch_id=1, days=30
-- @explain: A set-returning function is used in FROM, exactly like a table.
SELECT * FROM fn_expiring_batches(:branch_id, :days);
-- @end

-- @id: d_fn_remaining_prescription_qty
-- @title: Open prescription items and how much is left to dispense
-- @checkpoint: 9
-- @category: function_demo
-- @uses: fn_remaining_prescription_qty
-- @explain: Only prescriptions that are still ACTIVE or PARTIALLY_FILLED; the function returns prescribed − dispensed for each item.
SELECT ps.prescription_id, ps.status, ps.valid_until, pi.prescription_item_id, m.brand_name,
       pi.quantity_prescribed,
       fn_remaining_prescription_qty(pi.prescription_item_id) AS remaining
FROM v_prescription_status ps
JOIN prescription_item pi ON pi.prescription_id = ps.prescription_id
JOIN medication m         ON m.medication_id    = pi.medication_id
WHERE ps.status IN ('ACTIVE', 'PARTIALLY_FILLED')
ORDER BY ps.valid_until, pi.prescription_item_id;
-- @end

-- @id: d_fn_find_medications
-- @title: Medication Finder: products containing an ingredient, stock at branch
-- @checkpoint: 9
-- @category: function_demo
-- @uses: fn_find_medications
-- @params: branch_id=1, ingredient_name=Paracetamol
-- @explain: Category and search text are passed as NULL, so those filters are switched off; only the ingredient filter applies.
SELECT *
FROM fn_find_medications(:branch_id, NULL, (SELECT ingredient_id FROM active_ingredient
                                            WHERE name = :'ingredient_name'), NULL);
-- @end

-- @id: d_fn_find_medications_finder
-- @title: Medication Finder (all filters optional)
-- @checkpoint: 9
-- @category: function_demo
-- @uses: fn_find_medications
-- @params: branch_id=1, category_id=, ingredient_id=, search_text=
-- @explain: The query behind the Finder drawer. Empty inputs arrive as '' and NULLIF('', '') turns them into NULL, which switches that filter off inside the function.
SELECT *
FROM fn_find_medications(:branch_id,
                         NULLIF(:'category_id', '')::int,
                         NULLIF(:'ingredient_id', '')::int,
                         NULLIF(:'search_text', ''));
-- @end


-- =============================================================================
-- CHECKPOINT 10 — PROCEDURE DEMOS (all wrapped in BEGIN … ROLLBACK)
-- =============================================================================

BEGIN;
-- @id: d_sp_transfer_stock
-- @title: Transfer 5 packs to another branch
-- @checkpoint: 10
-- @category: procedure_demo
-- @uses: sp_transfer_stock
-- @mutates: true
-- @params: branch_id=1
-- @explain: Picks a well-stocked OTC batch at the source branch, CALLs the procedure, then shows both batches, the transfer record and the two audit rows (TRANSFER_OUT, TRANSFER_IN) written by the trigger.
-- @step: Pick a source batch, the source branch manager and a target branch (the first other branch)
SELECT b.batch_id AS source_batch_id, b.batch_number, m.brand_name, b.quantity_on_hand AS source_before,
       br.manager_id AS employee_id,
       (SELECT min(branch_id) FROM branch WHERE branch_id <> :branch_id) AS target_branch_id
FROM inventory_batch b
JOIN medication m ON m.medication_id = b.medication_id
JOIN branch br    ON br.branch_id    = b.branch_id
WHERE b.branch_id = :branch_id AND NOT m.requires_prescription
  AND b.expiry_date > CURRENT_DATE + 30 AND b.quantity_on_hand >= 20
ORDER BY b.quantity_on_hand DESC, b.batch_id
LIMIT 1 \gset
-- @step: CALL the procedure (dest shelf NULL = same zone chosen automatically)
CALL sp_transfer_stock(:source_batch_id, :target_branch_id, 5, :employee_id, NULL, NULL);
-- @step: After: source and destination batch (same batch_number)
SELECT b.batch_id, b.branch_id, b.batch_number, b.quantity_received, b.quantity_on_hand, sh.shelf_code, sh.zone
FROM inventory_batch b JOIN shelf sh ON sh.shelf_id = b.shelf_id
WHERE b.batch_number = :'batch_number'
ORDER BY b.branch_id;
-- @step: Transfer record and audit rows
SELECT a.audit_id, a.batch_id, a.reason, a.old_qty, a.new_qty, a.change_qty, a.changed_at
FROM inventory_audit_log a
JOIN inventory_batch b ON b.batch_id = a.batch_id
WHERE b.batch_number = :'batch_number'
ORDER BY a.audit_id;
-- @end
ROLLBACK;

BEGIN;
-- @id: d_sp_transfer_stock_fail
-- @title: Transfer more than is on hand (fails, PH003)
-- @checkpoint: 10
-- @category: procedure_demo
-- @uses: sp_transfer_stock
-- @mutates: true
-- @expect_error: PH003
-- @params: branch_id=1
-- @explain: The procedure validates before changing anything and raises a clear business error with its own SQLSTATE.
-- @step: Pick a batch, its stock and a target branch (the first other branch)
SELECT b.batch_id AS source_batch_id, b.quantity_on_hand, br.manager_id AS employee_id,
       (SELECT min(branch_id) FROM branch WHERE branch_id <> :branch_id) AS target_branch_id
FROM inventory_batch b JOIN branch br ON br.branch_id = b.branch_id
WHERE b.branch_id = :branch_id AND b.quantity_on_hand > 0 AND b.expiry_date > CURRENT_DATE
ORDER BY b.batch_id LIMIT 1 \gset
-- @step: Ask for one pack more than exists
CALL sp_transfer_stock(:source_batch_id, :target_branch_id, :quantity_on_hand + 1, :employee_id, NULL, NULL);
-- @end
ROLLBACK;

BEGIN;
-- @id: d_sp_receive_batch
-- @title: Receive a delivery of 100 packs
-- @checkpoint: 10
-- @category: procedure_demo
-- @uses: sp_receive_batch
-- @mutates: true
-- @params: branch_id=1
-- @explain: CALL returns the INOUT parameter (the new batch_id). The insert fires the zone trigger and writes one RECEIPT audit row.
-- @step: Pick a medication (OTC), an OTC_FRONT shelf and the branch manager
SELECT (SELECT medication_id FROM medication WHERE brand_name = 'Panadol' AND dosage_form = 'TABLET') AS med_id,
       (SELECT shelf_id FROM shelf WHERE branch_id = :branch_id AND zone = 'OTC_FRONT' ORDER BY shelf_code LIMIT 1) AS shelf_id,
       (SELECT manager_id FROM branch WHERE branch_id = :branch_id) AS employee_id \gset
-- @step: CALL sp_receive_batch
CALL sp_receive_batch(:branch_id, :med_id, 1, :shelf_id, 'DEMO-0001',
                      CURRENT_DATE - 30, CURRENT_DATE + 730, 100, 2.10, :employee_id, NULL);
-- @step: The new batch and its RECEIPT audit row
SELECT b.batch_id, b.batch_number, b.quantity_received, b.quantity_on_hand, b.expiry_date,
       a.reason, a.old_qty, a.new_qty
FROM inventory_batch b
JOIN inventory_audit_log a ON a.batch_id = b.batch_id
WHERE b.batch_number = 'DEMO-0001';
-- @end
ROLLBACK;

BEGIN;
-- @id: d_sp_receive_batch_fail
-- @title: Receive an Rx medication onto an OTC_FRONT shelf (fails, PH006)
-- @checkpoint: 10
-- @category: procedure_demo
-- @uses: sp_receive_batch
-- @mutates: true
-- @expect_error: PH006
-- @params: branch_id=1
-- @explain: The procedure itself does not check zones — the INSERT inside it fires trg_batch_shelf_zone, whose error aborts the procedure and the transaction.
-- @step: Pick an Rx medication and an OTC_FRONT shelf
SELECT (SELECT medication_id FROM medication WHERE brand_name = 'Augmentin' AND dosage_form = 'TABLET') AS med_id,
       (SELECT shelf_id FROM shelf WHERE branch_id = :branch_id AND zone = 'OTC_FRONT' ORDER BY shelf_code LIMIT 1) AS shelf_id,
       (SELECT manager_id FROM branch WHERE branch_id = :branch_id) AS employee_id \gset
-- @step: CALL sp_receive_batch (fails in the trigger)
CALL sp_receive_batch(:branch_id, :med_id, 1, :shelf_id, 'DEMO-0002',
                      CURRENT_DATE - 30, CURRENT_DATE + 730, 50, 9.00, :employee_id, NULL);
-- @end
ROLLBACK;

BEGIN;
-- @id: d_sp_write_off_expired
-- @title: Write off all expired stock at this branch
-- @checkpoint: 10
-- @category: procedure_demo
-- @uses: sp_write_off_expired
-- @mutates: true
-- @params: branch_id=1
-- @explain: Before → CALL → after. The INOUT parameters report how many batches/units were written off; each batch gets one WRITE_OFF audit row.
-- @step: Before: expired stock at the branch
SELECT count(*) AS expired_batches_with_stock, COALESCE(sum(quantity_on_hand), 0) AS units
FROM inventory_batch
WHERE branch_id = :branch_id AND expiry_date < CURRENT_DATE AND quantity_on_hand > 0;
-- @step: CALL the procedure
CALL sp_write_off_expired(:branch_id, NULL, NULL);
-- @step: After: nothing expired is left on the shelves
SELECT count(*) AS expired_batches_with_stock
FROM inventory_batch
WHERE branch_id = :branch_id AND expiry_date < CURRENT_DATE AND quantity_on_hand > 0;
-- @step: Audit rows written in this transaction
SELECT reason, count(*) AS rows, sum(change_qty) AS total_change
FROM inventory_audit_log
WHERE changed_at >= now() - INTERVAL '1 minute' AND reason = 'WRITE_OFF'
GROUP BY reason;
-- @end
ROLLBACK;


-- =============================================================================
-- CHECKPOINT 11 — TRIGGER DEMOS (all wrapped in BEGIN … ROLLBACK)
-- =============================================================================

BEGIN;
-- @id: d_trg_sale_employee_admin_ok
-- @title: An ADMIN records a sale at any branch (allowed)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_sale_validate_employee
-- @mutates: true
-- @params: branch_id=1
-- @explain: Admins have branch_id NULL; the trigger lets them sell everywhere.
-- @step: Insert a sale header recorded by an admin
INSERT INTO sale (branch_id, employee_id, payment_method)
VALUES (:branch_id, (SELECT min(person_id) FROM employee WHERE job_title = 'ADMIN'), 'CASH')
RETURNING sale_id, branch_id, employee_id, sale_time;
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_sale_employee_fail
-- @title: A cashier of another branch tries to record a sale (fails, PH005)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_sale_validate_employee
-- @mutates: true
-- @expect_error: PH005
-- @params: branch_id=1
-- @explain: The FK alone would accept this (the employee exists). The trigger enforces "same branch OR admin".
-- @step: Insert a sale with a cashier from a different branch
INSERT INTO sale (branch_id, employee_id, payment_method)
VALUES (:branch_id,
        (SELECT min(person_id) FROM employee WHERE job_title = 'CASHIER' AND branch_id <> :branch_id),
        'CASH');
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_sale_employee_inactive_fail
-- @title: An inactive (former) employee tries to record a sale (fails, PH005)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_sale_validate_employee
-- @mutates: true
-- @expect_error: PH005
-- @explain: The former cashier still exists (history references him) but is_active = false.
-- @step: Insert a sale with the inactive employee at his own branch
INSERT INTO sale (branch_id, employee_id, payment_method)
SELECT branch_id, person_id, 'CASH' FROM employee WHERE NOT is_active LIMIT 1;
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_sale_item_ok
-- @title: Selling 2 packs: stock goes down, audit row appears
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_sale_item_validate
-- @mutates: true
-- @params: branch_id=1
-- @explain: We insert only (sale_id, batch_id, quantity). The trigger validates, fills unit_price with today's list price (snapshot), decrements the batch, and trg_inventory_audit logs the change with reason SALE.
-- @step: Before: pick a well-stocked OTC batch at this branch
SELECT b.batch_id, m.brand_name, b.batch_number, b.quantity_on_hand AS stock_before, m.unit_price AS list_price
FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
WHERE b.branch_id = :branch_id AND NOT m.requires_prescription
  AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand >= 5
ORDER BY b.quantity_on_hand DESC, b.batch_id LIMIT 1 \gset
-- @step: Insert the sale header (a cashier of this branch)
INSERT INTO sale (branch_id, employee_id, payment_method)
VALUES (:branch_id, (SELECT min(person_id) FROM employee
                     WHERE branch_id = :branch_id AND job_title = 'CASHIER' AND is_active), 'CASH')
RETURNING sale_id \gset
-- @step: Insert the line (fires trg_sale_item_validate)
INSERT INTO sale_item (sale_id, batch_id, quantity)
VALUES (:sale_id, :batch_id, 2)
RETURNING sale_item_id, batch_id, quantity, unit_price, discount_amount;
-- @step: After: stock is 2 lower
SELECT batch_id, :stock_before AS stock_before, quantity_on_hand AS stock_after
FROM inventory_batch WHERE batch_id = :batch_id;
-- @step: The audit row written by trg_inventory_audit
SELECT audit_id, batch_id, reason, old_qty, new_qty, change_qty, db_user
FROM inventory_audit_log WHERE batch_id = :batch_id ORDER BY audit_id DESC LIMIT 1;
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_sale_item_expired_fail
-- @title: Selling from an expired batch (fails, PH002)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_sale_item_validate
-- @mutates: true
-- @expect_error: PH002
-- @params: branch_id=1
-- @explain: The batch still has stock on the shelf, but its expiry date is before today's sale date.
-- @step: Pick an expired batch that still has stock
SELECT b.batch_id, b.expiry_date, m.brand_name
FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
WHERE b.branch_id = :branch_id AND b.expiry_date < CURRENT_DATE AND b.quantity_on_hand > 0
  AND NOT m.requires_prescription
ORDER BY b.expiry_date LIMIT 1 \gset
-- @step: Sale header
INSERT INTO sale (branch_id, employee_id, payment_method)
VALUES (:branch_id, (SELECT manager_id FROM branch WHERE branch_id = :branch_id), 'CASH')
RETURNING sale_id \gset
-- @step: Insert the line (rejected)
INSERT INTO sale_item (sale_id, batch_id, quantity) VALUES (:sale_id, :batch_id, 1);
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_sale_item_stock_fail
-- @title: Selling more than is on hand (fails, PH003)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_sale_item_validate
-- @mutates: true
-- @expect_error: PH003
-- @params: branch_id=1
-- @explain: The trigger catches it with a readable message before the CHECK (quantity_on_hand ≥ 0) would.
-- @step: Pick a usable OTC batch
SELECT b.batch_id, b.quantity_on_hand
FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
WHERE b.branch_id = :branch_id AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand > 0
  AND NOT m.requires_prescription
ORDER BY b.batch_id LIMIT 1 \gset
-- @step: Sale header
INSERT INTO sale (branch_id, employee_id, payment_method)
VALUES (:branch_id, (SELECT manager_id FROM branch WHERE branch_id = :branch_id), 'CASH')
RETURNING sale_id \gset
-- @step: Ask for one more pack than exists
INSERT INTO sale_item (sale_id, batch_id, quantity) VALUES (:sale_id, :batch_id, :quantity_on_hand + 1);
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_sale_item_branch_fail
-- @title: Selling a batch that sits in another branch (fails, PH001)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_sale_item_validate
-- @mutates: true
-- @expect_error: PH001
-- @params: branch_id=1
-- @explain: Every batch belongs to one branch; a sale can only take stock from its own branch.
-- @step: Pick a usable batch from a DIFFERENT branch
SELECT b.batch_id, b.branch_id AS batch_branch
FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
WHERE b.branch_id <> :branch_id AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand > 0
  AND NOT m.requires_prescription
ORDER BY b.batch_id LIMIT 1 \gset
-- @step: Sale header at the selected branch
INSERT INTO sale (branch_id, employee_id, payment_method)
VALUES (:branch_id, (SELECT manager_id FROM branch WHERE branch_id = :branch_id), 'CASH')
RETURNING sale_id \gset
-- @step: Insert the line (rejected)
INSERT INTO sale_item (sale_id, batch_id, quantity) VALUES (:sale_id, :batch_id, 1);
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_sale_item_rx_fail
-- @title: Selling a prescription-only medication without a prescription (fails, PH004)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_sale_item_validate
-- @mutates: true
-- @expect_error: PH004
-- @params: branch_id=1
-- @explain: requires_prescription = true and no prescription_item_id → rejected (rule 4).
-- @step: Pick a usable Rx batch at this branch
SELECT b.batch_id, m.brand_name
FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
WHERE b.branch_id = :branch_id AND m.requires_prescription
  AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand > 0
ORDER BY b.batch_id LIMIT 1 \gset
-- @step: Sale header (walk-in customer)
INSERT INTO sale (branch_id, employee_id, payment_method)
VALUES (:branch_id, (SELECT manager_id FROM branch WHERE branch_id = :branch_id), 'CASH')
RETURNING sale_id \gset
-- @step: Insert the line without prescription (rejected)
INSERT INTO sale_item (sale_id, batch_id, quantity) VALUES (:sale_id, :batch_id, 1);
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_sale_item_rx_ok
-- @title: Dispensing against a valid prescription (allowed)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_sale_item_validate
-- @mutates: true
-- @explain: Picks an open prescription item that still has packs left and a usable batch at the customer's home branch, sells 1 pack to that customer, and shows the remaining quantity going down by one.
-- @step: Pick an open prescription item with a usable batch
SELECT pi.prescription_item_id, p.customer_id, c.home_branch_id AS rx_branch_id, m.brand_name,
       b.batch_id, fn_remaining_prescription_qty(pi.prescription_item_id) AS remaining_before
FROM prescription p
JOIN customer c           ON c.person_id        = p.customer_id
JOIN prescription_item pi ON pi.prescription_id = p.prescription_id
JOIN medication m         ON m.medication_id    = pi.medication_id
JOIN inventory_batch b    ON b.medication_id    = pi.medication_id
                         AND b.branch_id        = c.home_branch_id
WHERE NOT p.is_cancelled
  AND CURRENT_DATE BETWEEN p.issue_date AND p.valid_until
  AND fn_remaining_prescription_qty(pi.prescription_item_id) > 0
  AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand > 0
ORDER BY p.valid_until, pi.prescription_item_id
LIMIT 1 \gset
-- @step: Sale header for that customer, recorded by a pharmacist of the branch
INSERT INTO sale (branch_id, employee_id, customer_id, payment_method)
VALUES (:rx_branch_id,
        (SELECT min(person_id) FROM employee WHERE branch_id = :rx_branch_id AND job_title = 'PHARMACIST'),
        :customer_id, 'INSURANCE')
RETURNING sale_id \gset
-- @step: Dispense 1 pack linked to the prescription item
INSERT INTO sale_item (sale_id, batch_id, quantity, prescription_item_id)
VALUES (:sale_id, :batch_id, 1, :prescription_item_id)
RETURNING sale_item_id, quantity, unit_price, prescription_item_id;
-- @step: Remaining quantity after dispensing
SELECT :remaining_before AS remaining_before,
       fn_remaining_prescription_qty(:prescription_item_id) AS remaining_after;
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_shelf_zone_fail
-- @title: Moving an Rx batch to an OTC_FRONT shelf (fails, PH006)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_batch_shelf_zone
-- @mutates: true
-- @expect_error: PH006
-- @params: branch_id=1
-- @explain: The shelf is in the same branch, so the composite FK is satisfied — only the trigger knows the zone rule.
-- @step: Pick an Rx batch and an OTC_FRONT shelf in the same branch
SELECT (SELECT b.batch_id FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
        WHERE b.branch_id = :branch_id AND m.requires_prescription ORDER BY b.batch_id LIMIT 1) AS batch_id,
       (SELECT shelf_id FROM shelf WHERE branch_id = :branch_id AND zone = 'OTC_FRONT'
        ORDER BY shelf_code LIMIT 1) AS otc_shelf_id \gset
-- @step: Move it (rejected)
UPDATE inventory_batch SET shelf_id = :otc_shelf_id WHERE batch_id = :batch_id;
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_shelf_zone_ok
-- @title: Moving an OTC batch to another OTC_FRONT shelf (allowed)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_batch_shelf_zone
-- @mutates: true
-- @params: branch_id=1
-- @explain: Same UPDATE shape as the failing demo, but the medication is OTC, so the trigger lets it through.
-- @step: Pick an OTC batch and the last OTC_FRONT shelf
SELECT (SELECT b.batch_id FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
        WHERE b.branch_id = :branch_id AND NOT m.requires_prescription ORDER BY b.batch_id LIMIT 1) AS batch_id,
       (SELECT shelf_id FROM shelf WHERE branch_id = :branch_id AND zone = 'OTC_FRONT'
        ORDER BY shelf_code DESC LIMIT 1) AS otc_shelf_id \gset
-- @step: Move it
UPDATE inventory_batch SET shelf_id = :otc_shelf_id WHERE batch_id = :batch_id
RETURNING batch_id, shelf_id;
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_lot_ok
-- @title: The same lot arrives at another branch with the same dates (allowed)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_batch_lot_consistency
-- @mutates: true
-- @params: branch_id=1
-- @explain: Picks a lot stocked at the selected branch and receives 10 packs of the SAME lot at another branch with identical dates — the trigger finds no conflicting copy and lets it in.
-- @step: Pick a lot here, plus a target branch, a shelf of the same zone there and its manager
SELECT b.medication_id, b.batch_number, b.manufacture_date, b.expiry_date,
       t.branch_id AS target_branch_id, t.manager_id AS employee_id,
       (SELECT s2.shelf_id FROM shelf s2 WHERE s2.branch_id = t.branch_id AND s2.zone = s.zone
        ORDER BY s2.shelf_code LIMIT 1) AS target_shelf_id
FROM inventory_batch b
JOIN shelf s  ON s.shelf_id = b.shelf_id
JOIN branch t ON t.branch_id = (SELECT min(branch_id) FROM branch WHERE branch_id <> :branch_id)
WHERE b.branch_id = :branch_id AND b.expiry_date > CURRENT_DATE + 30
  AND NOT EXISTS (SELECT 1 FROM inventory_batch x
                  WHERE x.branch_id = t.branch_id AND x.medication_id = b.medication_id
                    AND x.batch_number = b.batch_number)
ORDER BY b.batch_id LIMIT 1 \gset
-- @step: Receive the same lot at the target branch with identical dates
CALL sp_receive_batch(:target_branch_id, :medication_id, 1, :target_shelf_id, :'batch_number',
                      :'manufacture_date', :'expiry_date', 10, 1.00, :employee_id, NULL);
-- @step: Both copies of the lot now exist, with the same dates
SELECT batch_id, branch_id, batch_number, manufacture_date, expiry_date, quantity_on_hand
FROM inventory_batch
WHERE medication_id = :medication_id AND batch_number = :'batch_number'
ORDER BY branch_id;
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_lot_fail
-- @title: The same lot arrives elsewhere with a different expiry date (fails, PH009)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_batch_lot_consistency
-- @mutates: true
-- @expect_error: PH009
-- @params: branch_id=1
-- @explain: Same as the allowed demo, but the expiry date is typed 30 days later — two copies of one lot would disagree, so the trigger rejects the insert.
-- @step: Pick a lot here, plus a target branch, a shelf of the same zone there and its manager
SELECT b.medication_id, b.batch_number, b.manufacture_date, b.expiry_date,
       t.branch_id AS target_branch_id, t.manager_id AS employee_id,
       (SELECT s2.shelf_id FROM shelf s2 WHERE s2.branch_id = t.branch_id AND s2.zone = s.zone
        ORDER BY s2.shelf_code LIMIT 1) AS target_shelf_id
FROM inventory_batch b
JOIN shelf s  ON s.shelf_id = b.shelf_id
JOIN branch t ON t.branch_id = (SELECT min(branch_id) FROM branch WHERE branch_id <> :branch_id)
WHERE b.branch_id = :branch_id AND b.expiry_date > CURRENT_DATE + 30
  AND NOT EXISTS (SELECT 1 FROM inventory_batch x
                  WHERE x.branch_id = t.branch_id AND x.medication_id = b.medication_id
                    AND x.batch_number = b.batch_number)
ORDER BY b.batch_id LIMIT 1 \gset
-- @step: Receive the same lot with an expiry date 30 days later (rejected)
CALL sp_receive_batch(:target_branch_id, :medication_id, 1, :target_shelf_id, :'batch_number',
                      :'manufacture_date', (:'expiry_date')::date + 30, 10, 1.00, :employee_id, NULL);
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_inventory_audit
-- @title: Manual correction with SET LOCAL reason → audit row
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_inventory_audit
-- @mutates: true
-- @params: branch_id=1
-- @explain: A damaged pack is removed by hand. SET LOCAL lasts only until the end of this transaction; the trigger reads it with current_setting('app.change_reason', true). Without SET LOCAL the reason would default to ADJUSTMENT.
-- @step: Pick a batch with stock
SELECT batch_id, quantity_on_hand AS before_qty
FROM inventory_batch WHERE branch_id = :branch_id AND quantity_on_hand > 0
ORDER BY batch_id LIMIT 1 \gset
-- @step: Label the change for the audit trigger (transaction-local)
SET LOCAL app.change_reason = 'WRITE_OFF';
-- @step: Remove one damaged pack
UPDATE inventory_batch SET quantity_on_hand = quantity_on_hand - 1 WHERE batch_id = :batch_id;
-- @step: The audit row
SELECT audit_id, batch_id, reason, old_qty, new_qty, change_qty, changed_at, db_user
FROM inventory_audit_log WHERE batch_id = :batch_id ORDER BY audit_id DESC LIMIT 1;
-- @end
ROLLBACK;

BEGIN;
-- @id: d_trg_prevent_sale_item_update_fail
-- @title: Editing a historical sale line (fails, PH007)
-- @checkpoint: 11
-- @category: trigger_demo
-- @uses: trg_prevent_sale_item_update
-- @mutates: true
-- @expect_error: PH007
-- @explain: Any UPDATE on sale_item is refused — history is append-only.
-- @step: Try to change the quantity of the very first sale line
UPDATE sale_item SET quantity = quantity + 1
WHERE sale_item_id = (SELECT min(sale_item_id) FROM sale_item);
-- @end
ROLLBACK;


-- =============================================================================
-- CHECKPOINT 14 — PERFORMANCE BENCHMARKS
-- Each benchmark names the index (@index) whose removal is tested. The web
-- app runs it once normally and once inside
--     BEGIN; DROP INDEX …; EXPLAIN …; ROLLBACK;
-- DDL is transactional in PostgreSQL, so the ROLLBACK restores the index.
-- =============================================================================

-- @id: b01_branch_sales_range
-- @title: Weekly branch sales report (last N days)
-- @checkpoint: 14
-- @category: benchmark
-- @index: idx_sale_branch_time
-- @params: branch_id=1, report_days=7
-- @explain: With the index the planner reads only the slice (branch, last 7 days, ~200 of ~40k sales) and fetches their lines through the sale_id index (nested loop). Without it, it must scan all sales. Try report_days = 30: once the slice is large, the planner switches to a hash join that scans ALL sale lines, and the index hardly matters any more — the optimizer picks the plan by selectivity.
EXPLAIN (ANALYZE, BUFFERS)
SELECT s.sale_time::date AS day,
       count(DISTINCT s.sale_id) AS receipts,
       sum(si.quantity * (si.unit_price - si.discount_amount)) AS revenue
FROM sale s
JOIN sale_item si ON si.sale_id = s.sale_id
WHERE s.branch_id = :branch_id
  AND s.sale_time >= now() - :report_days * INTERVAL '1 day'
GROUP BY s.sale_time::date
ORDER BY day;
-- @end

-- @id: b02_expiring_stock
-- @title: Expiring in-stock batches at a branch
-- @checkpoint: 14
-- @category: benchmark
-- @index: idx_batch_expiry_in_stock
-- @params: branch_id=1, days=90
-- @explain: Uses the PARTIAL index: its WHERE (quantity_on_hand > 0) is implied by the query's WHERE, so the planner may use it. The table is small (~1.2k batches), so gains are modest — a good example that indexes matter more as tables grow.
EXPLAIN (ANALYZE, BUFFERS)
SELECT b.batch_id, b.batch_number, b.expiry_date, b.quantity_on_hand
FROM inventory_batch b
WHERE b.branch_id = :branch_id
  AND b.quantity_on_hand > 0
  AND b.expiry_date BETWEEN CURRENT_DATE AND CURRENT_DATE + :days
ORDER BY b.expiry_date;
-- @end

-- @id: b03_customer_history
-- @title: Purchase history of one customer
-- @checkpoint: 14
-- @category: benchmark
-- @index: idx_sale_customer
-- @params: customer_id=40
-- @explain: Without the index: sequential scan of all sales to find a handful. With it: an index (or bitmap) scan touching only that customer's rows.
EXPLAIN (ANALYZE, BUFFERS)
SELECT s.sale_id, s.sale_time, s.branch_id,
       sum(si.quantity * (si.unit_price - si.discount_amount)) AS total
FROM sale s
JOIN sale_item si ON si.sale_id = s.sale_id
WHERE s.customer_id = :customer_id
GROUP BY s.sale_id
ORDER BY s.sale_time DESC;
-- @end

-- @id: b04_brand_prefix_search
-- @title: Case-insensitive brand prefix search
-- @checkpoint: 14
-- @category: benchmark
-- @index: idx_medication_brand_lower
-- @params: search_text=Pan
-- @explain: The expression index on lower(brand_name) text_pattern_ops supports LIKE 'pan%'. With only ~140 medications, the planner may still prefer a sequential scan (cheaper for a 2-page table) — compare the estimated costs.
EXPLAIN (ANALYZE, BUFFERS)
SELECT medication_id, brand_name, dosage_form, unit_price
FROM medication
WHERE lower(brand_name) LIKE lower(:'search_text') || '%';
-- @end

-- @id: b05_medications_by_ingredient
-- @title: Medications containing a given ingredient
-- @checkpoint: 14
-- @category: benchmark
-- @index: idx_med_ingr_ingredient
-- @params: ingredient_name=Paracetamol
-- @explain: The PK (medication_id, ingredient_id) cannot be searched by ingredient_id because it is the second column. The (ingredient_id, medication_id) index can, and it covers the lookup (index-only scan).
EXPLAIN (ANALYZE, BUFFERS)
SELECT m.medication_id, m.brand_name
FROM medication m
WHERE EXISTS (SELECT 1 FROM medication_ingredient mi
              WHERE mi.medication_id = m.medication_id
                AND mi.ingredient_id = (SELECT ingredient_id FROM active_ingredient
                                        WHERE name = :'ingredient_name'));
-- @end

-- @id: b06_units_per_batch
-- @title: Packs sold from the batches of one medication at a branch
-- @checkpoint: 14
-- @category: benchmark
-- @index: idx_sale_item_batch
-- @params: branch_id=1, medication_id=3
-- @explain: Finds the few batches (via the unique branch/medication index), then their sale lines. Without idx_sale_item_batch the second step becomes a full scan of ~100k sale lines.
EXPLAIN (ANALYZE, BUFFERS)
SELECT b.batch_id, b.batch_number, sum(si.quantity) AS packs_sold
FROM inventory_batch b
JOIN sale_item si ON si.batch_id = b.batch_id
WHERE b.branch_id = :branch_id AND b.medication_id = :medication_id
GROUP BY b.batch_id, b.batch_number;
-- @end

-- ---------- Query restructuring: correlated subquery vs JOIN + GROUP BY ----------

-- @id: b07_restructure_correlated
-- @title: Packs sold per medication — correlated subquery version
-- @checkpoint: 14
-- @category: benchmark
-- @index: idx_sale_item_batch
-- @compare: b08_restructure_join
-- @params: branch_id=1
-- @explain: The scalar subquery runs once PER medication (~140 times). With idx_sale_item_batch each run is a few index lookups; drop the index and every run scans all sale lines — the cost explodes (~140 × 100k rows).
EXPLAIN (ANALYZE, BUFFERS)
SELECT m.brand_name,
       (SELECT COALESCE(sum(si.quantity), 0)
        FROM sale_item si
        JOIN inventory_batch b ON b.batch_id = si.batch_id
        WHERE b.medication_id = m.medication_id
          AND b.branch_id = :branch_id) AS packs
FROM medication m
ORDER BY packs DESC
LIMIT 10;
-- @end

-- @id: b08_restructure_join
-- @title: Packs sold per medication — JOIN + GROUP BY version
-- @checkpoint: 14
-- @category: benchmark
-- @index: idx_sale_item_batch
-- @compare: b07_restructure_correlated
-- @params: branch_id=1
-- @explain: Same result, computed in ONE pass: hash join of all sale lines with the branch's batches, grouped once, then LEFT JOIN to medication. Its speed does not depend on idx_sale_item_batch at all — restructuring removed the need for the index.
EXPLAIN (ANALYZE, BUFFERS)
WITH sold AS (
    SELECT b.medication_id, sum(si.quantity) AS packs
    FROM sale_item si
    JOIN inventory_batch b ON b.batch_id = si.batch_id
    WHERE b.branch_id = :branch_id
    GROUP BY b.medication_id
)
SELECT m.brand_name, COALESCE(sold.packs, 0) AS packs
FROM medication m
LEFT JOIN sold ON sold.medication_id = m.medication_id
ORDER BY packs DESC
LIMIT 10;
-- @end
