-- =============================================================================
-- 06_transactions.sql — transaction demonstrations (checkpoint 12).
-- Standalone: run it by hand in psql AFTER 01–05:
--     psql -d pharmacy_db -f sql/06_transactions.sql
-- NOTE: scenarios 1 and 4 end with COMMIT, so they really change the data
-- (one new sale, one new transfer). Re-run 01–04 to get a pristine database.
--
-- Why transactions? Recording a sale is several statements (header + lines,
-- and every line changes stock + writes an audit row). Either ALL of them
-- must happen or NONE — otherwise the database holds half a receipt.
-- BEGIN starts the unit of work, COMMIT makes it permanent, ROLLBACK undoes
-- every statement since BEGIN. After an error PostgreSQL refuses further
-- statements in that transaction until ROLLBACK.
--
-- The web app's Transaction Lab runs these same blocks step by step.
-- =============================================================================

SET search_path = pharmacy, public;
SET timezone = 'Asia/Baku';
\set branch_id 1


-- -----------------------------------------------------------------------------
-- Scenario 1 — a sale with two lines, COMMITTED
-- -----------------------------------------------------------------------------
BEGIN;
-- @id: tx_sale_success
-- @title: Sale with two lines → COMMIT
-- @checkpoint: 12
-- @category: transaction
-- @params: branch_id=1
-- @tx_end: commit
-- @after: tx_sale_after
-- @explain: Header and both lines succeed, so COMMIT makes all of them (and the stock decrements and audit rows done by triggers) permanent together.
-- @step: Pick two different well-stocked OTC batches at the branch
SELECT (SELECT b.batch_id FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
        WHERE b.branch_id = :branch_id AND NOT m.requires_prescription
          AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand >= 10
        ORDER BY b.quantity_on_hand DESC, b.batch_id LIMIT 1)          AS batch_1,
       (SELECT b.batch_id FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
        WHERE b.branch_id = :branch_id AND NOT m.requires_prescription
          AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand >= 10
        ORDER BY b.quantity_on_hand DESC, b.batch_id LIMIT 1 OFFSET 1) AS batch_2 \gset
-- @step: Before: stock of both batches
SELECT batch_id, quantity_on_hand FROM inventory_batch
WHERE batch_id IN (:batch_1, :batch_2) ORDER BY batch_id;
-- @step: INSERT the sale header
INSERT INTO sale (branch_id, employee_id, payment_method)
VALUES (:branch_id, (SELECT min(person_id) FROM employee
                     WHERE branch_id = :branch_id AND job_title = 'CASHIER' AND is_active), 'CARD')
RETURNING sale_id \gset
-- @step: INSERT line 1 (2 packs)
INSERT INTO sale_item (sale_id, batch_id, quantity) VALUES (:sale_id, :batch_1, 2)
RETURNING sale_item_id, batch_id, quantity, unit_price;
-- @step: INSERT line 2 (1 pack)
INSERT INTO sale_item (sale_id, batch_id, quantity) VALUES (:sale_id, :batch_2, 1)
RETURNING sale_item_id, batch_id, quantity, unit_price;
-- @end
COMMIT;

-- @id: tx_sale_after
-- @title: After: sale rows, stock and audit rows
-- @checkpoint: 12
-- @category: tx_snapshot
-- @explain: Read after the transaction ended. After COMMIT the sale exists; after ROLLBACK it does not and the stock is unchanged.
-- @step: After: sale header and lines with this sale_id
SELECT s.sale_id, s.branch_id, s.payment_method, count(si.sale_item_id) AS lines,
       fn_sale_total(s.sale_id) AS total_azn
FROM sale s LEFT JOIN sale_item si ON si.sale_id = s.sale_id
WHERE s.sale_id = :sale_id
GROUP BY s.sale_id;
-- @step: After: stock of both batches
SELECT batch_id, quantity_on_hand FROM inventory_batch
WHERE batch_id IN (:batch_1, :batch_2) ORDER BY batch_id;
-- @step: After: audit rows of both batches (newest first)
SELECT audit_id, batch_id, reason, old_qty, new_qty, changed_at FROM inventory_audit_log
WHERE batch_id IN (:batch_1, :batch_2) ORDER BY audit_id DESC LIMIT 4;
-- @end


-- -----------------------------------------------------------------------------
-- Scenario 2 — second line fails (insufficient stock) → ROLLBACK
-- -----------------------------------------------------------------------------
BEGIN;
-- @id: tx_sale_insufficient_stock
-- @title: Second line fails → ROLLBACK undoes the first line too
-- @checkpoint: 12
-- @category: transaction
-- @params: branch_id=1
-- @tx_end: rollback
-- @expect_error: PH003
-- @after: tx_sale_after
-- @explain: Line 1 succeeds and already took stock (inside the transaction). Line 2 asks for far more than exists, the trigger raises PH003, the transaction is aborted and ROLLBACK restores line 1's stock and removes the header — the database looks as if nothing happened.
-- @step: Pick two different well-stocked OTC batches at the branch
SELECT (SELECT b.batch_id FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
        WHERE b.branch_id = :branch_id AND NOT m.requires_prescription
          AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand >= 10
        ORDER BY b.quantity_on_hand DESC, b.batch_id LIMIT 1)          AS batch_1,
       (SELECT b.batch_id FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
        WHERE b.branch_id = :branch_id AND NOT m.requires_prescription
          AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand >= 10
        ORDER BY b.quantity_on_hand DESC, b.batch_id LIMIT 1 OFFSET 1) AS batch_2 \gset
-- @step: Before: stock of both batches
SELECT batch_id, quantity_on_hand FROM inventory_batch
WHERE batch_id IN (:batch_1, :batch_2) ORDER BY batch_id;
-- @step: INSERT the sale header
INSERT INTO sale (branch_id, employee_id, payment_method)
VALUES (:branch_id, (SELECT min(person_id) FROM employee
                     WHERE branch_id = :branch_id AND job_title = 'CASHIER' AND is_active), 'CASH')
RETURNING sale_id \gset
-- @step: INSERT line 1 (2 packs) — succeeds
INSERT INTO sale_item (sale_id, batch_id, quantity) VALUES (:sale_id, :batch_1, 2)
RETURNING sale_item_id, batch_id, quantity;
-- @step: Inside the transaction: line 1 already took the stock
SELECT batch_id, quantity_on_hand FROM inventory_batch WHERE batch_id = :batch_1;
-- @step: INSERT line 2 (10 000 packs) — fails
INSERT INTO sale_item (sale_id, batch_id, quantity) VALUES (:sale_id, :batch_2, 10000);
-- @end
ROLLBACK;
-- (re-run the tx_sale_after block here to see: no sale, stock unchanged)


-- -----------------------------------------------------------------------------
-- Scenario 3 — the same mistake WITHOUT a transaction (autocommit)
-- Run these statements one by one in psql WITHOUT BEGIN: each statement
-- commits immediately, so the header survives although its line failed.
-- -----------------------------------------------------------------------------
-- @id: tx_sale_no_transaction
-- @title: No transaction (autocommit): an orphan sale header is left behind
-- @checkpoint: 12
-- @category: transaction
-- @params: branch_id=1
-- @tx_end: autocommit
-- @expect_error: PH003
-- @after: tx_sale_after
-- @cleanup: tx_cleanup_orphan_sale
-- @explain: In autocommit mode every statement is its own transaction. The header INSERT commits at once; the line INSERT fails; nothing undoes the header. Result: a receipt with no lines — a broken business record that reports and auditors would see.
-- @step: Pick a well-stocked OTC batch
SELECT (SELECT b.batch_id FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
        WHERE b.branch_id = :branch_id AND NOT m.requires_prescription
          AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand >= 10
        ORDER BY b.quantity_on_hand DESC, b.batch_id LIMIT 1) AS batch_1,
       (SELECT b.batch_id FROM inventory_batch b JOIN medication m ON m.medication_id = b.medication_id
        WHERE b.branch_id = :branch_id AND NOT m.requires_prescription
          AND b.expiry_date >= CURRENT_DATE AND b.quantity_on_hand >= 10
        ORDER BY b.quantity_on_hand DESC, b.batch_id LIMIT 1 OFFSET 1) AS batch_2 \gset
-- @step: INSERT the sale header (commits immediately)
INSERT INTO sale (branch_id, employee_id, payment_method)
VALUES (:branch_id, (SELECT min(person_id) FROM employee
                     WHERE branch_id = :branch_id AND job_title = 'CASHIER' AND is_active), 'CASH')
RETURNING sale_id \gset
-- @step: INSERT the line (10 000 packs) — fails, but the header is already committed
INSERT INTO sale_item (sale_id, batch_id, quantity) VALUES (:sale_id, :batch_1, 10000);
-- @end

-- @id: tx_cleanup_orphan_sale
-- @title: Cleanup: delete the orphan header
-- @checkpoint: 12
-- @category: tx_snapshot
-- @explain: Manual repair that would not have been needed with a transaction. Only deletes the header if it really has no lines.
-- @step: Delete the orphan sale header
DELETE FROM sale s
WHERE s.sale_id = :sale_id
  AND NOT EXISTS (SELECT 1 FROM sale_item si WHERE si.sale_id = s.sale_id)
RETURNING s.sale_id;
-- @end


-- -----------------------------------------------------------------------------
-- Scenario 4 — stock transfer via the procedure, COMMITTED
-- -----------------------------------------------------------------------------
BEGIN;
-- @id: tx_transfer_success
-- @title: Stock transfer (procedure) → COMMIT
-- @checkpoint: 12
-- @category: transaction
-- @params: branch_id=1
-- @tx_end: commit
-- @after: tx_transfer_after
-- @explain: The procedure performs 3–4 writes (source UPDATE, destination INSERT/UPDATE, stock_transfer INSERT, plus 2 audit rows). It does not COMMIT itself — the caller's COMMIT makes all of them permanent at once.
-- @step: Pick a source batch, the source branch manager and a target branch (the first other branch)
SELECT b.batch_id AS source_batch_id, b.batch_number, br.manager_id AS employee_id,
       (SELECT min(branch_id) FROM branch WHERE branch_id <> :branch_id) AS target_branch_id
FROM inventory_batch b
JOIN medication m ON m.medication_id = b.medication_id
JOIN branch br    ON br.branch_id    = b.branch_id
WHERE b.branch_id = :branch_id AND NOT m.requires_prescription
  AND b.expiry_date > CURRENT_DATE + 30 AND b.quantity_on_hand >= 20
ORDER BY b.quantity_on_hand DESC, b.batch_id
LIMIT 1 \gset
-- @step: Before: batches with this batch number in all branches
SELECT batch_id, branch_id, batch_number, quantity_received, quantity_on_hand
FROM inventory_batch WHERE batch_number = :'batch_number' ORDER BY branch_id;
-- @step: CALL sp_transfer_stock (5 packs)
CALL sp_transfer_stock(:source_batch_id, :target_branch_id, 5, :employee_id, NULL, NULL);
-- @end
COMMIT;

-- @id: tx_transfer_after
-- @title: After: batches, transfer record and audit rows
-- @checkpoint: 12
-- @category: tx_snapshot
-- @explain: After COMMIT both batches changed and a transfer row exists; after ROLLBACK everything is exactly as before.
-- @step: After: batches with this batch number in all branches
SELECT batch_id, branch_id, batch_number, quantity_received, quantity_on_hand
FROM inventory_batch WHERE batch_number = :'batch_number' ORDER BY branch_id;
-- @step: After: transfer records for this batch number
SELECT t.transfer_id, t.from_branch_id, t.to_branch_id, t.quantity, t.transferred_at
FROM stock_transfer t JOIN inventory_batch b ON b.batch_id = t.source_batch_id
WHERE b.batch_number = :'batch_number' ORDER BY t.transfer_id;
-- @step: After: audit rows for this batch number
SELECT a.audit_id, a.batch_id, a.reason, a.old_qty, a.new_qty, a.changed_at
FROM inventory_audit_log a JOIN inventory_batch b ON b.batch_id = a.batch_id
WHERE b.batch_number = :'batch_number' ORDER BY a.audit_id DESC LIMIT 4;
-- @end


-- -----------------------------------------------------------------------------
-- Scenario 5 — a transfer that fails half-way → ROLLBACK
-- Done step by step (what the procedure does internally) so the half-done
-- state is visible before the failure.
-- -----------------------------------------------------------------------------
BEGIN;
-- @id: tx_transfer_fail_midway
-- @title: Transfer fails half-way → ROLLBACK restores the source
-- @checkpoint: 12
-- @category: transaction
-- @params: branch_id=1
-- @tx_end: rollback
-- @expect_error: PH006
-- @after: tx_transfer_after
-- @explain: Step 1 takes 5 packs out of the source batch. Step 2 tries to create the destination batch on an OTC_FRONT shelf, but the medication is prescription-only, so trg_batch_shelf_zone raises PH006. Without a transaction the 5 packs would simply vanish; ROLLBACK puts them back.
-- @step: Pick an Rx source batch and an OTC_FRONT shelf at the target branch (a mistake)
SELECT b.batch_id AS source_batch_id, b.batch_number, b.medication_id, b.supplier_id,
       b.manufacture_date, b.expiry_date, b.unit_cost,
       (SELECT min(branch_id) FROM branch WHERE branch_id <> :branch_id) AS target_branch_id,
       (SELECT shelf_id FROM shelf
        WHERE branch_id = (SELECT min(branch_id) FROM branch WHERE branch_id <> :branch_id)
          AND zone = 'OTC_FRONT'
        ORDER BY shelf_code LIMIT 1) AS wrong_shelf_id
FROM inventory_batch b
JOIN medication m ON m.medication_id = b.medication_id
WHERE b.branch_id = :branch_id AND m.requires_prescription
  AND b.expiry_date > CURRENT_DATE + 30 AND b.quantity_on_hand >= 20
ORDER BY b.quantity_on_hand DESC, b.batch_id
LIMIT 1 \gset
-- @step: Before: batches with this batch number in all branches
SELECT batch_id, branch_id, batch_number, quantity_received, quantity_on_hand
FROM inventory_batch WHERE batch_number = :'batch_number' ORDER BY branch_id;
-- @step: Label the stock change for the audit trigger
SET LOCAL app.change_reason = 'TRANSFER_OUT';
-- @step: Take 5 packs out of the source batch — succeeds
UPDATE inventory_batch SET quantity_on_hand = quantity_on_hand - 5
WHERE batch_id = :source_batch_id
RETURNING batch_id, quantity_on_hand;
-- @step: Create the destination batch on the wrong shelf — fails
INSERT INTO inventory_batch (branch_id, medication_id, supplier_id, shelf_id, batch_number,
                             manufacture_date, expiry_date, received_date,
                             quantity_received, quantity_on_hand, unit_cost)
VALUES (:target_branch_id, :medication_id, :supplier_id, :wrong_shelf_id, :'batch_number',
        :'manufacture_date', :'expiry_date', CURRENT_DATE, 5, 5, :unit_cost);
-- @end
ROLLBACK;
-- (re-run tx_transfer_after here: the source batch still has its 5 packs)
