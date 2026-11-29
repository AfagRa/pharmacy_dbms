-- =============================================================================
-- 03_views_procs_triggers.sql — views, functions, procedures, triggers.
-- Runs AFTER the seed (02), so triggers only police live changes.
-- Every object is wrapped in an @id block so the web UI can show the exact
-- definition. Demo calls that USE these objects are in 05_queries_explain.sql.
--
-- Custom SQLSTATE codes raised here (class "PH" = pharmacy business rule):
--   PH001 batch belongs to another branch        PH005 employee not allowed
--   PH002 batch expired                          PH006 shelf zone not allowed
--   PH003 insufficient stock                     PH007 sale lines are immutable
--   PH004 prescription rule violated             PH008 invalid transfer / receipt
--   PH009 same lot recorded with different manufacture/expiry dates
-- =============================================================================

SET client_encoding = 'UTF8';
SET search_path = pharmacy, public;
SET timezone = 'Asia/Baku';

-- =============================================================================
-- VIEWS (checkpoint 8)
-- =============================================================================

-- @id: v_branch_inventory
-- @title: v_branch_inventory — stock per branch × medication
-- @checkpoint: 8
-- @category: view
-- @explain: One row per (branch, medication) that the branch has ever stocked. Usable stock counts only non-expired batches; expired units are shown separately so they are not sold by mistake. Shelf codes are aggregated because one product can sit on several shelves.
CREATE OR REPLACE VIEW v_branch_inventory AS
SELECT b.branch_id,
       br.name                                                          AS branch_name,
       m.medication_id,
       m.brand_name,
       m.dosage_form,
       c.name                                                           AS category,
       m.requires_prescription,
       sum(b.quantity_on_hand) FILTER (WHERE b.expiry_date >= CURRENT_DATE)::int AS usable_qty,
       sum(b.quantity_on_hand) FILTER (WHERE b.expiry_date <  CURRENT_DATE)::int AS expired_qty,
       count(*)                                                         AS batch_count,
       min(b.expiry_date) FILTER (WHERE b.expiry_date >= CURRENT_DATE
                                    AND b.quantity_on_hand > 0)         AS nearest_expiry,
       string_agg(DISTINCT s.shelf_code || ' (' || s.zone || ')', ', ') AS shelves
FROM inventory_batch b
JOIN branch     br ON br.branch_id    = b.branch_id
JOIN medication m  ON m.medication_id = b.medication_id
JOIN category   c  ON c.category_id   = m.category_id
JOIN shelf      s  ON s.shelf_id      = b.shelf_id
GROUP BY b.branch_id, br.name, m.medication_id, m.brand_name, m.dosage_form, c.name, m.requires_prescription;
-- @end

-- @id: v_expiring_soon
-- @title: v_expiring_soon — batches expiring in the next 90 days
-- @checkpoint: 8
-- @category: view
-- @explain: Batches that still have stock and expire between today and today + 90 days, with days left and the money at risk (quantity × unit cost). Used to plan discounts or transfers before stock is lost.
CREATE OR REPLACE VIEW v_expiring_soon AS
SELECT b.batch_id,
       b.branch_id,
       m.brand_name,
       m.dosage_form,
       b.batch_number,
       b.expiry_date,
       (b.expiry_date - CURRENT_DATE)          AS days_left,
       b.quantity_on_hand,
       s.shelf_code,
       s.zone,
       b.quantity_on_hand * b.unit_cost        AS value_at_cost
FROM inventory_batch b
JOIN medication m ON m.medication_id = b.medication_id
JOIN shelf      s ON s.shelf_id      = b.shelf_id
WHERE b.quantity_on_hand > 0
  AND b.expiry_date BETWEEN CURRENT_DATE AND CURRENT_DATE + 90;
-- @end

-- @id: v_sale_line_totals
-- @title: v_sale_line_totals — derived price and total per sale line
-- @checkpoint: 8
-- @category: view
-- @explain: The actual selling price and line total are DERIVED, never stored: net_unit_price = unit_price − discount_amount, line_total = quantity × net_unit_price. Storing them would create a dependency on non-key columns (3NF violation) and a risk of inconsistency.
CREATE OR REPLACE VIEW v_sale_line_totals AS
SELECT si.sale_item_id,
       si.sale_id,
       si.batch_id,
       b.medication_id,
       si.quantity,
       si.unit_price,
       si.discount_amount,
       (si.unit_price - si.discount_amount)                 AS net_unit_price,
       si.quantity * si.unit_price                          AS gross_amount,
       si.quantity * si.discount_amount                     AS discount_total,
       si.quantity * (si.unit_price - si.discount_amount)   AS line_total,
       si.prescription_item_id
FROM sale_item si
JOIN inventory_batch b ON b.batch_id = si.batch_id;
-- @end

-- @id: v_sale_totals
-- @title: v_sale_totals — derived receipt totals
-- @checkpoint: 8
-- @category: view
-- @explain: Aggregates v_sale_line_totals per sale (receipt): number of lines, units, gross, discount and net total. A sale with no lines (should never happen inside a transaction) would be missing here, which is why we use LEFT JOIN from sale.
CREATE OR REPLACE VIEW v_sale_totals AS
SELECT s.sale_id,
       s.branch_id,
       s.employee_id,
       s.customer_id,
       s.sale_time,
       s.payment_method,
       count(l.sale_item_id)                    AS line_count,
       COALESCE(sum(l.quantity), 0)             AS units,
       COALESCE(sum(l.gross_amount), 0)         AS gross_amount,
       COALESCE(sum(l.discount_total), 0)       AS discount_total,
       COALESCE(sum(l.line_total), 0)           AS total_amount
FROM sale s
LEFT JOIN v_sale_line_totals l ON l.sale_id = s.sale_id
GROUP BY s.sale_id;   -- sale_id is the PK, so the other s.* columns are functionally dependent
-- @end

-- @id: v_prescription_status
-- @title: v_prescription_status — derived prescription status
-- @checkpoint: 8
-- @category: view
-- @explain: Status is computed, not stored: CANCELLED if flagged; FULFILLED if every item is fully dispensed; EXPIRED if past valid_until; PARTIALLY_FILLED if something was dispensed; otherwise ACTIVE. The CASE order matters — first matching rule wins.
CREATE OR REPLACE VIEW v_prescription_status AS
WITH item_progress AS (
    SELECT pi.prescription_id,
           pi.prescription_item_id,
           pi.quantity_prescribed,
           COALESCE(sum(si.quantity), 0) AS quantity_dispensed
    FROM prescription_item pi
    LEFT JOIN sale_item si ON si.prescription_item_id = pi.prescription_item_id
    GROUP BY pi.prescription_id, pi.prescription_item_id, pi.quantity_prescribed
)
SELECT p.prescription_id,
       p.customer_id,
       p.prescriber_id,
       p.issue_date,
       p.valid_until,
       count(ip.prescription_item_id)        AS item_count,
       COALESCE(sum(ip.quantity_prescribed), 0) AS total_prescribed,
       COALESCE(sum(ip.quantity_dispensed), 0)  AS total_dispensed,
       CASE
           WHEN p.is_cancelled                                              THEN 'CANCELLED'
           WHEN bool_and(ip.quantity_dispensed >= ip.quantity_prescribed)   THEN 'FULFILLED'
           WHEN p.valid_until < CURRENT_DATE                                THEN 'EXPIRED'
           WHEN sum(ip.quantity_dispensed) > 0                              THEN 'PARTIALLY_FILLED'
           ELSE 'ACTIVE'
       END AS status
FROM prescription p
LEFT JOIN item_progress ip ON ip.prescription_id = p.prescription_id
GROUP BY p.prescription_id;
-- @end

-- @id: v_low_stock
-- @title: v_low_stock — products below the reorder threshold
-- @checkpoint: 8
-- @category: view
-- @explain: Built on v_branch_inventory (views can stack). A product is "low" at a branch when its usable (non-expired) stock is below 20 packs — a fixed threshold chosen for this project; a per-product reorder level would be a future extension.
CREATE OR REPLACE VIEW v_low_stock AS
SELECT branch_id, branch_name, medication_id, brand_name, dosage_form, category,
       COALESCE(usable_qty, 0) AS usable_qty,
       20                      AS threshold,
       nearest_expiry
FROM v_branch_inventory
WHERE COALESCE(usable_qty, 0) < 20;
-- @end

-- @id: v_medication_composition
-- @title: v_medication_composition — readable ingredient list
-- @checkpoint: 8
-- @category: view
-- @explain: Turns the M:N composition into one readable string per medication, e.g. "Paracetamol 500 mg + Caffeine 65 mg". trim_scale() removes trailing zeros (500.000 → 500). Ordered by strength so the main ingredient comes first.
CREATE OR REPLACE VIEW v_medication_composition AS
SELECT m.medication_id,
       m.brand_name,
       m.generic_name,
       m.dosage_form,
       count(mi.ingredient_id) AS ingredient_count,
       string_agg(ai.name || ' ' || trim_scale(mi.strength_value) || ' ' || mi.strength_unit,
                  ' + ' ORDER BY mi.strength_value DESC, ai.name) AS composition
FROM medication m
JOIN medication_ingredient mi ON mi.medication_id = m.medication_id
JOIN active_ingredient     ai ON ai.ingredient_id = mi.ingredient_id
GROUP BY m.medication_id, m.brand_name, m.generic_name, m.dosage_form;
-- @end


-- =============================================================================
-- FUNCTIONS (checkpoint 9)
-- =============================================================================

-- @id: fn_branch_stock
-- @title: fn_branch_stock(branch, medication) → usable packs
-- @checkpoint: 9
-- @category: function
-- @explain: Returns the non-expired quantity on hand of one medication at one branch. STABLE = same result within one statement (reads tables, changes nothing). COALESCE turns "no batches" (NULL) into 0.
CREATE OR REPLACE FUNCTION fn_branch_stock(p_branch_id INT, p_medication_id INT)
RETURNS INT
LANGUAGE sql STABLE
AS $$
    SELECT COALESCE(sum(quantity_on_hand), 0)::int
    FROM inventory_batch
    WHERE branch_id     = p_branch_id
      AND medication_id = p_medication_id
      AND expiry_date  >= CURRENT_DATE;
$$;
-- @end

-- @id: fn_sale_total
-- @title: fn_sale_total(sale_id) → receipt total in AZN
-- @checkpoint: 9
-- @category: function
-- @explain: Computes the net total of one sale from its lines: Σ quantity × (unit_price − discount_amount). This is the single source of truth for a receipt total, since totals are never stored.
CREATE OR REPLACE FUNCTION fn_sale_total(p_sale_id INT)
RETURNS NUMERIC
LANGUAGE sql STABLE
AS $$
    SELECT COALESCE(sum(quantity * (unit_price - discount_amount)), 0)
    FROM sale_item
    WHERE sale_id = p_sale_id;
$$;
-- @end

-- @id: fn_expiring_batches
-- @title: fn_expiring_batches(branch, days) → table
-- @checkpoint: 9
-- @category: function
-- @explain: A table-valued (set-returning) function: like v_expiring_soon but parameterised by branch and horizon in days, so it can be called as FROM fn_expiring_batches(1, 30).
CREATE OR REPLACE FUNCTION fn_expiring_batches(p_branch_id INT, p_days INT)
RETURNS TABLE (batch_id INT, brand_name VARCHAR, batch_number VARCHAR, expiry_date DATE,
               days_left INT, quantity_on_hand INT, shelf_code VARCHAR, value_at_cost NUMERIC)
LANGUAGE sql STABLE
AS $$
    SELECT b.batch_id, m.brand_name, b.batch_number, b.expiry_date,
           (b.expiry_date - CURRENT_DATE), b.quantity_on_hand, s.shelf_code,
           b.quantity_on_hand * b.unit_cost
    FROM inventory_batch b
    JOIN medication m ON m.medication_id = b.medication_id
    JOIN shelf      s ON s.shelf_id      = b.shelf_id
    WHERE b.branch_id = p_branch_id
      AND b.quantity_on_hand > 0
      AND b.expiry_date BETWEEN CURRENT_DATE AND CURRENT_DATE + p_days
    ORDER BY b.expiry_date, m.brand_name;
$$;
-- @end

-- @id: fn_remaining_prescription_qty
-- @title: fn_remaining_prescription_qty(prescription_item) → packs left
-- @checkpoint: 9
-- @category: function
-- @explain: quantity_prescribed minus everything already dispensed for this prescription item. Used by the sale-line trigger to stop over-dispensing (rule 4). Returns NULL if the item does not exist.
CREATE OR REPLACE FUNCTION fn_remaining_prescription_qty(p_prescription_item_id INT)
RETURNS INT
LANGUAGE sql STABLE
AS $$
    SELECT pi.quantity_prescribed
           - COALESCE((SELECT sum(si.quantity) FROM sale_item si
                       WHERE si.prescription_item_id = pi.prescription_item_id), 0)::int
    FROM prescription_item pi
    WHERE pi.prescription_item_id = p_prescription_item_id;
$$;
-- @end

-- @id: fn_find_medications
-- @title: fn_find_medications(branch, category, ingredient, text) → finder results
-- @checkpoint: 9
-- @category: function
-- @explain: Powers the Medication Finder. Every filter is optional: "p_x IS NULL OR condition" means a NULL argument switches that filter off. Ingredient filtering uses EXISTS (semi-join) so a combination product is returned once. Stock and shelves are for the chosen branch only (LEFT JOIN keeps products the branch does not stock, with stock 0).
CREATE OR REPLACE FUNCTION fn_find_medications(p_branch_id     INT,
                                               p_category_id   INT  DEFAULT NULL,
                                               p_ingredient_id INT  DEFAULT NULL,
                                               p_search        TEXT DEFAULT NULL)
RETURNS TABLE (medication_id INT, brand_name VARCHAR, generic_name VARCHAR, dosage_form VARCHAR,
               pack_size INT, category VARCHAR, composition TEXT, requires_prescription BOOLEAN,
               unit_price NUMERIC, stock INT, shelves TEXT, nearest_expiry DATE)
LANGUAGE sql STABLE
AS $$
    SELECT m.medication_id, m.brand_name, m.generic_name, m.dosage_form, m.pack_size,
           c.name, vc.composition, m.requires_prescription, m.unit_price,
           COALESCE(inv.usable_qty, 0), inv.shelves, inv.nearest_expiry
    FROM medication m
    JOIN category c                    ON c.category_id   = m.category_id
    JOIN v_medication_composition vc   ON vc.medication_id = m.medication_id
    LEFT JOIN v_branch_inventory inv   ON inv.medication_id = m.medication_id
                                      AND inv.branch_id     = p_branch_id
    WHERE (p_category_id IS NULL OR m.category_id = p_category_id)
      AND (p_ingredient_id IS NULL OR EXISTS (
              SELECT 1 FROM medication_ingredient mi
              WHERE mi.medication_id = m.medication_id AND mi.ingredient_id = p_ingredient_id))
      AND (p_search IS NULL
           OR lower(m.brand_name)   LIKE lower(p_search) || '%'
           OR lower(m.generic_name) LIKE '%' || lower(p_search) || '%')
    ORDER BY m.brand_name, m.dosage_form;
$$;
-- @end


-- =============================================================================
-- STORED PROCEDURES (checkpoint 10)
-- Procedures never COMMIT or ROLLBACK themselves: the CALLER decides the
-- transaction boundary. That way a procedure can be one step of a bigger unit
-- of work (e.g. receive + transfer together), and a demo can CALL it and then
-- ROLLBACK to undo everything.
-- They label their stock changes for the audit trigger with
-- set_config('app.change_reason', ..., true) — "true" = local to the
-- current transaction, exactly like SET LOCAL.
-- =============================================================================

-- @id: sp_transfer_stock
-- @title: sp_transfer_stock(source_batch, to_branch, qty, employee, dest_shelf)
-- @checkpoint: 10
-- @category: procedure
-- @explain: Moves packs from a batch in branch A to the batch with the same batch_number in branch B (creating it if needed), and records a stock_transfer row. Locks the source row (FOR UPDATE) so two concurrent transfers cannot oversell it. If dest_shelf is NULL, picks a shelf in the target branch with the same zone as the source shelf. Any error aborts the caller's whole transaction — nothing half-done survives.
CREATE OR REPLACE PROCEDURE sp_transfer_stock(p_source_batch_id INT,
                                              p_to_branch_id    INT,
                                              p_quantity        INT,
                                              p_employee_id     INT,
                                              p_dest_shelf_id   INT DEFAULT NULL,
                                              INOUT p_transfer_id INT DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
    v_src        inventory_batch%ROWTYPE;
    v_src_zone   VARCHAR;
    v_emp        employee%ROWTYPE;
    v_shelf_id   INT := p_dest_shelf_id;
    v_dest_id    INT;
BEGIN
    -- 1. Lock and read the source batch.
    SELECT * INTO v_src FROM inventory_batch WHERE batch_id = p_source_batch_id FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Source batch % does not exist', p_source_batch_id USING ERRCODE = 'PH008';
    END IF;

    -- 2. Validate the request.
    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Transfer quantity must be positive (got %)', p_quantity USING ERRCODE = 'PH008';
    END IF;
    IF v_src.branch_id = p_to_branch_id THEN
        RAISE EXCEPTION 'Source and destination branch are the same (%)', p_to_branch_id USING ERRCODE = 'PH008';
    END IF;
    IF v_src.expiry_date < CURRENT_DATE THEN
        RAISE EXCEPTION 'Batch % expired on % and cannot be transferred', v_src.batch_number, v_src.expiry_date
              USING ERRCODE = 'PH002';
    END IF;
    IF v_src.quantity_on_hand < p_quantity THEN
        RAISE EXCEPTION 'Insufficient stock in batch %: on hand %, requested %',
              v_src.batch_number, v_src.quantity_on_hand, p_quantity USING ERRCODE = 'PH003';
    END IF;

    SELECT * INTO v_emp FROM employee WHERE person_id = p_employee_id;
    IF NOT FOUND OR NOT v_emp.is_active
       OR (v_emp.job_title <> 'ADMIN' AND v_emp.branch_id <> v_src.branch_id) THEN
        RAISE EXCEPTION 'Employee % may not transfer stock out of branch %', p_employee_id, v_src.branch_id
              USING ERRCODE = 'PH005';
    END IF;

    -- 3. Choose a destination shelf with the same zone if none was given.
    IF v_shelf_id IS NULL THEN
        SELECT zone INTO v_src_zone FROM shelf WHERE shelf_id = v_src.shelf_id;
        SELECT shelf_id INTO v_shelf_id
        FROM shelf
        WHERE branch_id = p_to_branch_id AND zone = v_src_zone
        ORDER BY shelf_code
        LIMIT 1;
        IF v_shelf_id IS NULL THEN
            RAISE EXCEPTION 'Branch % has no % shelf', p_to_branch_id, v_src_zone USING ERRCODE = 'PH006';
        END IF;
    END IF;

    -- 4. Take the stock out of the source batch (audit reason TRANSFER_OUT).
    PERFORM set_config('app.change_reason', 'TRANSFER_OUT', true);
    UPDATE inventory_batch
    SET quantity_on_hand = quantity_on_hand - p_quantity
    WHERE batch_id = p_source_batch_id;

    -- 5. Put it into the destination batch (same batch_number + medication).
    PERFORM set_config('app.change_reason', 'TRANSFER_IN', true);
    SELECT batch_id INTO v_dest_id
    FROM inventory_batch
    WHERE branch_id = p_to_branch_id
      AND medication_id = v_src.medication_id
      AND batch_number  = v_src.batch_number
    FOR UPDATE;

    IF v_dest_id IS NOT NULL THEN
        -- quantity_received counts every unit that ever entered this batch here.
        UPDATE inventory_batch
        SET quantity_received = quantity_received + p_quantity,
            quantity_on_hand  = quantity_on_hand  + p_quantity
        WHERE batch_id = v_dest_id;
    ELSE
        INSERT INTO inventory_batch (branch_id, medication_id, supplier_id, shelf_id, batch_number,
                                     manufacture_date, expiry_date, received_date,
                                     quantity_received, quantity_on_hand, unit_cost)
        VALUES (p_to_branch_id, v_src.medication_id, v_src.supplier_id, v_shelf_id, v_src.batch_number,
                v_src.manufacture_date, v_src.expiry_date, CURRENT_DATE,
                p_quantity, p_quantity, v_src.unit_cost)
        RETURNING batch_id INTO v_dest_id;
    END IF;

    -- 6. Record the movement.
    INSERT INTO stock_transfer (from_branch_id, to_branch_id, source_batch_id, destination_batch_id,
                                quantity, transferred_by)
    VALUES (v_src.branch_id, p_to_branch_id, p_source_batch_id, v_dest_id, p_quantity, p_employee_id)
    RETURNING transfer_id INTO p_transfer_id;

    PERFORM set_config('app.change_reason', '', true);   -- don't leak the label to later statements
END;
$$;
-- @end

-- @id: sp_receive_batch
-- @title: sp_receive_batch(...) — goods receipt from a supplier
-- @checkpoint: 10
-- @category: procedure
-- @explain: Registers a new delivery as a new batch (received today) after validating the employee and dates. The insert fires the audit trigger with reason RECEIPT and the shelf-zone trigger (Rx cannot go on OTC_FRONT). Returns the new batch_id through the INOUT parameter.
CREATE OR REPLACE PROCEDURE sp_receive_batch(p_branch_id        INT,
                                             p_medication_id    INT,
                                             p_supplier_id      INT,
                                             p_shelf_id         INT,
                                             p_batch_number     VARCHAR,
                                             p_manufacture_date DATE,
                                             p_expiry_date      DATE,
                                             p_quantity         INT,
                                             p_unit_cost        NUMERIC,
                                             p_employee_id      INT,
                                             INOUT p_batch_id   INT DEFAULT NULL)
LANGUAGE plpgsql
AS $$
DECLARE
    v_emp employee%ROWTYPE;
BEGIN
    SELECT * INTO v_emp FROM employee WHERE person_id = p_employee_id;
    IF NOT FOUND OR NOT v_emp.is_active
       OR (v_emp.job_title <> 'ADMIN' AND v_emp.branch_id <> p_branch_id) THEN
        RAISE EXCEPTION 'Employee % may not receive goods at branch %', p_employee_id, p_branch_id
              USING ERRCODE = 'PH005';
    END IF;
    IF p_expiry_date <= CURRENT_DATE THEN
        RAISE EXCEPTION 'Refusing an already expired delivery (expiry %)', p_expiry_date USING ERRCODE = 'PH002';
    END IF;

    PERFORM set_config('app.change_reason', 'RECEIPT', true);
    INSERT INTO inventory_batch (branch_id, medication_id, supplier_id, shelf_id, batch_number,
                                 manufacture_date, expiry_date, received_date,
                                 quantity_received, quantity_on_hand, unit_cost)
    VALUES (p_branch_id, p_medication_id, p_supplier_id, p_shelf_id, p_batch_number,
            p_manufacture_date, p_expiry_date, CURRENT_DATE,
            p_quantity, p_quantity, p_unit_cost)
    RETURNING batch_id INTO p_batch_id;
    PERFORM set_config('app.change_reason', '', true);
END;
$$;
-- @end

-- @id: sp_write_off_expired
-- @title: sp_write_off_expired(branch) — remove expired stock
-- @checkpoint: 10
-- @category: procedure
-- @explain: Sets quantity_on_hand to 0 for every expired batch with stock at the branch. Rows are NOT deleted: sales history still references these batches. The audit trigger logs one WRITE_OFF row per batch. Returns how many batches and units were written off.
CREATE OR REPLACE PROCEDURE sp_write_off_expired(p_branch_id INT,
                                                 INOUT p_batches INT DEFAULT NULL,
                                                 INOUT p_units   INT DEFAULT NULL)
LANGUAGE plpgsql
AS $$
BEGIN
    SELECT count(*), COALESCE(sum(quantity_on_hand), 0)
    INTO p_batches, p_units
    FROM inventory_batch
    WHERE branch_id = p_branch_id AND expiry_date < CURRENT_DATE AND quantity_on_hand > 0;

    PERFORM set_config('app.change_reason', 'WRITE_OFF', true);
    UPDATE inventory_batch
    SET quantity_on_hand = 0
    WHERE branch_id = p_branch_id AND expiry_date < CURRENT_DATE AND quantity_on_hand > 0;
    PERFORM set_config('app.change_reason', '', true);
END;
$$;
-- @end


-- =============================================================================
-- TRIGGERS (checkpoint 11)
-- =============================================================================

-- @id: trg_sale_validate_employee
-- @title: trg_sale_validate_employee — who may record a sale (rule 3)
-- @checkpoint: 11
-- @category: trigger
-- @explain: BEFORE INSERT/UPDATE on sale. The employee must be active AND (work at the sale's branch OR be an ADMIN). A composite FK (employee_id, branch_id) cannot express this: admins have branch_id NULL, and an FK has no "OR". So the rule is a trigger.
CREATE OR REPLACE FUNCTION fn_trg_sale_validate_employee()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_emp employee%ROWTYPE;
BEGIN
    SELECT * INTO v_emp FROM employee WHERE person_id = NEW.employee_id;
    -- (a missing employee is caught by fk_sale_employee; we only check the rule)
    IF FOUND AND NOT v_emp.is_active THEN
        RAISE EXCEPTION 'Employee % is not active and cannot record sales', NEW.employee_id
              USING ERRCODE = 'PH005';
    END IF;
    IF FOUND AND v_emp.job_title <> 'ADMIN' AND v_emp.branch_id <> NEW.branch_id THEN
        RAISE EXCEPTION 'Employee % works at branch %, not at branch %', NEW.employee_id, v_emp.branch_id, NEW.branch_id
              USING ERRCODE = 'PH005',
                    HINT  = 'Only ADMIN employees may record sales at any branch.';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_sale_validate_employee
BEFORE INSERT OR UPDATE OF employee_id, branch_id ON sale
FOR EACH ROW EXECUTE FUNCTION fn_trg_sale_validate_employee();
-- @end

-- @id: trg_sale_item_validate
-- @title: trg_sale_item_validate — check a sale line, then take the stock
-- @checkpoint: 11
-- @category: trigger
-- @explain: BEFORE INSERT on sale_item. Checks rule 2 (batch in the SAME branch as the sale, not expired on the sale date, enough stock) and rule 4 (Rx medication needs a matching, valid, not-cancelled prescription item of the same customer with enough remaining quantity). If unit_price is omitted it snapshots the current list price. Finally it decrements the batch stock (audit reason SALE). Any RAISE aborts the INSERT.
CREATE OR REPLACE FUNCTION fn_trg_sale_item_validate()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_sale      sale%ROWTYPE;
    v_batch     inventory_batch%ROWTYPE;
    v_med       medication%ROWTYPE;
    v_sale_date DATE;
    v_rx_item   prescription_item%ROWTYPE;
    v_rx        prescription%ROWTYPE;
    v_remaining INT;
    v_prev_reason TEXT;
BEGIN
    SELECT * INTO v_sale FROM sale WHERE sale_id = NEW.sale_id;
    -- Lock the batch row: concurrent sales of the same batch queue up here,
    -- so the stock check below cannot be raced.
    SELECT * INTO v_batch FROM inventory_batch WHERE batch_id = NEW.batch_id FOR UPDATE;
    SELECT * INTO v_med   FROM medication WHERE medication_id = v_batch.medication_id;
    v_sale_date := v_sale.sale_time::date;

    -- Rule 2a: same branch
    IF v_batch.branch_id <> v_sale.branch_id THEN
        RAISE EXCEPTION 'Batch % is stored at branch %, but the sale is at branch %',
              NEW.batch_id, v_batch.branch_id, v_sale.branch_id USING ERRCODE = 'PH001';
    END IF;
    -- Rule 2b: not expired on the sale date
    IF v_batch.expiry_date < v_sale_date THEN
        RAISE EXCEPTION 'Batch % (%) expired on %', v_batch.batch_number, v_med.brand_name, v_batch.expiry_date
              USING ERRCODE = 'PH002';
    END IF;
    -- Rule 2c: enough stock
    IF v_batch.quantity_on_hand < NEW.quantity THEN
        RAISE EXCEPTION 'Insufficient stock for % batch %: on hand %, requested %',
              v_med.brand_name, v_batch.batch_number, v_batch.quantity_on_hand, NEW.quantity
              USING ERRCODE = 'PH003';
    END IF;

    -- Rule 4: prescription check (whenever the medication is Rx, or a link was given)
    IF v_med.requires_prescription AND NEW.prescription_item_id IS NULL THEN
        RAISE EXCEPTION '% requires a prescription', v_med.brand_name USING ERRCODE = 'PH004';
    END IF;
    IF NEW.prescription_item_id IS NOT NULL THEN
        SELECT * INTO v_rx_item FROM prescription_item
        WHERE prescription_item_id = NEW.prescription_item_id FOR UPDATE;   -- serialize dispensing
        SELECT * INTO v_rx FROM prescription WHERE prescription_id = v_rx_item.prescription_id;

        IF v_rx_item.medication_id <> v_batch.medication_id THEN
            RAISE EXCEPTION 'Prescription item % is for a different medication', NEW.prescription_item_id
                  USING ERRCODE = 'PH004';
        END IF;
        IF v_sale.customer_id IS DISTINCT FROM v_rx.customer_id THEN
            RAISE EXCEPTION 'Prescription % belongs to customer %, not to this sale''s customer %',
                  v_rx.prescription_id, v_rx.customer_id, COALESCE(v_sale.customer_id::text, '(walk-in)')
                  USING ERRCODE = 'PH004';
        END IF;
        IF v_rx.is_cancelled THEN
            RAISE EXCEPTION 'Prescription % is cancelled', v_rx.prescription_id USING ERRCODE = 'PH004';
        END IF;
        IF v_sale_date NOT BETWEEN v_rx.issue_date AND v_rx.valid_until THEN
            RAISE EXCEPTION 'Prescription % is valid % – %, not on %',
                  v_rx.prescription_id, v_rx.issue_date, v_rx.valid_until, v_sale_date USING ERRCODE = 'PH004';
        END IF;
        v_remaining := fn_remaining_prescription_qty(NEW.prescription_item_id);
        IF NEW.quantity > v_remaining THEN
            RAISE EXCEPTION 'Only % pack(s) left on prescription item %, requested %',
                  v_remaining, NEW.prescription_item_id, NEW.quantity USING ERRCODE = 'PH004';
        END IF;
    END IF;

    -- Price snapshot: if the caller did not give a price, freeze today's list price.
    NEW.unit_price := COALESCE(NEW.unit_price, v_med.unit_price);

    -- Take the stock. The audit trigger on inventory_batch reads the reason.
    v_prev_reason := current_setting('app.change_reason', true);
    PERFORM set_config('app.change_reason', 'SALE', true);
    UPDATE inventory_batch
    SET quantity_on_hand = quantity_on_hand - NEW.quantity
    WHERE batch_id = NEW.batch_id;
    PERFORM set_config('app.change_reason', COALESCE(v_prev_reason, ''), true);

    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_sale_item_validate
BEFORE INSERT ON sale_item
FOR EACH ROW EXECUTE FUNCTION fn_trg_sale_item_validate();
-- @end

-- @id: trg_batch_shelf_zone
-- @title: trg_batch_shelf_zone — no Rx medication on OTC_FRONT (rule 6)
-- @checkpoint: 11
-- @category: trigger
-- @explain: BEFORE INSERT/UPDATE of shelf or medication on inventory_batch. A CHECK constraint cannot look at other tables (medication.requires_prescription, shelf.zone), so this rule needs a trigger. Same-branch placement is already guaranteed by the composite FK.
CREATE OR REPLACE FUNCTION fn_trg_batch_shelf_zone()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_zone VARCHAR;
    v_rx   BOOLEAN;
    v_name VARCHAR;
BEGIN
    SELECT zone INTO v_zone FROM shelf WHERE shelf_id = NEW.shelf_id;
    SELECT requires_prescription, brand_name INTO v_rx, v_name
    FROM medication WHERE medication_id = NEW.medication_id;

    IF v_rx AND v_zone = 'OTC_FRONT' THEN
        RAISE EXCEPTION 'Prescription-only medication % cannot be placed on an OTC_FRONT shelf', v_name
              USING ERRCODE = 'PH006',
                    HINT = 'Use a BEHIND_COUNTER, COLD_STORAGE or CONTROLLED shelf.';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_batch_shelf_zone
BEFORE INSERT OR UPDATE OF shelf_id, medication_id ON inventory_batch
FOR EACH ROW EXECUTE FUNCTION fn_trg_batch_shelf_zone();
-- @end

-- @id: trg_batch_lot_consistency
-- @title: trg_batch_lot_consistency — one lot, one set of dates in every branch
-- @checkpoint: 11
-- @category: trigger
-- @explain: A manufacturer lot (medication_id, batch_number) has exactly one manufacture and expiry date, but each branch keeps its own inventory_batch row for it (after a transfer). The dates are deliberately repeated on the branch row so the partial index (branch_id, expiry_date) can exist; this trigger guards that controlled redundancy: a row whose dates differ from another branch's copy of the same lot is rejected. pg_advisory_xact_lock serializes two sessions inserting the same lot at the same moment.
CREATE OR REPLACE FUNCTION fn_trg_batch_lot_consistency()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_other inventory_batch%ROWTYPE;
BEGIN
    -- Transaction-level lock on this (medication, lot) pair, released at COMMIT/ROLLBACK.
    PERFORM pg_advisory_xact_lock(NEW.medication_id, hashtext(NEW.batch_number));

    SELECT * INTO v_other
    FROM inventory_batch
    WHERE medication_id = NEW.medication_id
      AND batch_number  = NEW.batch_number
      AND batch_id     <> NEW.batch_id
      AND (manufacture_date <> NEW.manufacture_date OR expiry_date <> NEW.expiry_date)
    LIMIT 1;

    IF FOUND THEN
        RAISE EXCEPTION 'Lot % of medication % already exists at branch % with dates % / %, not % / %',
              NEW.batch_number, NEW.medication_id, v_other.branch_id,
              v_other.manufacture_date, v_other.expiry_date, NEW.manufacture_date, NEW.expiry_date
              USING ERRCODE = 'PH009',
                    HINT = 'A manufacturer lot has one manufacture and one expiry date in every branch.';
    END IF;
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_batch_lot_consistency
BEFORE INSERT OR UPDATE OF medication_id, batch_number, manufacture_date, expiry_date ON inventory_batch
FOR EACH ROW EXECUTE FUNCTION fn_trg_batch_lot_consistency();
-- @end

-- @id: trg_inventory_audit
-- @title: trg_inventory_audit — every stock change is logged (rule 7)
-- @checkpoint: 11
-- @category: trigger
-- @explain: AFTER UPDATE OF quantity_on_hand (only when the value really changed) and AFTER INSERT (a new batch = stock appears). The reason comes from the transaction-local setting app.change_reason, set by the caller (SALE, TRANSFER_OUT, WRITE_OFF...). current_setting(..., true) returns NULL instead of an error when it was never set; then we fall back to ADJUSTMENT (or RECEIPT for inserts).
CREATE OR REPLACE FUNCTION fn_trg_inventory_audit()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
    v_reason TEXT := NULLIF(current_setting('app.change_reason', true), '');
    v_old    INT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_old    := 0;
        v_reason := COALESCE(v_reason, 'RECEIPT');
    ELSE
        v_old    := OLD.quantity_on_hand;
        v_reason := COALESCE(v_reason, 'ADJUSTMENT');
    END IF;

    INSERT INTO inventory_audit_log (batch_id, old_qty, new_qty, reason)    -- change_qty is generated
    VALUES (NEW.batch_id, v_old, NEW.quantity_on_hand, v_reason);
    RETURN NULL;   -- return value of an AFTER trigger is ignored
END;
$$;

CREATE TRIGGER trg_inventory_audit
AFTER UPDATE OF quantity_on_hand ON inventory_batch
FOR EACH ROW
WHEN (OLD.quantity_on_hand IS DISTINCT FROM NEW.quantity_on_hand)
EXECUTE FUNCTION fn_trg_inventory_audit();

-- Separate trigger for INSERT because a WHEN clause on INSERT cannot mention OLD.
CREATE TRIGGER trg_inventory_audit_insert
AFTER INSERT ON inventory_batch
FOR EACH ROW EXECUTE FUNCTION fn_trg_inventory_audit();
-- @end

-- @id: trg_prevent_sale_item_update
-- @title: trg_prevent_sale_item_update — sale lines are immutable
-- @checkpoint: 11
-- @category: trigger
-- @explain: BEFORE UPDATE on sale_item always raises. Stock was already taken and audited when the line was inserted; editing quantity or batch afterwards would silently desynchronise stock, audit log and prescription dispensing. Corrections are made with a new transaction (a return), never by editing history.
CREATE OR REPLACE FUNCTION fn_trg_prevent_sale_item_update()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    RAISE EXCEPTION 'Sale line % cannot be modified; record a return or a new sale instead', OLD.sale_item_id
          USING ERRCODE = 'PH007';
END;
$$;

CREATE TRIGGER trg_prevent_sale_item_update
BEFORE UPDATE ON sale_item
FOR EACH ROW EXECUTE FUNCTION fn_trg_prevent_sale_item_update();
-- @end
