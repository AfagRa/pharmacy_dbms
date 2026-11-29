-- =============================================================================
-- 01_schema.sql — Multi-Branch Pharmacy Management System (Azerbaijan, AZN)
-- Creates the `pharmacy` schema with 21 tables in 3NF.
-- Re-runnable: drops and recreates everything inside the schema.
-- Indexes on FK/join columns are NOT here — they live in 04_indexes.sql.
-- =============================================================================

SET client_encoding = 'UTF8';

DROP SCHEMA IF EXISTS pharmacy CASCADE;
CREATE SCHEMA pharmacy;
SET search_path = pharmacy, public;

-- All "what day is it?" logic (sale date, expiry) uses the Baku clock, so the
-- same timestamp always maps to the same calendar day whatever the client's
-- timezone. ALTER DATABASE affects future sessions; SET affects this one.
DO $$
BEGIN
    EXECUTE format('ALTER DATABASE %I SET timezone TO %L', current_database(), 'Asia/Baku');
END $$;
SET timezone = 'Asia/Baku';


-- =============================================================================
-- ORGANIZATION & PEOPLE (EER)
-- =============================================================================

-- A physical pharmacy. manager_id is added later with ALTER TABLE because
-- branch and employee reference each other (circular FK).
CREATE TABLE branch (
    branch_id    INT GENERATED ALWAYS AS IDENTITY,
    branch_code  VARCHAR(10)  NOT NULL,
    name         VARCHAR(100) NOT NULL,
    address      VARCHAR(200) NOT NULL,
    city         VARCHAR(50)  NOT NULL,
    phone        VARCHAR(20)  NOT NULL,
    opened_on    DATE         NOT NULL,
    manager_id   INT          NULL,   -- FK added after employee exists (see bottom)
    CONSTRAINT pk_branch        PRIMARY KEY (branch_id),
    CONSTRAINT uq_branch_code   UNIQUE (branch_code),
    CONSTRAINT uq_branch_phone  UNIQUE (phone)
);

-- EER SUPERTYPE: every human the system knows about (staff and customers).
-- Shared attributes live here exactly once, whatever roles the person has.
CREATE TABLE person (
    person_id      INT GENERATED ALWAYS AS IDENTITY,
    first_name     VARCHAR(50)  NOT NULL,
    last_name      VARCHAR(50)  NOT NULL,
    date_of_birth  DATE         NOT NULL,
    phone          VARCHAR(20)  NOT NULL,
    email          VARCHAR(100) NULL,
    created_at     TIMESTAMPTZ  NOT NULL DEFAULT now(),
    CONSTRAINT pk_person        PRIMARY KEY (person_id),
    CONSTRAINT uq_person_phone  UNIQUE (phone),
    CONSTRAINT uq_person_email  UNIQUE (email),          -- NULLs are allowed and never collide
    CONSTRAINT chk_person_dob   CHECK (date_of_birth <= CURRENT_DATE)
);

-- EER SUBTYPE of person (shares the person's PK). job_title is the
-- discriminator for the pharmacist/technician sub-subtypes.
CREATE TABLE employee (
    person_id   INT           NOT NULL,
    branch_id   INT           NULL,
    job_title   VARCHAR(20)   NOT NULL,
    hire_date   DATE          NOT NULL,
    salary      NUMERIC(10,2) NOT NULL,
    is_active   BOOLEAN       NOT NULL DEFAULT true,
    CONSTRAINT pk_employee         PRIMARY KEY (person_id),
    CONSTRAINT fk_employee_person  FOREIGN KEY (person_id) REFERENCES person (person_id) ON DELETE CASCADE,
    CONSTRAINT fk_employee_branch  FOREIGN KEY (branch_id) REFERENCES branch (branch_id),
    CONSTRAINT chk_employee_job_title
        CHECK (job_title IN ('ADMIN','MANAGER','PHARMACIST','TECHNICIAN','CASHIER')),
    -- Admins float between branches (branch_id IS NULL); everyone else is pinned
    -- to exactly one branch. "(A) = (B)" between two booleans means "A iff B".
    CONSTRAINT chk_employee_admin_no_branch
        CHECK ((job_title = 'ADMIN') = (branch_id IS NULL)),
    CONSTRAINT chk_employee_salary CHECK (salary > 0),
    -- These two UNIQUEs are logically implied by the PK, but a composite FK must
    -- point at a declared PK/UNIQUE, so we declare them as FK targets:
    --   (person_id, branch_id) -> used by branch.manager  (manager works at that branch)
    --   (person_id, job_title) -> used by pharmacist/technician (disjoint subtypes)
    CONSTRAINT uq_employee_person_branch UNIQUE (person_id, branch_id),
    CONSTRAINT uq_employee_person_job    UNIQUE (person_id, job_title)
);

-- EER SUB-SUBTYPE of employee. Disjointness trick: this row carries a
-- job_title that is forced to 'PHARMACIST' and must match the employee's
-- job_title through the composite FK. So a technician (job_title='TECHNICIAN')
-- can never also get a pharmacist row — declaratively, no trigger needed.
CREATE TABLE pharmacist (
    person_id       INT         NOT NULL,
    job_title       VARCHAR(20) NOT NULL DEFAULT 'PHARMACIST',
    license_number  VARCHAR(30) NOT NULL,
    license_expiry  DATE        NOT NULL,
    CONSTRAINT pk_pharmacist             PRIMARY KEY (person_id),
    CONSTRAINT chk_pharmacist_job_title  CHECK (job_title = 'PHARMACIST'),
    CONSTRAINT fk_pharmacist_employee    FOREIGN KEY (person_id, job_title)
        REFERENCES employee (person_id, job_title) ON DELETE CASCADE,
    CONSTRAINT uq_pharmacist_license     UNIQUE (license_number)
);

-- EER SUB-SUBTYPE of employee, same disjointness pattern with 'TECHNICIAN'.
-- Every technician works under a supervising pharmacist.
CREATE TABLE technician (
    person_id             INT         NOT NULL,
    job_title             VARCHAR(20) NOT NULL DEFAULT 'TECHNICIAN',
    certification_number  VARCHAR(30) NOT NULL,
    supervisor_id         INT         NOT NULL,
    CONSTRAINT pk_technician             PRIMARY KEY (person_id),
    CONSTRAINT chk_technician_job_title  CHECK (job_title = 'TECHNICIAN'),
    CONSTRAINT fk_technician_employee    FOREIGN KEY (person_id, job_title)
        REFERENCES employee (person_id, job_title) ON DELETE CASCADE,
    CONSTRAINT uq_technician_cert        UNIQUE (certification_number),
    CONSTRAINT fk_technician_supervisor  FOREIGN KEY (supervisor_id) REFERENCES pharmacist (person_id)
);

-- EER SUBTYPE of person, OVERLAPPING with employee: the same person_id may
-- appear in both employee and customer (staff who also shop here).
CREATE TABLE customer (
    person_id        INT         NOT NULL,
    loyalty_card_no  VARCHAR(20) NOT NULL,
    home_branch_id   INT         NULL,     -- NULL = no preferred branch
    registered_at    TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT pk_customer              PRIMARY KEY (person_id),
    CONSTRAINT fk_customer_person       FOREIGN KEY (person_id) REFERENCES person (person_id) ON DELETE CASCADE,
    CONSTRAINT uq_customer_loyalty_card UNIQUE (loyalty_card_no),
    CONSTRAINT fk_customer_home_branch  FOREIGN KEY (home_branch_id) REFERENCES branch (branch_id)
);

-- Circular reference: branch.manager_id -> employee, employee.branch_id -> branch.
-- We could not declare it in CREATE TABLE branch because employee did not
-- exist yet. The composite FK (manager_id, branch_id) -> employee(person_id, branch_id)
-- guarantees rule 9: the manager is an employee OF THIS SAME branch.
-- (MATCH SIMPLE default: while manager_id is NULL the FK is not checked.)
ALTER TABLE branch
    ADD CONSTRAINT fk_branch_manager
    FOREIGN KEY (manager_id, branch_id) REFERENCES employee (person_id, branch_id);


-- =============================================================================
-- CENTRAL CATALOG (shared by all branches)
-- =============================================================================

-- Therapeutic group used for browsing and reporting.
CREATE TABLE category (
    category_id  INT GENERATED ALWAYS AS IDENTITY,
    name         VARCHAR(60)  NOT NULL,
    description  VARCHAR(300) NULL,
    CONSTRAINT pk_category      PRIMARY KEY (category_id),
    CONSTRAINT uq_category_name UNIQUE (name)
);

-- Company that produces medications.
CREATE TABLE manufacturer (
    manufacturer_id  INT GENERATED ALWAYS AS IDENTITY,
    name             VARCHAR(100) NOT NULL,
    country          VARCHAR(60)  NOT NULL,
    CONSTRAINT pk_manufacturer      PRIMARY KEY (manufacturer_id),
    CONSTRAINT uq_manufacturer_name UNIQUE (name)
);

-- A sellable product (one pack). Strength is NOT stored here: it belongs to
-- each ingredient in medication_ingredient, so combination products don't
-- need repeating groups like strength1, strength2...
CREATE TABLE medication (
    medication_id          INT GENERATED ALWAYS AS IDENTITY,
    manufacturer_id        INT           NOT NULL,
    category_id            INT           NOT NULL,
    brand_name             VARCHAR(100)  NOT NULL,
    generic_name           VARCHAR(200)  NOT NULL,
    dosage_form            VARCHAR(20)   NOT NULL,
    pack_size              INT           NOT NULL,
    requires_prescription  BOOLEAN       NOT NULL DEFAULT false,
    unit_price             NUMERIC(10,2) NOT NULL,   -- current list price per pack (AZN)
    barcode                VARCHAR(20)   NOT NULL,
    CONSTRAINT pk_medication              PRIMARY KEY (medication_id),
    CONSTRAINT fk_medication_manufacturer FOREIGN KEY (manufacturer_id) REFERENCES manufacturer (manufacturer_id),
    CONSTRAINT fk_medication_category     FOREIGN KEY (category_id)     REFERENCES category (category_id),
    CONSTRAINT chk_medication_dosage_form
        CHECK (dosage_form IN ('TABLET','CAPSULE','SYRUP','INJECTION','CREAM','DROPS','INHALER')),
    CONSTRAINT chk_medication_pack_size   CHECK (pack_size > 0),
    CONSTRAINT chk_medication_price       CHECK (unit_price >= 0),
    CONSTRAINT uq_medication_barcode      UNIQUE (barcode),
    -- Natural key: the same company cannot list the same product twice.
    CONSTRAINT uq_medication_product      UNIQUE (manufacturer_id, brand_name, dosage_form, pack_size)
);

-- A chemical substance (e.g. Paracetamol). Searchable independently of brands.
CREATE TABLE active_ingredient (
    ingredient_id  INT GENERATED ALWAYS AS IDENTITY,
    name           VARCHAR(100) NOT NULL,
    CONSTRAINT pk_active_ingredient      PRIMARY KEY (ingredient_id),
    CONSTRAINT uq_active_ingredient_name UNIQUE (name)
);

-- M:N composition: which ingredients a medication contains and how much.
-- Strength depends on the (medication, ingredient) pair, so it lives here.
CREATE TABLE medication_ingredient (
    medication_id   INT           NOT NULL,
    ingredient_id   INT           NOT NULL,
    strength_value  NUMERIC(10,3) NOT NULL,
    strength_unit   VARCHAR(5)    NOT NULL,
    CONSTRAINT pk_medication_ingredient PRIMARY KEY (medication_id, ingredient_id),
    CONSTRAINT fk_med_ingr_medication   FOREIGN KEY (medication_id) REFERENCES medication (medication_id) ON DELETE CASCADE,
    CONSTRAINT fk_med_ingr_ingredient   FOREIGN KEY (ingredient_id) REFERENCES active_ingredient (ingredient_id),
    CONSTRAINT chk_med_ingr_strength    CHECK (strength_value > 0),
    CONSTRAINT chk_med_ingr_unit        CHECK (strength_unit IN ('mg','g','mcg','ml','IU','%'))
);

-- Wholesale distributor that delivers batches to branches.
CREATE TABLE supplier (
    supplier_id  INT GENERATED ALWAYS AS IDENTITY,
    name         VARCHAR(100) NOT NULL,
    email        VARCHAR(100) NULL,
    phone        VARCHAR(20)  NULL,
    city         VARCHAR(50)  NOT NULL,
    CONSTRAINT pk_supplier      PRIMARY KEY (supplier_id),
    CONSTRAINT uq_supplier_name UNIQUE (name)
);

-- Doctor who writes prescriptions (external, not an employee).
CREATE TABLE prescriber (
    prescriber_id   INT GENERATED ALWAYS AS IDENTITY,
    full_name       VARCHAR(100) NOT NULL,
    license_number  VARCHAR(30)  NOT NULL,
    specialty       VARCHAR(60)  NOT NULL,
    clinic_name     VARCHAR(120) NOT NULL,
    CONSTRAINT pk_prescriber         PRIMARY KEY (prescriber_id),
    CONSTRAINT uq_prescriber_license UNIQUE (license_number)
);


-- =============================================================================
-- BRANCH-LOCAL INVENTORY
-- =============================================================================

-- A physical shelf inside one branch. zone drives storage rules
-- (cold chain, controlled substances, front-of-store OTC).
CREATE TABLE shelf (
    shelf_id    INT GENERATED ALWAYS AS IDENTITY,
    branch_id   INT         NOT NULL,
    shelf_code  VARCHAR(10) NOT NULL,
    zone        VARCHAR(20) NOT NULL,
    CONSTRAINT pk_shelf          PRIMARY KEY (shelf_id),
    CONSTRAINT fk_shelf_branch   FOREIGN KEY (branch_id) REFERENCES branch (branch_id),
    CONSTRAINT chk_shelf_zone    CHECK (zone IN ('OTC_FRONT','BEHIND_COUNTER','COLD_STORAGE','CONTROLLED')),
    CONSTRAINT uq_shelf_code     UNIQUE (branch_id, shelf_code),   -- 'A-03' is unique within a branch
    CONSTRAINT uq_shelf_branch   UNIQUE (shelf_id, branch_id)      -- target for the batch composite FK
);

-- One delivered lot of one medication at one branch. Expiry belongs to the
-- batch (two lots of the same product expire on different dates).
-- quantity_received = all units that ever entered this batch at this branch
-- (supplier receipt or incoming transfer); quantity_on_hand = what is left.
CREATE TABLE inventory_batch (
    batch_id           INT GENERATED ALWAYS AS IDENTITY,
    branch_id          INT           NOT NULL,
    medication_id      INT           NOT NULL,
    supplier_id        INT           NOT NULL,
    shelf_id           INT           NOT NULL,
    batch_number       VARCHAR(30)   NOT NULL,
    manufacture_date   DATE          NOT NULL,
    expiry_date        DATE          NOT NULL,
    received_date      DATE          NOT NULL,
    quantity_received  INT           NOT NULL,
    quantity_on_hand   INT           NOT NULL,
    unit_cost          NUMERIC(10,2) NOT NULL,   -- purchase price per pack (AZN)
    CONSTRAINT pk_inventory_batch       PRIMARY KEY (batch_id),
    CONSTRAINT fk_batch_branch          FOREIGN KEY (branch_id)     REFERENCES branch (branch_id),
    CONSTRAINT fk_batch_medication      FOREIGN KEY (medication_id) REFERENCES medication (medication_id),
    CONSTRAINT fk_batch_supplier        FOREIGN KEY (supplier_id)   REFERENCES supplier (supplier_id),
    -- Rule 6: composite FK forces the shelf to belong to the SAME branch as the batch.
    CONSTRAINT fk_batch_shelf_same_branch FOREIGN KEY (shelf_id, branch_id) REFERENCES shelf (shelf_id, branch_id),
    CONSTRAINT chk_batch_expiry_after_mfg CHECK (expiry_date > manufacture_date),
    CONSTRAINT chk_batch_qty_received     CHECK (quantity_received > 0),
    -- Rule 1: stock can never go negative, nor exceed what was received.
    CONSTRAINT chk_batch_qty_nonneg       CHECK (quantity_on_hand >= 0 AND quantity_on_hand <= quantity_received),
    CONSTRAINT chk_batch_unit_cost        CHECK (unit_cost >= 0),
    CONSTRAINT uq_batch_number            UNIQUE (branch_id, medication_id, batch_number),
    -- Target for the stock_transfer composite FKs (batch must be in the named branch).
    CONSTRAINT uq_batch_branch            UNIQUE (batch_id, branch_id)
);


-- =============================================================================
-- PRESCRIPTIONS & SALES
-- =============================================================================

-- A doctor's prescription for a customer. Status (ACTIVE/FULFILLED/...) is NOT
-- stored: it is derived in v_prescription_status from dates and dispensed sums.
CREATE TABLE prescription (
    prescription_id  INT GENERATED ALWAYS AS IDENTITY,
    customer_id      INT     NOT NULL,
    prescriber_id    INT     NOT NULL,
    issue_date       DATE    NOT NULL,
    valid_until      DATE    NOT NULL,
    is_cancelled     BOOLEAN NOT NULL DEFAULT false,
    CONSTRAINT pk_prescription            PRIMARY KEY (prescription_id),
    CONSTRAINT fk_prescription_customer   FOREIGN KEY (customer_id)   REFERENCES customer (person_id),
    CONSTRAINT fk_prescription_prescriber FOREIGN KEY (prescriber_id) REFERENCES prescriber (prescriber_id),
    CONSTRAINT chk_prescription_validity  CHECK (valid_until >= issue_date)
);

-- One medication line on a prescription. quantity_dispensed is NOT stored:
-- it is SUM(sale_item.quantity) for lines linked to this item (derived).
CREATE TABLE prescription_item (
    prescription_item_id  INT GENERATED ALWAYS AS IDENTITY,
    prescription_id       INT          NOT NULL,
    medication_id         INT          NOT NULL,
    quantity_prescribed   INT          NOT NULL,   -- number of packs
    dosage_instructions   VARCHAR(200) NOT NULL,
    CONSTRAINT pk_prescription_item         PRIMARY KEY (prescription_item_id),
    CONSTRAINT fk_rx_item_prescription      FOREIGN KEY (prescription_id) REFERENCES prescription (prescription_id) ON DELETE CASCADE,
    CONSTRAINT fk_rx_item_medication        FOREIGN KEY (medication_id)   REFERENCES medication (medication_id),
    CONSTRAINT chk_rx_item_qty              CHECK (quantity_prescribed > 0),
    CONSTRAINT uq_rx_item_medication        UNIQUE (prescription_id, medication_id)
);

-- Sale header (one receipt). Totals are NOT stored: derived in v_sale_totals.
-- customer_id NULL = anonymous walk-in customer.
CREATE TABLE sale (
    sale_id         INT GENERATED ALWAYS AS IDENTITY,
    branch_id       INT         NOT NULL,
    employee_id     INT         NOT NULL,
    customer_id     INT         NULL,
    sale_time       TIMESTAMPTZ NOT NULL DEFAULT now(),
    payment_method  VARCHAR(10) NOT NULL,
    CONSTRAINT pk_sale            PRIMARY KEY (sale_id),
    CONSTRAINT fk_sale_branch     FOREIGN KEY (branch_id)   REFERENCES branch (branch_id),
    -- Rule 3 ("employee works here OR is an admin") cannot be a composite FK,
    -- because an FK cannot express OR — see trg_sale_validate_employee.
    CONSTRAINT fk_sale_employee   FOREIGN KEY (employee_id) REFERENCES employee (person_id),
    CONSTRAINT fk_sale_customer   FOREIGN KEY (customer_id) REFERENCES customer (person_id),
    CONSTRAINT chk_sale_payment   CHECK (payment_method IN ('CASH','CARD','INSURANCE'))
);

-- One line of a sale: N packs taken from ONE batch.
-- unit_price is a SNAPSHOT of the list price at sale time — a historical fact
-- (prices change later), so it is not a transitive dependency on medication.
CREATE TABLE sale_item (
    sale_item_id          INT GENERATED ALWAYS AS IDENTITY,
    sale_id               INT           NOT NULL,
    batch_id              INT           NOT NULL,
    quantity              INT           NOT NULL,
    unit_price            NUMERIC(10,2) NOT NULL,
    discount_amount       NUMERIC(10,2) NOT NULL DEFAULT 0,   -- per-unit discount (AZN)
    prescription_item_id  INT           NULL,                 -- required when the medication is Rx (trigger)
    CONSTRAINT pk_sale_item            PRIMARY KEY (sale_item_id),
    CONSTRAINT fk_sale_item_sale       FOREIGN KEY (sale_id) REFERENCES sale (sale_id) ON DELETE CASCADE,
    CONSTRAINT fk_sale_item_batch      FOREIGN KEY (batch_id) REFERENCES inventory_batch (batch_id),
    CONSTRAINT fk_sale_item_rx_item    FOREIGN KEY (prescription_item_id) REFERENCES prescription_item (prescription_item_id),
    CONSTRAINT chk_sale_item_qty       CHECK (quantity > 0),
    CONSTRAINT chk_sale_item_price     CHECK (unit_price >= 0),
    -- Rule 5: a discount can never make the price negative.
    CONSTRAINT chk_sale_item_discount  CHECK (discount_amount >= 0 AND discount_amount <= unit_price),
    CONSTRAINT uq_sale_item_batch      UNIQUE (sale_id, batch_id)   -- one line per batch per receipt
);


-- =============================================================================
-- OPERATIONS
-- =============================================================================

-- Movement of stock between branches (rule 8). The composite FKs guarantee
-- that the source batch really sits in from_branch and the destination batch
-- in to_branch (same trick as batch -> shelf).
CREATE TABLE stock_transfer (
    transfer_id           INT GENERATED ALWAYS AS IDENTITY,
    from_branch_id        INT         NOT NULL,
    to_branch_id          INT         NOT NULL,
    source_batch_id       INT         NOT NULL,
    destination_batch_id  INT         NOT NULL,
    quantity              INT         NOT NULL,
    transferred_by        INT         NOT NULL,
    transferred_at        TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT pk_stock_transfer          PRIMARY KEY (transfer_id),
    CONSTRAINT fk_transfer_from_branch    FOREIGN KEY (from_branch_id) REFERENCES branch (branch_id),
    CONSTRAINT fk_transfer_to_branch      FOREIGN KEY (to_branch_id)   REFERENCES branch (branch_id),
    CONSTRAINT fk_transfer_source_batch   FOREIGN KEY (source_batch_id, from_branch_id)
        REFERENCES inventory_batch (batch_id, branch_id),
    CONSTRAINT fk_transfer_dest_batch     FOREIGN KEY (destination_batch_id, to_branch_id)
        REFERENCES inventory_batch (batch_id, branch_id),
    CONSTRAINT fk_transfer_employee       FOREIGN KEY (transferred_by) REFERENCES employee (person_id),
    CONSTRAINT chk_transfer_branches      CHECK (from_branch_id <> to_branch_id),
    CONSTRAINT chk_transfer_qty           CHECK (quantity > 0)
);

-- Rule 7: append-only history of every change to quantity_on_hand,
-- written automatically by trg_inventory_audit (never by application code).
CREATE TABLE inventory_audit_log (
    audit_id    BIGINT GENERATED ALWAYS AS IDENTITY,
    batch_id    INT         NOT NULL,
    old_qty     INT         NOT NULL,
    new_qty     INT         NOT NULL,
    -- Derived from the two columns above, so it is a GENERATED column: the database
    -- computes it and it can never disagree with them (no transitive dependency to maintain).
    change_qty  INT GENERATED ALWAYS AS (new_qty - old_qty) STORED,   -- negative = stock left
    reason      VARCHAR(20) NOT NULL,
    changed_at  TIMESTAMPTZ NOT NULL DEFAULT now(),
    db_user     VARCHAR(63) NOT NULL DEFAULT current_user,
    CONSTRAINT pk_inventory_audit_log PRIMARY KEY (audit_id),
    CONSTRAINT fk_audit_batch         FOREIGN KEY (batch_id) REFERENCES inventory_batch (batch_id),
    CONSTRAINT chk_audit_reason
        CHECK (reason IN ('SALE','TRANSFER_OUT','TRANSFER_IN','RECEIPT','WRITE_OFF','ADJUSTMENT'))
);
