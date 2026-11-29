-- =============================================================================
-- 02_seed.sql — realistic mock data for an Azerbaijani pharmacy chain.
-- Runs BEFORE 03 (no triggers yet), so the seed itself must respect every
-- business rule; 05_queries_explain.sql has sanity checks that prove it.
--
-- Deterministic: setseed(0.42) makes random() return the same sequence on
-- every run. Dates are RELATIVE to CURRENT_DATE, so "expiring soon" and
-- "last 18 months" stay meaningful whenever the script is run.
--
-- Plan of the script:
--   1. Hand-written core data (branches, staff, catalog, suppliers...)
--   2. Generated customers, prescribers, shelves
--   3. Batches (~1,000) placed on shelves of the right zone
--   4. A few stock transfers (create destination batches)
--   5. Prescriptions (~600) + items
--   6. Sales: ~40k OTC receipts + prescription fills  (~100k lines)
--   7. Reconcile: quantity_received / quantity_on_hand from what was sold
-- Temporary helper tables (seed_*) are TEMP and disappear at session end.
-- =============================================================================

SET client_encoding = 'UTF8';
SET search_path = pharmacy, public;
SET timezone = 'Asia/Baku';
SELECT setseed(0.42);

-- -----------------------------------------------------------------------------
-- 1a. Branches (manager set later — circular FK)
-- -----------------------------------------------------------------------------
INSERT INTO branch (branch_code, name, address, city, phone, opened_on) VALUES
 ('BAK-NZM', 'Baku – Nizami',  'Qara Qarayev pr. 32, Nizami r-nu, AZ1029',  'Baku',  '+994124410023', CURRENT_DATE - INTERVAL '9 years'),
 ('BAK-YSM', 'Baku – Yasamal', 'Şərifzadə küç. 114, Yasamal r-nu, AZ1012', 'Baku',  '+994125380417', CURRENT_DATE - INTERVAL '6 years'),
 ('GNJ-CTR', 'Ganja – Center', 'Atatürk pr. 58, Kəpəz r-nu, AZ2000',       'Ganja', '+994222561288', CURRENT_DATE - INTERVAL '4 years');

-- -----------------------------------------------------------------------------
-- 1b. Staff: person rows + employee rows (30 people: 3×9 branch staff + 2 admins + 1 extra)
-- -----------------------------------------------------------------------------
CREATE TEMP TABLE seed_staff (
    first_name TEXT, last_name TEXT, dob DATE, phone TEXT, email TEXT,
    branch_code TEXT, job_title TEXT, hired_years_ago INT, salary NUMERIC, is_active BOOLEAN
);
INSERT INTO seed_staff VALUES
 -- Baku – Nizami
 ('Elnur',  'Həsənov',       '1979-03-14', '+994552100001', 'elnur.hasanov@pharmacy.az',     'BAK-NZM', 'MANAGER',    8, 2600, true),
 ('Aysel',  'Məmmədova',     '1988-07-02', '+994552100002', 'aysel.mammadova@pharmacy.az',   'BAK-NZM', 'PHARMACIST', 7, 1900, true),
 ('Rəşad',  'Quliyev',       '1985-11-23', '+994552100003', 'rashad.guliyev@pharmacy.az',    'BAK-NZM', 'PHARMACIST', 6, 1850, true),
 ('Günel',  'Əliyeva',       '1991-01-30', '+994552100004', 'gunel.aliyeva@pharmacy.az',     'BAK-NZM', 'PHARMACIST', 4, 1750, true),
 ('Tural',  'Hüseynov',      '1993-05-17', '+994552100005', 'tural.huseynov@pharmacy.az',    'BAK-NZM', 'PHARMACIST', 3, 1700, true),
 ('Nigar',  'İsmayılova',    '1996-09-09', '+994552100006', 'nigar.ismayilova@pharmacy.az',  'BAK-NZM', 'TECHNICIAN', 3, 1100, true),
 ('Kamran', 'Rzayev',        '1998-02-12', '+994552100007', 'kamran.rzayev@pharmacy.az',     'BAK-NZM', 'TECHNICIAN', 2, 1050, true),
 ('Leyla',  'Abbasova',      '1997-06-21', '+994552100008', 'leyla.abbasova@pharmacy.az',    'BAK-NZM', 'CASHIER',    4,  850, true),
 ('Orxan',  'Nəsirov',       '1999-12-05', '+994552100009', 'orkhan.nasirov@pharmacy.az',    'BAK-NZM', 'CASHIER',    2,  820, true),
 ('Səbinə', 'Kərimova',      '2000-04-18', '+994552100010', 'sabina.karimova@pharmacy.az',   'BAK-NZM', 'CASHIER',    2,  820, true),
 -- Baku – Yasamal
 ('Fidan',  'Mustafayeva',   '1982-08-27', '+994552100011', 'fidan.mustafayeva@pharmacy.az', 'BAK-YSM', 'MANAGER',    5, 2500, true),
 ('Elvin',  'Babayev',       '1987-10-10', '+994552100012', 'elvin.babayev@pharmacy.az',     'BAK-YSM', 'PHARMACIST', 5, 1850, true),
 ('Nərmin', 'Cəfərova',      '1990-03-03', '+994552100013', 'narmin.jafarova@pharmacy.az',   'BAK-YSM', 'PHARMACIST', 4, 1800, true),
 ('Samir',  'Qasımov',       '1994-12-19', '+994552100014', 'samir.gasimov@pharmacy.az',     'BAK-YSM', 'PHARMACIST', 3, 1700, true),
 ('Ülviyyə','Bağırova',      '1995-07-07', '+994552100015', 'ulviyya.bagirova@pharmacy.az',  'BAK-YSM', 'TECHNICIAN', 3, 1100, true),
 ('Ramil',  'Əhmədov',       '1997-01-25', '+994552100016', 'ramil.ahmadov@pharmacy.az',     'BAK-YSM', 'TECHNICIAN', 2, 1050, true),
 ('Aynur',  'Sadıqova',      '1998-05-14', '+994552100017', 'aynur.sadigova@pharmacy.az',    'BAK-YSM', 'CASHIER',    3,  840, true),
 ('Vüsal',  'Hacıyev',       '2001-09-30', '+994552100018', 'vusal.hajiyev@pharmacy.az',     'BAK-YSM', 'CASHIER',    2,  820, true),
 ('Könül',  'Zeynalova',     '1999-11-11', '+994552100019', 'konul.zeynalova@pharmacy.az',   'BAK-YSM', 'CASHIER',    2,  820, true),
 -- Ganja – Center
 ('Anar',   'Novruzov',      '1980-02-08', '+994552100020', 'anar.novruzov@pharmacy.az',     'GNJ-CTR', 'MANAGER',    4, 2300, true),
 ('Səidə',  'Vəliyeva',      '1989-06-16', '+994552100021', 'saida.valiyeva@pharmacy.az',    'GNJ-CTR', 'PHARMACIST', 4, 1700, true),
 ('Fərid',  'Allahverdiyev', '1986-04-04', '+994552100022', 'farid.allahverdiyev@pharmacy.az','GNJ-CTR','PHARMACIST', 4, 1700, true),
 ('Lalə',   'Məmmədli',      '1992-10-28', '+994552100023', 'lala.mammadli@pharmacy.az',     'GNJ-CTR', 'PHARMACIST', 3, 1650, true),
 ('Emil',   'Qurbanov',      '1996-08-13', '+994552100024', 'emil.gurbanov@pharmacy.az',     'GNJ-CTR', 'TECHNICIAN', 3, 1000, true),
 ('Şəbnəm', 'Həsənli',       '1998-03-22', '+994552100025', 'shabnam.hasanli@pharmacy.az',   'GNJ-CTR', 'TECHNICIAN', 2,  980, true),
 ('Cavid',  'Orucov',        '1999-07-01', '+994552100026', 'javid.orujov@pharmacy.az',      'GNJ-CTR', 'CASHIER',    3,  780, true),
 ('Xəyalə', 'Rüstəmova',     '2000-12-24', '+994552100027', 'khayala.rustamova@pharmacy.az', 'GNJ-CTR', 'CASHIER',    2,  780, true),
 -- Former cashier: still in the system (historical sales reference him) but inactive.
 ('Nihad',  'Kazımov',       '1998-05-05', '+994552100028', 'nihad.kazimov@pharmacy.az',     'GNJ-CTR', 'CASHIER',    3,  780, false),
 -- Admins: no fixed branch (branch_id NULL)
 ('İlkin',  'Səfərov',       '1984-09-15', '+994552100029', 'ilkin.safarov@pharmacy.az',     NULL,      'ADMIN',      7, 3200, true),
 ('Röya',   'Paşayeva',      '1986-01-19', '+994552100030', 'roya.pashayeva@pharmacy.az',    NULL,      'ADMIN',      6, 3200, true);

INSERT INTO person (first_name, last_name, date_of_birth, phone, email, created_at)
SELECT first_name, last_name, dob, phone, email, now() - make_interval(years => hired_years_ago)
FROM seed_staff ORDER BY phone;

INSERT INTO employee (person_id, branch_id, job_title, hire_date, salary, is_active)
SELECT p.person_id, b.branch_id, s.job_title,
       CURRENT_DATE - make_interval(years => s.hired_years_ago), s.salary, s.is_active
FROM seed_staff s
JOIN person p ON p.phone = s.phone
LEFT JOIN branch b ON b.branch_code = s.branch_code;

-- Rule 9: each branch's manager is the MANAGER employee of that same branch.
UPDATE branch b
SET manager_id = e.person_id
FROM employee e
WHERE e.branch_id = b.branch_id AND e.job_title = 'MANAGER';

-- Pharmacist subtype rows (job_title column defaults to 'PHARMACIST').
INSERT INTO pharmacist (person_id, license_number, license_expiry)
SELECT e.person_id,
       'AZ-PH-' || lpad((10400 + e.person_id * 17)::text, 6, '0'),
       CURRENT_DATE + (200 + e.person_id * 23) * INTERVAL '1 day'
FROM employee e WHERE e.job_title = 'PHARMACIST';

-- Technician subtype rows; supervisor = the senior (lowest id) pharmacist of the same branch.
INSERT INTO technician (person_id, certification_number, supervisor_id)
SELECT e.person_id,
       'AZ-TC-' || lpad((5200 + e.person_id * 13)::text, 6, '0'),
       (SELECT min(p.person_id) FROM employee p
         WHERE p.branch_id = e.branch_id AND p.job_title = 'PHARMACIST')
FROM employee e WHERE e.job_title = 'TECHNICIAN';

-- -----------------------------------------------------------------------------
-- 1c. Catalog: categories, manufacturers, suppliers
-- -----------------------------------------------------------------------------
INSERT INTO category (name, description) VALUES
 ('Analgesics',             'Pain relief and fever reduction (NSAIDs, paracetamol, opioids)'),
 ('Antibiotics',            'Antibacterial, antifungal and antiviral anti-infectives'),
 ('Antihypertensives',      'Blood pressure lowering agents (ACE inhibitors, ARBs, beta blockers, diuretics)'),
 ('Antidiabetics',          'Oral hypoglycaemics and insulins (cold chain)'),
 ('Vitamins & Supplements', 'Vitamins, minerals and dietary supplements'),
 ('Cough & Cold',           'Mucolytics, antitussives, decongestants, sore-throat products'),
 ('Gastrointestinal',       'Antacids, PPIs, antispasmodics, digestive enzymes, laxatives'),
 ('Antihistamines',         'Allergy relief'),
 ('Dermatologicals',        'Creams and ointments for skin conditions'),
 ('Cardiovascular',         'Statins, antiplatelets, anticoagulants, anti-anginals'),
 ('Respiratory',            'Inhalers and anti-asthmatics'),
 ('Neurology & Psychiatry', 'Antidepressants, anticonvulsants, anxiolytics, nootropics'),
 ('Ophthalmics',            'Eye drops');

INSERT INTO manufacturer (name, country) VALUES
 ('GSK', 'United Kingdom'), ('Bayer', 'Germany'), ('Pfizer', 'USA'), ('Sanofi', 'France'),
 ('Novartis', 'Switzerland'), ('Berlin-Chemie', 'Germany'), ('KRKA', 'Slovenia'),
 ('Gedeon Richter', 'Hungary'), ('Teva', 'Israel'), ('Abdi İbrahim', 'Turkey'),
 ('Nobel İlaç', 'Turkey'), ('Servier', 'France'), ('Novo Nordisk', 'Denmark'),
 -- Fictional regional producers (Azerbaijan)
 ('Azerfarm', 'Azerbaijan'), ('Caspian Pharma', 'Azerbaijan');

INSERT INTO supplier (name, email, phone, city) VALUES
 ('Baku Medical Distribution',  'orders@bakumed.az',      '+994124900101', 'Baku'),
 ('Absheron Pharma Logistics',  'sales@absheronpharma.az','+994124900202', 'Baku'),
 ('Ganja Pharma Supply',        'info@ganjapharma.az',    '+994222900303', 'Ganja'),
 ('Sumgait MedTrade',           'office@sumgaitmed.az',   '+994182900404', 'Sumgait'),
 ('Shirvan Pharma Trade',       'trade@shirvanpharma.az', '+994212900505', 'Shirvan'),
 ('Lankaran Farm Logistics',    'log@lankaranfarm.az',    '+994252900606', 'Lankaran'),
 ('Mingachevir Med Supply',     'supply@mingmed.az',      '+994242900707', 'Mingachevir'),
 ('Sheki Health Distribution',  'sheki@healthdist.az',    '+994242900808', 'Sheki');

-- -----------------------------------------------------------------------------
-- 1d. Medications. `store` is a seed-only hint telling us which shelf zone the
-- product needs: OTC -> OTC_FRONT, RX -> BEHIND_COUNTER, COLD -> COLD_STORAGE,
-- CTRL -> CONTROLLED. It is not stored in the real table.
-- -----------------------------------------------------------------------------
CREATE TEMP TABLE seed_med (
    brand TEXT, generic TEXT, form TEXT, pack INT, rx BOOLEAN, price NUMERIC,
    mfr TEXT, cat TEXT, store TEXT
);
INSERT INTO seed_med VALUES
 -- Analgesics
 ('Panadol',            'Paracetamol',                         'TABLET',   12, false,  3.40, 'GSK',            'Analgesics', 'OTC'),
 ('Panadol Extra',      'Paracetamol + Caffeine',              'TABLET',   12, false,  4.20, 'GSK',            'Analgesics', 'OTC'),
 ('Panadol Baby',       'Paracetamol',                         'SYRUP',     1, false,  5.10, 'GSK',            'Analgesics', 'OTC'),
 ('Ibuprofen-Azerfarm', 'Ibuprofen',                           'TABLET',   20, false,  2.10, 'Azerfarm',       'Analgesics', 'OTC'),
 ('Ibuprofen Forte',    'Ibuprofen',                           'TABLET',   20, false,  3.20, 'Caspian Pharma', 'Analgesics', 'OTC'),
 ('Aspirin',            'Acetylsalicylic acid',                'TABLET',   20, false,  3.10, 'Bayer',          'Analgesics', 'OTC'),
 ('Citramon',           'Acetylsalicylic acid + Paracetamol + Caffeine','TABLET',10,false,1.20,'Azerfarm',   'Analgesics', 'OTC'),
 ('Analgin',            'Metamizole',                          'TABLET',   10, false,  1.10, 'Azerfarm',       'Analgesics', 'OTC'),
 ('Diclofenac Gel',     'Diclofenac',                          'CREAM',     1, false,  5.60, 'Nobel İlaç',     'Analgesics', 'OTC'),
 ('Voltaren Emulgel',   'Diclofenac',                          'CREAM',     1, false, 11.90, 'GSK',            'Analgesics', 'OTC'),
 ('Nimesulide-Teva',    'Nimesulide',                          'TABLET',   20, true,   6.50, 'Teva',           'Analgesics', 'RX'),
 ('Ketonal',            'Ketoprofen',                          'CAPSULE',  20, true,   7.80, 'Novartis',       'Analgesics', 'RX'),
 ('Dexalgin',           'Dexketoprofen',                       'TABLET',   10, true,   8.40, 'Berlin-Chemie',  'Analgesics', 'RX'),
 ('Tramadol-Teva',      'Tramadol',                            'CAPSULE',  20, true,   9.70, 'Teva',           'Analgesics', 'CTRL'),
 ('Pentalgin Plus',     'Paracetamol + Codeine + Caffeine',    'TABLET',   12, true,   6.90, 'Azerfarm',       'Analgesics', 'CTRL'),
 -- Antibiotics / anti-infectives
 ('Augmentin',          'Amoxicillin + Clavulanic acid',       'TABLET',   14, true,  14.50, 'GSK',            'Antibiotics', 'RX'),
 ('Augmentin',          'Amoxicillin + Clavulanic acid',       'SYRUP',     1, true,  12.80, 'GSK',            'Antibiotics', 'RX'),
 ('Amoxil',             'Amoxicillin',                         'CAPSULE',  16, true,   6.20, 'GSK',            'Antibiotics', 'RX'),
 ('Amoxicillin-Azerfarm','Amoxicillin',                        'CAPSULE',  20, true,   4.10, 'Azerfarm',       'Antibiotics', 'RX'),
 ('Sumamed',            'Azithromycin',                        'TABLET',    3, true,  11.40, 'Teva',           'Antibiotics', 'RX'),
 ('Azibiot',            'Azithromycin',                        'CAPSULE',   6, true,   8.30, 'KRKA',           'Antibiotics', 'RX'),
 ('Ciprinol',           'Ciprofloxacin',                       'TABLET',   10, true,   7.90, 'KRKA',           'Antibiotics', 'RX'),
 ('Fromilid',           'Clarithromycin',                      'TABLET',   14, true,  18.40, 'KRKA',           'Antibiotics', 'RX'),
 ('Cefix',              'Cefixime',                            'CAPSULE',  10, true,  16.20, 'Nobel İlaç',     'Antibiotics', 'RX'),
 ('Ceftriaxone-Teva',   'Ceftriaxone',                         'INJECTION', 1, true,   3.50, 'Teva',           'Antibiotics', 'RX'),
 ('Doxycycline-Azerfarm','Doxycycline',                        'CAPSULE',  10, true,   3.80, 'Azerfarm',       'Antibiotics', 'RX'),
 ('Metronidazole-Caspian','Metronidazole',                     'TABLET',   20, true,   2.60, 'Caspian Pharma', 'Antibiotics', 'RX'),
 ('Tavanic',            'Levofloxacin',                        'TABLET',    7, true,  22.30, 'Sanofi',         'Antibiotics', 'RX'),
 ('Biseptol',           'Sulfamethoxazole + Trimethoprim',     'TABLET',   20, true,   3.20, 'Teva',           'Antibiotics', 'RX'),
 ('Furadonin',          'Nitrofurantoin',                      'TABLET',   20, true,   2.40, 'Azerfarm',       'Antibiotics', 'RX'),
 ('Diflucan',           'Fluconazole',                         'CAPSULE',   1, true,  12.70, 'Pfizer',         'Antibiotics', 'RX'),
 ('Zovirax',            'Acyclovir',                           'TABLET',   25, true,  18.90, 'GSK',            'Antibiotics', 'RX'),
 -- Antihypertensives
 ('Bisoprolol-Teva',    'Bisoprolol',                          'TABLET',   30, true,   5.90, 'Teva',           'Antihypertensives', 'RX'),
 ('Enap',               'Enalapril',                           'TABLET',   20, true,   3.60, 'KRKA',           'Antihypertensives', 'RX'),
 ('Lorista',            'Losartan',                            'TABLET',   30, true,   8.70, 'KRKA',           'Antihypertensives', 'RX'),
 ('Lorista H',          'Losartan + Hydrochlorothiazide',      'TABLET',   30, true,  10.40, 'KRKA',           'Antihypertensives', 'RX'),
 ('Amlodipine-Azerfarm','Amlodipine',                          'TABLET',   30, true,   2.90, 'Azerfarm',       'Antihypertensives', 'RX'),
 ('Norvasc',            'Amlodipine',                          'TABLET',   30, true,  12.30, 'Pfizer',         'Antihypertensives', 'RX'),
 ('Prestarium',         'Perindopril',                         'TABLET',   30, true,  13.60, 'Servier',        'Antihypertensives', 'RX'),
 ('Noliprel',           'Perindopril + Indapamide',            'TABLET',   30, true,  17.90, 'Servier',        'Antihypertensives', 'RX'),
 ('Prestance',          'Perindopril + Amlodipine',            'TABLET',   30, true,  19.80, 'Servier',        'Antihypertensives', 'RX'),
 ('Arifon Retard',      'Indapamide',                          'TABLET',   30, true,   9.20, 'Servier',        'Antihypertensives', 'RX'),
 ('Diovan',             'Valsartan',                           'TABLET',   28, true,  18.50, 'Novartis',       'Antihypertensives', 'RX'),
 ('Exforge',            'Amlodipine + Valsartan',              'TABLET',   28, true,  27.40, 'Novartis',       'Antihypertensives', 'RX'),
 ('Hypothiazid',        'Hydrochlorothiazide',                 'TABLET',   20, true,   3.10, 'Sanofi',         'Antihypertensives', 'RX'),
 ('Moxonidine-Teva',    'Moxonidine',                          'TABLET',   30, true,   7.40, 'Teva',           'Antihypertensives', 'RX'),
 ('Captopril-Azerfarm', 'Captopril',                           'TABLET',   40, true,   1.90, 'Azerfarm',       'Antihypertensives', 'RX'),
 ('Egilok',             'Metoprolol',                          'TABLET',   60, true,   6.30, 'Gedeon Richter', 'Antihypertensives', 'RX'),
 -- Antidiabetics (insulins and GLP-1 need the fridge)
 ('Siofor',             'Metformin',                           'TABLET',   60, true,   7.20, 'Berlin-Chemie',  'Antidiabetics', 'RX'),
 ('Metformin-Teva',     'Metformin',                           'TABLET',   60, true,   5.40, 'Teva',           'Antidiabetics', 'RX'),
 ('Diabeton MR',        'Gliclazide',                          'TABLET',   30, true,  12.80, 'Servier',        'Antidiabetics', 'RX'),
 ('Amaryl',             'Glimepiride',                         'TABLET',   30, true,  15.60, 'Sanofi',         'Antidiabetics', 'RX'),
 ('Galvus Met',         'Vildagliptin + Metformin',            'TABLET',   60, true,  48.90, 'Novartis',       'Antidiabetics', 'RX'),
 ('NovoRapid FlexPen',  'Insulin aspart',                      'INJECTION', 5, true,  62.50, 'Novo Nordisk',   'Antidiabetics', 'COLD'),
 ('Levemir FlexPen',    'Insulin detemir',                     'INJECTION', 5, true,  79.40, 'Novo Nordisk',   'Antidiabetics', 'COLD'),
 ('Lantus SoloStar',    'Insulin glargine',                    'INJECTION', 5, true,  84.20, 'Sanofi',         'Antidiabetics', 'COLD'),
 ('Apidra SoloStar',    'Insulin glulisine',                   'INJECTION', 5, true,  71.30, 'Sanofi',         'Antidiabetics', 'COLD'),
 ('Actrapid',           'Insulin human',                       'INJECTION', 1, true,  14.80, 'Novo Nordisk',   'Antidiabetics', 'COLD'),
 ('Victoza',            'Liraglutide',                         'INJECTION', 2, true, 189.00, 'Novo Nordisk',   'Antidiabetics', 'COLD'),
 -- Vitamins & supplements
 ('Vitamin C 500',      'Ascorbic acid',                       'TABLET',   30, false,  3.90, 'Azerfarm',       'Vitamins & Supplements', 'OTC'),
 ('Multivit Caspian',   'Multivitamin',                        'TABLET',   30, false,  9.50, 'Caspian Pharma', 'Vitamins & Supplements', 'OTC'),
 ('Vitamin D3 Drops',   'Cholecalciferol',                     'DROPS',     1, false,  6.40, 'Azerfarm',       'Vitamins & Supplements', 'OTC'),
 ('D3 Forte',           'Cholecalciferol',                     'CAPSULE',  30, false,  8.20, 'Caspian Pharma', 'Vitamins & Supplements', 'OTC'),
 ('Calcium D3 Caspian', 'Calcium carbonate + Cholecalciferol', 'TABLET',   60, false, 11.30, 'Caspian Pharma', 'Vitamins & Supplements', 'OTC'),
 ('Magne B6',           'Magnesium lactate + Pyridoxine',      'TABLET',   50, false, 13.90, 'Sanofi',         'Vitamins & Supplements', 'OTC'),
 ('Supradyn',           'Multivitamin + Zinc',                 'TABLET',   30, false, 21.50, 'Bayer',          'Vitamins & Supplements', 'OTC'),
 ('Omega-3 Forte',      'Omega-3 fatty acids',                 'CAPSULE',  30, false, 15.40, 'Nobel İlaç',     'Vitamins & Supplements', 'OTC'),
 ('Folic Acid',         'Folic acid',                          'TABLET',   50, false,  1.80, 'Azerfarm',       'Vitamins & Supplements', 'OTC'),
 ('Sorbifer Durules',   'Ferrous sulfate + Ascorbic acid',     'TABLET',   50, false, 12.40, 'Gedeon Richter', 'Vitamins & Supplements', 'OTC'),
 ('B-Complex Caspian',  'Thiamine + Pyridoxine + Cyanocobalamin','TABLET', 20, false,  6.70, 'Caspian Pharma', 'Vitamins & Supplements', 'OTC'),
 -- Cough & cold
 ('ACC',                'Acetylcysteine',                      'TABLET',   20, false,  5.20, 'Novartis',       'Cough & Cold', 'OTC'),
 ('Lazolvan',           'Ambroxol',                            'SYRUP',     1, false,  6.90, 'Sanofi',         'Cough & Cold', 'OTC'),
 ('Lazolvan',           'Ambroxol',                            'TABLET',   20, false,  5.80, 'Sanofi',         'Cough & Cold', 'OTC'),
 ('Bromhexine',         'Bromhexine',                          'TABLET',   25, false,  2.30, 'Berlin-Chemie',  'Cough & Cold', 'OTC'),
 ('Coldrex',            'Paracetamol + Phenylephrine + Caffeine + Ascorbic acid','TABLET',12,false,5.40,'GSK','Cough & Cold', 'OTC'),
 ('Herbion',            'Ivy leaf extract',                    'SYRUP',     1, false,  7.80, 'KRKA',           'Cough & Cold', 'OTC'),
 ('Septolete',          'Benzalkonium chloride + Menthol',     'TABLET',   18, false,  5.90, 'KRKA',           'Cough & Cold', 'OTC'),
 ('Otrivin',            'Xylometazoline',                      'DROPS',     1, false,  5.70, 'GSK',            'Cough & Cold', 'OTC'),
 ('Xylometazoline-Azerfarm','Xylometazoline',                  'DROPS',     1, false,  2.40, 'Azerfarm',       'Cough & Cold', 'OTC'),
 ('Robitussin',         'Dextromethorphan',                    'SYRUP',     1, false,  8.30, 'Pfizer',         'Cough & Cold', 'OTC'),
 -- Gastrointestinal
 ('Omeprazole-Teva',    'Omeprazole',                          'CAPSULE',  30, false,  4.80, 'Teva',           'Gastrointestinal', 'OTC'),
 ('Emanera',            'Esomeprazole',                        'CAPSULE',  28, true,  14.70, 'KRKA',           'Gastrointestinal', 'RX'),
 ('Nolpaza',            'Pantoprazole',                        'TABLET',   28, true,  11.20, 'KRKA',           'Gastrointestinal', 'RX'),
 ('Mezym Forte',        'Pancreatin',                          'TABLET',   20, false,  4.90, 'Berlin-Chemie',  'Gastrointestinal', 'OTC'),
 ('Loperamide-Azerfarm','Loperamide',                          'CAPSULE',  20, false,  1.60, 'Azerfarm',       'Gastrointestinal', 'OTC'),
 ('Lactulose Caspian',  'Lactulose',                           'SYRUP',     1, false,  7.30, 'Caspian Pharma', 'Gastrointestinal', 'OTC'),
 ('Domperidone-Teva',   'Domperidone',                         'TABLET',   30, false,  5.60, 'Teva',           'Gastrointestinal', 'OTC'),
 ('Maalox',             'Aluminium hydroxide + Magnesium hydroxide','TABLET',20,false, 7.10, 'Sanofi',         'Gastrointestinal', 'OTC'),
 ('Espumisan',          'Simeticone',                          'CAPSULE',  25, false,  6.20, 'Berlin-Chemie',  'Gastrointestinal', 'OTC'),
 ('Buscopan',           'Hyoscine butylbromide',               'TABLET',   20, false,  7.50, 'Sanofi',         'Gastrointestinal', 'OTC'),
 ('No-Spa',             'Drotaverine',                         'TABLET',   24, false,  5.30, 'Sanofi',         'Gastrointestinal', 'OTC'),
 ('Ursodiol-Teva',      'Ursodeoxycholic acid',                'CAPSULE',  50, true,  24.60, 'Teva',           'Gastrointestinal', 'RX'),
 -- Antihistamines
 ('Suprastin',          'Chloropyramine',                      'TABLET',   20, false,  3.20, 'Gedeon Richter', 'Antihistamines', 'OTC'),
 ('Cetirizine-Teva',    'Cetirizine',                          'TABLET',   20, false,  3.90, 'Teva',           'Antihistamines', 'OTC'),
 ('Claritin',           'Loratadine',                          'TABLET',   10, false,  6.60, 'Bayer',          'Antihistamines', 'OTC'),
 ('Dasselta',           'Desloratadine',                       'TABLET',   10, false,  7.90, 'KRKA',           'Antihistamines', 'OTC'),
 ('Telfast',            'Fexofenadine',                        'TABLET',   10, false,  9.40, 'Sanofi',         'Antihistamines', 'OTC'),
 ('Fenistil',           'Dimetindene',                         'DROPS',     1, false,  8.60, 'GSK',            'Antihistamines', 'OTC'),
 ('Fenistil',           'Dimetindene',                         'CREAM',     1, false,  9.30, 'GSK',            'Antihistamines', 'OTC'),
 -- Dermatologicals
 ('Bepanthen',          'Dexpanthenol',                        'CREAM',     1, false,  9.90, 'Bayer',          'Dermatologicals', 'OTC'),
 ('Clotrimazole-Azerfarm','Clotrimazole',                      'CREAM',     1, false,  2.20, 'Azerfarm',       'Dermatologicals', 'OTC'),
 ('Betaderm GK',        'Betamethasone + Clotrimazole + Gentamicin','CREAM',1, true,   8.40, 'Nobel İlaç',     'Dermatologicals', 'RX'),
 ('Advantan',           'Methylprednisolone aceponate',        'CREAM',     1, true,  13.80, 'Bayer',          'Dermatologicals', 'RX'),
 ('Fusiderm',           'Fusidic acid',                        'CREAM',     1, true,   7.20, 'Nobel İlaç',     'Dermatologicals', 'RX'),
 ('Zovirax',            'Acyclovir',                           'CREAM',     1, false,  6.10, 'GSK',            'Dermatologicals', 'OTC'),
 ('Levomekol',          'Chloramphenicol + Methyluracil',      'CREAM',     1, false,  3.40, 'Azerfarm',       'Dermatologicals', 'OTC'),
 -- Cardiovascular
 ('Aspirin Cardio',     'Acetylsalicylic acid',                'TABLET',   28, false,  4.90, 'Bayer',          'Cardiovascular', 'OTC'),
 ('Cardiomag',          'Acetylsalicylic acid + Magnesium hydroxide','TABLET',30,false, 4.40, 'Caspian Pharma', 'Cardiovascular', 'OTC'),
 ('Atoris',             'Atorvastatin',                        'TABLET',   30, true,  11.90, 'KRKA',           'Cardiovascular', 'RX'),
 ('Lipitor',            'Atorvastatin',                        'TABLET',   30, true,  24.50, 'Pfizer',         'Cardiovascular', 'RX'),
 ('Roxera',             'Rosuvastatin',                        'TABLET',   30, true,  14.80, 'KRKA',           'Cardiovascular', 'RX'),
 ('Clopidogrel-Teva',   'Clopidogrel',                         'TABLET',   28, true,   9.60, 'Teva',           'Cardiovascular', 'RX'),
 ('Plavix',             'Clopidogrel',                         'TABLET',   28, true,  28.70, 'Sanofi',         'Cardiovascular', 'RX'),
 ('Xarelto',            'Rivaroxaban',                         'TABLET',   28, true,  72.40, 'Bayer',          'Cardiovascular', 'RX'),
 ('Eliquis',            'Apixaban',                            'TABLET',   60, true,  96.30, 'Pfizer',         'Cardiovascular', 'RX'),
 ('Warfarin-Azerfarm',  'Warfarin',                            'TABLET',  100, true,   4.70, 'Azerfarm',       'Cardiovascular', 'RX'),
 ('Preductal MR',       'Trimetazidine',                       'TABLET',   60, true,  22.40, 'Servier',        'Cardiovascular', 'RX'),
 ('Detralex',           'Diosmin + Hesperidin',                'TABLET',   30, false, 19.90, 'Servier',        'Cardiovascular', 'OTC'),
 ('Digoxin',            'Digoxin',                             'TABLET',   50, true,   3.30, 'Gedeon Richter', 'Cardiovascular', 'RX'),
 ('Panangin',           'Potassium aspartate + Magnesium aspartate','TABLET',50,false, 6.90, 'Gedeon Richter', 'Cardiovascular', 'OTC'),
 -- Respiratory
 ('Ventolin',           'Salbutamol',                          'INHALER',   1, true,   7.90, 'GSK',            'Respiratory', 'RX'),
 ('Seretide',           'Salmeterol + Fluticasone',            'INHALER',   1, true,  42.60, 'GSK',            'Respiratory', 'RX'),
 ('Foradil',            'Formoterol',                          'INHALER',   1, true,  31.20, 'Novartis',       'Respiratory', 'RX'),
 ('Budesonide-Teva',    'Budesonide',                          'INHALER',   1, true,  24.80, 'Teva',           'Respiratory', 'RX'),
 ('Ipramol',            'Ipratropium + Fenoterol',             'INHALER',   1, true,  18.40, 'Teva',           'Respiratory', 'RX'),
 ('Monkasta',           'Montelukast',                         'TABLET',   28, true,  16.30, 'KRKA',           'Respiratory', 'RX'),
 -- Neurology & psychiatry
 ('Lyrica',             'Pregabalin',                          'CAPSULE',  56, true,  54.90, 'Pfizer',         'Neurology & Psychiatry', 'CTRL'),
 ('Diazepam-Richter',   'Diazepam',                            'TABLET',   20, true,   3.60, 'Gedeon Richter', 'Neurology & Psychiatry', 'CTRL'),
 ('Zoloft',             'Sertraline',                          'TABLET',   28, true,  23.80, 'Pfizer',         'Neurology & Psychiatry', 'RX'),
 ('Escitalopram-Teva',  'Escitalopram',                        'TABLET',   28, true,  14.20, 'Teva',           'Neurology & Psychiatry', 'RX'),
 ('Glycine',            'Glycine',                             'TABLET',   50, false,  1.90, 'Azerfarm',       'Neurology & Psychiatry', 'OTC'),
 ('Valerian Caspian',   'Valerian extract',                    'TABLET',   50, false,  2.60, 'Caspian Pharma', 'Neurology & Psychiatry', 'OTC'),
 ('Piracetam-Azerfarm', 'Piracetam',                           'CAPSULE',  60, true,   4.30, 'Azerfarm',       'Neurology & Psychiatry', 'RX'),
 ('Finlepsin',          'Carbamazepine',                       'TABLET',   50, true,   5.80, 'Teva',           'Neurology & Psychiatry', 'RX'),
 ('Betahistine-Teva',   'Betahistine',                         'TABLET',   30, true,   9.70, 'Teva',           'Neurology & Psychiatry', 'RX'),
 -- Ophthalmics
 ('Xalatan',            'Latanoprost',                         'DROPS',     1, true,  26.80, 'Pfizer',         'Ophthalmics', 'COLD'),
 ('Tobrex',             'Tobramycin',                          'DROPS',     1, true,   8.90, 'Novartis',       'Ophthalmics', 'RX'),
 ('Tobradex',           'Tobramycin + Dexamethasone',          'DROPS',     1, true,  12.40, 'Novartis',       'Ophthalmics', 'RX'),
 ('Systane Ultra',      'Polyethylene glycol 400',             'DROPS',     1, false, 14.60, 'Novartis',       'Ophthalmics', 'OTC'),
 ('Taurine Drops',      'Taurine',                             'DROPS',     1, false,  3.10, 'Azerfarm',       'Ophthalmics', 'OTC'),
 ('Sulfacetamide-Azerfarm','Sulfacetamide',                    'DROPS',     1, false,  1.70, 'Azerfarm',       'Ophthalmics', 'OTC');

-- Barcode: EAN-13 style, 476 = Azerbaijan GS1 prefix, then a running number.
INSERT INTO medication (manufacturer_id, category_id, brand_name, generic_name, dosage_form,
                        pack_size, requires_prescription, unit_price, barcode)
SELECT m.manufacturer_id, c.category_id, s.brand, s.generic, s.form, s.pack, s.rx, s.price,
       '476' || lpad((row_number() OVER (ORDER BY s.cat, s.brand, s.form))::text, 10, '0')
FROM seed_med s
JOIN manufacturer m ON m.name = s.mfr
JOIN category     c ON c.name = s.cat
ORDER BY s.cat, s.brand, s.form;

-- -----------------------------------------------------------------------------
-- 1e. Composition (M:N). Keyed by (brand, form) which is unique in seed_med.
-- active_ingredient rows are taken from the DISTINCT names used here, so the
-- two lists can never disagree.
-- -----------------------------------------------------------------------------
CREATE TEMP TABLE seed_comp (brand TEXT, form TEXT, ingredient TEXT, val NUMERIC, unit TEXT);
INSERT INTO seed_comp VALUES
 ('Panadol','TABLET','Paracetamol',500,'mg'),
 ('Panadol Extra','TABLET','Paracetamol',500,'mg'), ('Panadol Extra','TABLET','Caffeine',65,'mg'),
 ('Panadol Baby','SYRUP','Paracetamol',120,'mg'),
 ('Ibuprofen-Azerfarm','TABLET','Ibuprofen',200,'mg'),
 ('Ibuprofen Forte','TABLET','Ibuprofen',400,'mg'),
 ('Aspirin','TABLET','Acetylsalicylic acid',500,'mg'),
 ('Citramon','TABLET','Acetylsalicylic acid',240,'mg'), ('Citramon','TABLET','Paracetamol',180,'mg'), ('Citramon','TABLET','Caffeine',30,'mg'),
 ('Analgin','TABLET','Metamizole',500,'mg'),
 ('Diclofenac Gel','CREAM','Diclofenac',1,'%'),
 ('Voltaren Emulgel','CREAM','Diclofenac',1.16,'%'),
 ('Nimesulide-Teva','TABLET','Nimesulide',100,'mg'),
 ('Ketonal','CAPSULE','Ketoprofen',50,'mg'),
 ('Dexalgin','TABLET','Dexketoprofen',25,'mg'),
 ('Tramadol-Teva','CAPSULE','Tramadol',50,'mg'),
 ('Pentalgin Plus','TABLET','Paracetamol',300,'mg'), ('Pentalgin Plus','TABLET','Codeine',8,'mg'), ('Pentalgin Plus','TABLET','Caffeine',50,'mg'),
 ('Augmentin','TABLET','Amoxicillin',875,'mg'), ('Augmentin','TABLET','Clavulanic acid',125,'mg'),
 ('Augmentin','SYRUP','Amoxicillin',400,'mg'), ('Augmentin','SYRUP','Clavulanic acid',57,'mg'),
 ('Amoxil','CAPSULE','Amoxicillin',500,'mg'),
 ('Amoxicillin-Azerfarm','CAPSULE','Amoxicillin',250,'mg'),
 ('Sumamed','TABLET','Azithromycin',500,'mg'),
 ('Azibiot','CAPSULE','Azithromycin',250,'mg'),
 ('Ciprinol','TABLET','Ciprofloxacin',500,'mg'),
 ('Fromilid','TABLET','Clarithromycin',500,'mg'),
 ('Cefix','CAPSULE','Cefixime',400,'mg'),
 ('Ceftriaxone-Teva','INJECTION','Ceftriaxone',1,'g'),
 ('Doxycycline-Azerfarm','CAPSULE','Doxycycline',100,'mg'),
 ('Metronidazole-Caspian','TABLET','Metronidazole',250,'mg'),
 ('Tavanic','TABLET','Levofloxacin',500,'mg'),
 ('Biseptol','TABLET','Sulfamethoxazole',400,'mg'), ('Biseptol','TABLET','Trimethoprim',80,'mg'),
 ('Furadonin','TABLET','Nitrofurantoin',100,'mg'),
 ('Diflucan','CAPSULE','Fluconazole',150,'mg'),
 ('Zovirax','TABLET','Acyclovir',200,'mg'),
 ('Bisoprolol-Teva','TABLET','Bisoprolol',5,'mg'),
 ('Enap','TABLET','Enalapril',10,'mg'),
 ('Lorista','TABLET','Losartan',50,'mg'),
 ('Lorista H','TABLET','Losartan',50,'mg'), ('Lorista H','TABLET','Hydrochlorothiazide',12.5,'mg'),
 ('Amlodipine-Azerfarm','TABLET','Amlodipine',5,'mg'),
 ('Norvasc','TABLET','Amlodipine',10,'mg'),
 ('Prestarium','TABLET','Perindopril',5,'mg'),
 ('Noliprel','TABLET','Perindopril',2.5,'mg'), ('Noliprel','TABLET','Indapamide',0.625,'mg'),
 ('Prestance','TABLET','Perindopril',5,'mg'), ('Prestance','TABLET','Amlodipine',5,'mg'),
 ('Arifon Retard','TABLET','Indapamide',1.5,'mg'),
 ('Diovan','TABLET','Valsartan',80,'mg'),
 ('Exforge','TABLET','Amlodipine',5,'mg'), ('Exforge','TABLET','Valsartan',160,'mg'),
 ('Hypothiazid','TABLET','Hydrochlorothiazide',25,'mg'),
 ('Moxonidine-Teva','TABLET','Moxonidine',0.4,'mg'),
 ('Captopril-Azerfarm','TABLET','Captopril',25,'mg'),
 ('Egilok','TABLET','Metoprolol',50,'mg'),
 ('Siofor','TABLET','Metformin',850,'mg'),
 ('Metformin-Teva','TABLET','Metformin',1000,'mg'),
 ('Diabeton MR','TABLET','Gliclazide',60,'mg'),
 ('Amaryl','TABLET','Glimepiride',2,'mg'),
 ('Galvus Met','TABLET','Vildagliptin',50,'mg'), ('Galvus Met','TABLET','Metformin',1000,'mg'),
 ('NovoRapid FlexPen','INJECTION','Insulin aspart',100,'IU'),
 ('Levemir FlexPen','INJECTION','Insulin detemir',100,'IU'),
 ('Lantus SoloStar','INJECTION','Insulin glargine',100,'IU'),
 ('Apidra SoloStar','INJECTION','Insulin glulisine',100,'IU'),
 ('Actrapid','INJECTION','Insulin human',100,'IU'),
 ('Victoza','INJECTION','Liraglutide',6,'mg'),
 ('Vitamin C 500','TABLET','Ascorbic acid',500,'mg'),
 ('Multivit Caspian','TABLET','Retinol',5000,'IU'), ('Multivit Caspian','TABLET','Ascorbic acid',60,'mg'),
 ('Multivit Caspian','TABLET','Cholecalciferol',400,'IU'), ('Multivit Caspian','TABLET','Thiamine',1.5,'mg'),
 ('Multivit Caspian','TABLET','Pyridoxine',2,'mg'),
 ('Vitamin D3 Drops','DROPS','Cholecalciferol',15000,'IU'),
 ('D3 Forte','CAPSULE','Cholecalciferol',2000,'IU'),
 ('Calcium D3 Caspian','TABLET','Calcium carbonate',1250,'mg'), ('Calcium D3 Caspian','TABLET','Cholecalciferol',200,'IU'),
 ('Magne B6','TABLET','Magnesium lactate',470,'mg'), ('Magne B6','TABLET','Pyridoxine',5,'mg'),
 ('Supradyn','TABLET','Ascorbic acid',180,'mg'), ('Supradyn','TABLET','Retinol',2667,'IU'),
 ('Supradyn','TABLET','Cholecalciferol',200,'IU'), ('Supradyn','TABLET','Zinc',5,'mg'),
 ('Omega-3 Forte','CAPSULE','Omega-3 fatty acids',1000,'mg'),
 ('Folic Acid','TABLET','Folic acid',1,'mg'),
 ('Sorbifer Durules','TABLET','Ferrous sulfate',320,'mg'), ('Sorbifer Durules','TABLET','Ascorbic acid',60,'mg'),
 ('B-Complex Caspian','TABLET','Thiamine',100,'mg'), ('B-Complex Caspian','TABLET','Pyridoxine',200,'mg'),
 ('B-Complex Caspian','TABLET','Cyanocobalamin',200,'mcg'),
 ('ACC','TABLET','Acetylcysteine',200,'mg'),
 ('Lazolvan','SYRUP','Ambroxol',30,'mg'),
 ('Lazolvan','TABLET','Ambroxol',30,'mg'),
 ('Bromhexine','TABLET','Bromhexine',8,'mg'),
 ('Coldrex','TABLET','Paracetamol',500,'mg'), ('Coldrex','TABLET','Phenylephrine',5,'mg'),
 ('Coldrex','TABLET','Caffeine',25,'mg'), ('Coldrex','TABLET','Ascorbic acid',30,'mg'),
 ('Herbion','SYRUP','Ivy leaf extract',7,'mg'),
 ('Septolete','TABLET','Benzalkonium chloride',1,'mg'), ('Septolete','TABLET','Menthol',1.2,'mg'),
 ('Otrivin','DROPS','Xylometazoline',0.1,'%'),
 ('Xylometazoline-Azerfarm','DROPS','Xylometazoline',0.05,'%'),
 ('Robitussin','SYRUP','Dextromethorphan',10,'mg'),
 ('Omeprazole-Teva','CAPSULE','Omeprazole',20,'mg'),
 ('Emanera','CAPSULE','Esomeprazole',40,'mg'),
 ('Nolpaza','TABLET','Pantoprazole',40,'mg'),
 ('Mezym Forte','TABLET','Pancreatin',3500,'IU'),
 ('Loperamide-Azerfarm','CAPSULE','Loperamide',2,'mg'),
 ('Lactulose Caspian','SYRUP','Lactulose',667,'mg'),
 ('Domperidone-Teva','TABLET','Domperidone',10,'mg'),
 ('Maalox','TABLET','Aluminium hydroxide',400,'mg'), ('Maalox','TABLET','Magnesium hydroxide',400,'mg'),
 ('Espumisan','CAPSULE','Simeticone',40,'mg'),
 ('Buscopan','TABLET','Hyoscine butylbromide',10,'mg'),
 ('No-Spa','TABLET','Drotaverine',40,'mg'),
 ('Ursodiol-Teva','CAPSULE','Ursodeoxycholic acid',250,'mg'),
 ('Suprastin','TABLET','Chloropyramine',25,'mg'),
 ('Cetirizine-Teva','TABLET','Cetirizine',10,'mg'),
 ('Claritin','TABLET','Loratadine',10,'mg'),
 ('Dasselta','TABLET','Desloratadine',5,'mg'),
 ('Telfast','TABLET','Fexofenadine',180,'mg'),
 ('Fenistil','DROPS','Dimetindene',1,'mg'),
 ('Fenistil','CREAM','Dimetindene',0.1,'%'),
 ('Bepanthen','CREAM','Dexpanthenol',5,'%'),
 ('Clotrimazole-Azerfarm','CREAM','Clotrimazole',1,'%'),
 ('Betaderm GK','CREAM','Betamethasone',0.05,'%'), ('Betaderm GK','CREAM','Clotrimazole',1,'%'), ('Betaderm GK','CREAM','Gentamicin',0.1,'%'),
 ('Advantan','CREAM','Methylprednisolone aceponate',0.1,'%'),
 ('Fusiderm','CREAM','Fusidic acid',2,'%'),
 ('Zovirax','CREAM','Acyclovir',5,'%'),
 ('Levomekol','CREAM','Chloramphenicol',0.75,'%'), ('Levomekol','CREAM','Methyluracil',4,'%'),
 ('Aspirin Cardio','TABLET','Acetylsalicylic acid',100,'mg'),
 ('Cardiomag','TABLET','Acetylsalicylic acid',75,'mg'), ('Cardiomag','TABLET','Magnesium hydroxide',15.2,'mg'),
 ('Atoris','TABLET','Atorvastatin',20,'mg'),
 ('Lipitor','TABLET','Atorvastatin',40,'mg'),
 ('Roxera','TABLET','Rosuvastatin',10,'mg'),
 ('Clopidogrel-Teva','TABLET','Clopidogrel',75,'mg'),
 ('Plavix','TABLET','Clopidogrel',75,'mg'),
 ('Xarelto','TABLET','Rivaroxaban',20,'mg'),
 ('Eliquis','TABLET','Apixaban',5,'mg'),
 ('Warfarin-Azerfarm','TABLET','Warfarin',2.5,'mg'),
 ('Preductal MR','TABLET','Trimetazidine',35,'mg'),
 ('Detralex','TABLET','Diosmin',450,'mg'), ('Detralex','TABLET','Hesperidin',50,'mg'),
 ('Digoxin','TABLET','Digoxin',0.25,'mg'),
 ('Panangin','TABLET','Potassium aspartate',158,'mg'), ('Panangin','TABLET','Magnesium aspartate',140,'mg'),
 ('Ventolin','INHALER','Salbutamol',100,'mcg'),
 ('Seretide','INHALER','Salmeterol',25,'mcg'), ('Seretide','INHALER','Fluticasone',250,'mcg'),
 ('Foradil','INHALER','Formoterol',12,'mcg'),
 ('Budesonide-Teva','INHALER','Budesonide',200,'mcg'),
 ('Ipramol','INHALER','Ipratropium',20,'mcg'), ('Ipramol','INHALER','Fenoterol',50,'mcg'),
 ('Monkasta','TABLET','Montelukast',10,'mg'),
 ('Lyrica','CAPSULE','Pregabalin',75,'mg'),
 ('Diazepam-Richter','TABLET','Diazepam',5,'mg'),
 ('Zoloft','TABLET','Sertraline',50,'mg'),
 ('Escitalopram-Teva','TABLET','Escitalopram',10,'mg'),
 ('Glycine','TABLET','Glycine',100,'mg'),
 ('Valerian Caspian','TABLET','Valerian extract',20,'mg'),
 ('Piracetam-Azerfarm','CAPSULE','Piracetam',400,'mg'),
 ('Finlepsin','TABLET','Carbamazepine',200,'mg'),
 ('Betahistine-Teva','TABLET','Betahistine',24,'mg'),
 ('Xalatan','DROPS','Latanoprost',0.005,'%'),
 ('Tobrex','DROPS','Tobramycin',0.3,'%'),
 ('Tobradex','DROPS','Tobramycin',0.3,'%'), ('Tobradex','DROPS','Dexamethasone',0.1,'%'),
 ('Systane Ultra','DROPS','Polyethylene glycol 400',0.4,'%'),
 ('Taurine Drops','DROPS','Taurine',4,'%'),
 ('Sulfacetamide-Azerfarm','DROPS','Sulfacetamide',20,'%');

INSERT INTO active_ingredient (name)
SELECT DISTINCT ingredient FROM seed_comp ORDER BY ingredient;

INSERT INTO medication_ingredient (medication_id, ingredient_id, strength_value, strength_unit)
SELECT m.medication_id, ai.ingredient_id, sc.val, sc.unit
FROM seed_comp sc
JOIN medication m         ON m.brand_name = sc.brand AND m.dosage_form = sc.form
JOIN active_ingredient ai ON ai.name = sc.ingredient;

-- -----------------------------------------------------------------------------
-- 2a. Customers (~300 generated + 5 employees who are also customers).
-- Azerbaijani surnames take -ov/-ev for men and -ova/-eva for women, so we
-- store the male form and append 'a' for women.
-- -----------------------------------------------------------------------------
CREATE TEMP TABLE seed_names AS
SELECT ARRAY['Əli','Hüseyn','Murad','Rauf','Elçin','Vüqar','Taleh','Ruslan','Səməd','Kənan',
             'Fuad','Ceyhun','Nicat','Ayxan','Zaur','Elşən','Mahir','Rövşən','Tofiq','İlqar'] AS male,
       ARRAY['Aygün','Sevinc','Nərgiz','Gülnar','Arzu','Türkan','Zəhra','Məlahət','Sevda','Ləman',
             'Kəmalə','Aytən','Nurlana','Rəna','Zərifə','Ülkər','Gülşən','Sona','Aidə','Nailə'] AS female,
       ARRAY['Məmmədov','Əliyev','Həsənov','Hüseynov','Quliyev','İsmayılov','Rzayev','Kərimov','Abbasov','Babayev',
             'Cəfərov','Qasımov','Bağırov','Əhmədov','Sadıqov','Hacıyev','Zeynalov','Novruzov','Vəliyev','Qurbanov',
             'Orucov','Rüstəmov','Kazımov','Səfərov','Paşayev','Nəsirov','Mustafayev','Allahverdiyev','Süleymanov','Tağıyev'] AS surname;

INSERT INTO person (first_name, last_name, date_of_birth, phone, email, created_at)
SELECT CASE WHEN g.is_female THEN n.female[1 + floor(random() * 20)::int]
                             ELSE n.male[1 + floor(random() * 20)::int] END,
       n.surname[1 + floor(random() * 30)::int] || CASE WHEN g.is_female THEN 'a' ELSE '' END,
       DATE '1945-01-01' + floor(random() * 22000)::int,                    -- born 1945..2005
       '+99450' || (3000000 + g.i * 37)::text,                              -- unique by construction
       CASE WHEN random() < 0.6 THEN 'customer' || lpad(g.i::text, 4, '0') || '@mail.az' END,
       now() - (floor(random() * 900) || ' days')::interval
FROM (SELECT i, random() < 0.55 AS is_female FROM generate_series(1, 300) AS i) g
CROSS JOIN seed_names n
ORDER BY g.i;

-- Every person who is not an employee becomes a customer (90 % with a home branch,
-- weighted toward the busier Baku branches).
INSERT INTO customer (person_id, loyalty_card_no, home_branch_id, registered_at)
SELECT p.person_id,
       'LC' || lpad(p.person_id::text, 7, '0'),
       CASE WHEN r < 0.40 THEN 1 WHEN r < 0.72 THEN 2 WHEN r < 0.90 THEN 3 END,
       p.created_at
FROM (SELECT person_id, created_at, random() AS r FROM person
      WHERE person_id NOT IN (SELECT person_id FROM employee) ORDER BY person_id) p;

-- Overlapping specialization: 5 employees are ALSO customers (same person_id).
INSERT INTO customer (person_id, loyalty_card_no, home_branch_id, registered_at)
SELECT e.person_id, 'LC' || lpad(e.person_id::text, 7, '0'), e.branch_id, now() - INTERVAL '1 year'
FROM employee e
WHERE e.person_id IN (SELECT person_id FROM person WHERE phone IN
      ('+994552100004','+994552100008','+994552100013','+994552100021','+994552100029'));

-- -----------------------------------------------------------------------------
-- 2b. Prescribers (40 doctors at Baku / Ganja clinics)
-- -----------------------------------------------------------------------------
INSERT INTO prescriber (full_name, license_number, specialty, clinic_name)
SELECT 'Dr. ' || CASE WHEN random() < 0.5 THEN n.female[1 + floor(random() * 20)::int] || ' ' ||
                                               n.surname[1 + floor(random() * 30)::int] || 'a'
                      ELSE n.male[1 + floor(random() * 20)::int] || ' ' ||
                           n.surname[1 + floor(random() * 30)::int] END,
       'AZ-MD-' || lpad((20000 + i * 41)::text, 6, '0'),
       (ARRAY['General Practice','Cardiology','Endocrinology','Pediatrics','Pulmonology',
              'Dermatology','Neurology','Psychiatry','Ophthalmology','Gastroenterology'])[1 + (i % 10)],
       (ARRAY['Nizami District Polyclinic No.3','Yasamal Family Health Center','Baku City Clinical Hospital No.5',
              'Narimanov Medical Center','Sabail Diagnostic Clinic','Khatai Children''s Polyclinic',
              'Ganja City Hospital No.1','Ganja Regional Diagnostic Center','Kapaz Family Clinic',
              'Absheron Cardiology Center'])[1 + floor(random() * 10)::int]
FROM generate_series(1, 40) AS i CROSS JOIN seed_names n;

-- -----------------------------------------------------------------------------
-- 2c. Shelves: 12 per branch across all four zones.
--   A-01..A-05 OTC_FRONT, B-01..B-04 BEHIND_COUNTER, C-01..C-02 COLD_STORAGE, D-01 CONTROLLED
-- -----------------------------------------------------------------------------
INSERT INTO shelf (branch_id, shelf_code, zone)
SELECT b.branch_id, z.prefix || '-' || lpad(n::text, 2, '0'), z.zone
FROM branch b
CROSS JOIN (VALUES ('A','OTC_FRONT',5), ('B','BEHIND_COUNTER',4),
                   ('C','COLD_STORAGE',2), ('D','CONTROLLED',1)) AS z(prefix, zone, cnt)
CROSS JOIN LATERAL generate_series(1, z.cnt) AS n
ORDER BY b.branch_id, z.prefix, n;

-- Shelf ids per (branch, zone) as arrays so we can pick one at random.
CREATE TEMP TABLE seed_shelves AS
SELECT branch_id, zone, array_agg(shelf_id ORDER BY shelf_id) AS ids
FROM shelf GROUP BY branch_id, zone;

-- Zone each medication must go to (from the seed hint).
CREATE TEMP TABLE seed_med_zone AS
SELECT m.medication_id, m.unit_price,
       CASE s.store WHEN 'OTC'  THEN 'OTC_FRONT'
                    WHEN 'RX'   THEN 'BEHIND_COUNTER'
                    WHEN 'COLD' THEN 'COLD_STORAGE'
                    WHEN 'CTRL' THEN 'CONTROLLED' END AS zone
FROM medication m JOIN seed_med s ON s.brand = m.brand_name AND s.form = m.dosage_form;

-- -----------------------------------------------------------------------------
-- 3. Batches: for every branch × medication up to 3 lots, received about
--    19, 10 and 2 months ago. Shelf life 12–36 months, so the oldest lots are
--    often expired or expiring soon. quantity_received is a placeholder (1)
--    — it is reconciled in step 7 from what was actually sold.
--    ~15 % of OTC lots sit BEHIND_COUNTER instead of the front (allowed);
--    Rx lots never go to OTC_FRONT (rule 6).
-- -----------------------------------------------------------------------------
CREATE TEMP TABLE seed_batch AS
SELECT b.branch_id, mz.medication_id, mz.unit_price, k AS lot_no,
       CASE WHEN mz.zone = 'OTC_FRONT' AND random() < 0.15 THEN 'BEHIND_COUNTER' ELSE mz.zone END AS zone,
       CURRENT_DATE - (CASE k WHEN 1 THEN 560 WHEN 2 THEN 290 ELSE 45 END + floor(random() * 30)::int) AS received_date,
       (ARRAY[12, 18, 24, 24, 36])[1 + floor(random() * 5)::int]                                     AS shelf_life_months,
       floor(random() * 120)::int                                                                    AS mfg_days_before_receipt,
       1 + floor(random() * 8)::int                                                                  AS supplier_id,
       random()                                                                                      AS keep
FROM branch b
CROSS JOIN seed_med_zone mz
CROSS JOIN generate_series(1, 3) AS k;

-- Drop ~8 % of lots so not every product is stocked everywhere
-- (this creates "never sold at this branch" cases for the LEFT JOIN queries).
DELETE FROM seed_batch WHERE keep < 0.08;

INSERT INTO inventory_batch (branch_id, medication_id, supplier_id, shelf_id, batch_number,
                             manufacture_date, expiry_date, received_date,
                             quantity_received, quantity_on_hand, unit_cost)
SELECT sb.branch_id, sb.medication_id, sb.supplier_id,
       sh.ids[1 + floor(random() * array_length(sh.ids, 1))::int],
       upper(substr(md5(random()::text), 1, 2)) || lpad(floor(random() * 1000000)::text, 6, '0'),
       sb.received_date - sb.mfg_days_before_receipt,
       (sb.received_date - sb.mfg_days_before_receipt) + make_interval(months => sb.shelf_life_months),
       sb.received_date,
       1, 1,                                         -- placeholders, reconciled in step 7
       round(sb.unit_price * (0.55 + random() * 0.15)::numeric, 2)   -- cost = 55–70 % of list price
FROM seed_batch sb
JOIN seed_shelves sh ON sh.branch_id = sb.branch_id AND sh.zone = sb.zone
ORDER BY sb.branch_id, sb.medication_id, sb.lot_no;

-- -----------------------------------------------------------------------------
-- 4. Stock transfers: 8 lots moved between branches. The destination lot is a
--    new batch with the SAME batch_number and medication at the target branch,
--    on a shelf of the same zone (exactly what sp_transfer_stock does live).
-- -----------------------------------------------------------------------------
CREATE TEMP TABLE seed_transfer AS
SELECT ib.batch_id AS source_batch_id, ib.branch_id AS from_branch_id,
       CASE WHEN ib.branch_id = 3 THEN 1 ELSE ib.branch_id + 1 END AS to_branch_id,
       ib.medication_id, ib.supplier_id, ib.batch_number, ib.manufacture_date, ib.expiry_date,
       ib.unit_cost, s.zone,
       (ib.received_date + 20 + floor(random() * 30)::int) AS transfer_date,
       (10 + floor(random() * 20)::int) AS qty,
       row_number() OVER (ORDER BY ib.batch_id) AS n
FROM inventory_batch ib
JOIN shelf s ON s.shelf_id = ib.shelf_id
WHERE ib.batch_id IN (SELECT batch_id FROM inventory_batch
                      WHERE expiry_date > CURRENT_DATE + 200 AND received_date < CURRENT_DATE - 200
                      ORDER BY batch_id LIMIT 8 OFFSET 40);

-- Destination batches (received at the target branch on the transfer date).
INSERT INTO inventory_batch (branch_id, medication_id, supplier_id, shelf_id, batch_number,
                             manufacture_date, expiry_date, received_date,
                             quantity_received, quantity_on_hand, unit_cost)
SELECT t.to_branch_id, t.medication_id, t.supplier_id, sh.ids[1], t.batch_number,
       t.manufacture_date, t.expiry_date, t.transfer_date, t.qty, t.qty, t.unit_cost
FROM seed_transfer t
JOIN seed_shelves sh ON sh.branch_id = t.to_branch_id AND sh.zone = t.zone
ORDER BY t.n;

-- Transfer records; done by the source branch's manager (or an admin for every 3rd).
INSERT INTO stock_transfer (from_branch_id, to_branch_id, source_batch_id, destination_batch_id,
                            quantity, transferred_by, transferred_at)
SELECT t.from_branch_id, t.to_branch_id, t.source_batch_id, d.batch_id, t.qty,
       CASE WHEN t.n % 3 = 0 THEN (SELECT min(person_id) FROM employee WHERE job_title = 'ADMIN')
            ELSE (SELECT manager_id FROM branch WHERE branch_id = t.from_branch_id) END,
       t.transfer_date + TIME '11:30'
FROM seed_transfer t
JOIN inventory_batch d ON d.branch_id = t.to_branch_id AND d.medication_id = t.medication_id
                      AND d.batch_number = t.batch_number
ORDER BY t.n;

-- -----------------------------------------------------------------------------
-- 5. Prescriptions (~600) and their items (1–3 distinct Rx medications each).
-- Explicit ids (OVERRIDING SYSTEM VALUE) let the generator link items to
-- headers without a lookup; the identity sequence is advanced afterwards.
-- ~4 % cancelled. Validity 30 / 60 / 90 days.
-- -----------------------------------------------------------------------------
CREATE TEMP TABLE seed_rx_meds AS
SELECT array_agg(medication_id ORDER BY medication_id) AS ids
FROM medication WHERE requires_prescription;

CREATE TEMP TABLE seed_customers AS
SELECT array_agg(person_id ORDER BY person_id) AS ids FROM customer;

INSERT INTO prescription (prescription_id, customer_id, prescriber_id, issue_date, valid_until, is_cancelled)
OVERRIDING SYSTEM VALUE
SELECT g.i, c.ids[1 + floor(random() * array_length(c.ids, 1))::int],
       1 + floor(random() * 40)::int,
       g.d, g.d + (ARRAY[30, 60, 90])[1 + floor(random() * 3)::int],
       random() < 0.04
-- The random issue date is generated per row inside this subquery. (Careful: an
-- uncorrelated LATERAL (SELECT random()) would be evaluated only ONCE.)
FROM (SELECT i, CURRENT_DATE - floor(random() * 540)::int AS d
      FROM generate_series(1, 600) AS i) g
CROSS JOIN seed_customers c;
SELECT setval(pg_get_serial_sequence('pharmacy.prescription', 'prescription_id'),
              (SELECT max(prescription_id) FROM prescription));

INSERT INTO prescription_item (prescription_id, medication_id, quantity_prescribed, dosage_instructions)
SELECT DISTINCT ON (x.prescription_id, x.medication_id)
       x.prescription_id, x.medication_id, x.qty, x.instr
FROM (
    SELECT p.prescription_id,
           r.ids[1 + floor(random() * array_length(r.ids, 1))::int] AS medication_id,
           1 + floor(random() * 4)::int AS qty,
           (ARRAY['1 tablet twice daily after meals','1 tablet once daily in the morning',
                  'Use as directed by physician','1 capsule three times daily for 7 days',
                  '2 puffs when needed, max 8 per day','Inject subcutaneously per glucose readings',
                  '1 drop in each eye at bedtime','Apply thin layer twice daily'])[1 + floor(random() * 8)::int] AS instr
    FROM prescription p
    CROSS JOIN seed_rx_meds r
    CROSS JOIN LATERAL generate_series(1, 1 + floor(random() * 3)::int + (p.prescription_id * 0)) AS k
) x
ORDER BY x.prescription_id, x.medication_id;

-- -----------------------------------------------------------------------------
-- 6. Sales. Helper arrays: who can sell at each branch, which customers
--    call each branch home, which medications are OTC (popularity-weighted).
-- -----------------------------------------------------------------------------
CREATE TEMP TABLE seed_sellers AS
SELECT branch_id,
       array_agg(person_id ORDER BY person_id)                                          AS all_staff,
       array_agg(person_id ORDER BY person_id) FILTER (WHERE job_title = 'PHARMACIST') AS pharmacists
FROM employee
WHERE branch_id IS NOT NULL AND job_title IN ('PHARMACIST','CASHIER','MANAGER')
GROUP BY branch_id;

CREATE TEMP TABLE seed_home_customers AS
SELECT home_branch_id AS branch_id, array_agg(person_id ORDER BY person_id) AS ids
FROM customer WHERE home_branch_id IS NOT NULL GROUP BY home_branch_id;

-- OTC medications ordered by a random "popularity" so that random()^2 picks
-- a few products very often (realistic best-sellers) and many rarely.
CREATE TEMP TABLE seed_otc AS
SELECT array_agg(medication_id ORDER BY pop) AS ids
FROM (SELECT medication_id, random() AS pop FROM medication WHERE NOT requires_prescription) x;

CREATE TEMP TABLE seed_admins AS
SELECT array_agg(person_id ORDER BY person_id) AS ids FROM employee WHERE job_title = 'ADMIN';

-- 6a. OTC sale headers: 40,000 receipts over the last 18 months (548 days),
--     opening hours 09:00–21:00. Branch mix 40 / 35 / 25 %.
CREATE TEMP TABLE seed_sale AS
SELECT i AS sale_id, br AS branch_id,
       CASE WHEN i % 1300 = 0 THEN adm.ids[1 + (i / 1300) % 2]                         -- ~30 admin sales
            ELSE s.all_staff[1 + floor(random() * array_length(s.all_staff, 1))::int] END AS employee_id,
       CASE WHEN rc < 0.45 THEN hc.ids[1 + floor(random() * array_length(hc.ids, 1))::int]  -- regular at home branch
            WHEN rc < 0.55 THEN c.ids[1 + floor(random() * array_length(c.ids, 1))::int]    -- any registered customer
            END AS customer_id,                                                              -- else walk-in (NULL)
       (CURRENT_DATE - 1 - floor(random() * 548)::int) + TIME '09:00'
           + floor(random() * 720) * INTERVAL '1 minute' AS sale_time,
       rp AS pay_r
FROM (SELECT i, random() AS rb, random() AS rc, random() AS rp FROM generate_series(1, 40000) AS i) g
CROSS JOIN LATERAL (SELECT CASE WHEN g.rb < 0.40 THEN 1 WHEN g.rb < 0.75 THEN 2 ELSE 3 END AS br) bb
JOIN seed_sellers s         ON s.branch_id = bb.br
JOIN seed_home_customers hc ON hc.branch_id = bb.br
CROSS JOIN seed_customers c
CROSS JOIN seed_admins adm;

-- 6b. OTC lines: 1–4 per receipt (avg ≈ 2.5). Each line picks a product and then
--     a batch of that product AT THE SAME BRANCH that was already received and
--     not yet expired on the sale date (rules 1–2). Lines with no eligible batch
--     are dropped (= product was out of stock that day).
CREATE INDEX seed_ib_lookup ON inventory_batch (branch_id, medication_id);
ANALYZE inventory_batch;

CREATE TEMP TABLE seed_line AS
SELECT s.sale_id, s.branch_id, s.sale_time, s.customer_id, l.medication_id, l.qty
FROM seed_sale s
CROSS JOIN LATERAL (
    SELECT o.ids[1 + floor(array_length(o.ids, 1) * power(random(), 2))::int] AS medication_id,
           CASE WHEN random() < 0.72 THEN 1 WHEN random() < 0.75 THEN 2 ELSE 3 END AS qty
    FROM seed_otc o, generate_series(1, 1 + floor(random() * 4)::int + (s.sale_id * 0)) AS k
) l;

CREATE TEMP TABLE seed_line_batch AS
SELECT ln.sale_id, b.batch_id, ln.medication_id, ln.sale_time, ln.customer_id, ln.qty
FROM seed_line ln
CROSS JOIN LATERAL (
    SELECT ib.batch_id
    FROM inventory_batch ib
    WHERE ib.branch_id = ln.branch_id
      AND ib.medication_id = ln.medication_id
      AND ib.received_date <= ln.sale_time::date
      AND ib.expiry_date   >= ln.sale_time::date
    ORDER BY ib.expiry_date      -- FEFO: sell the lot that expires first
    LIMIT 1
) b;

-- 6c. Prescription fills. For each non-cancelled prescription: fill #1 a few
--     days after issue (85 % of prescriptions), fill #2 about a month later
--     for items not fully dispensed (60 %). A fill is one receipt by a
--     PHARMACIST at the customer's home branch (or Nizami if none). Only
--     fills that fall inside the validity window and before today happen.
CREATE TEMP TABLE seed_fill AS
WITH rx AS (
    SELECT p.prescription_id, p.customer_id, p.issue_date, p.valid_until,
           COALESCE(c.home_branch_id, 1) AS branch_id,
           random() AS r1, random() AS r2,
           p.issue_date + floor(random() * 5)::int        AS d1,
           p.issue_date + 25 + floor(random() * 10)::int  AS d2
    FROM prescription p JOIN customer c ON c.person_id = p.customer_id
    WHERE NOT p.is_cancelled
)
SELECT prescription_id, customer_id, branch_id, 1 AS fill_no, d1 AS fill_date
FROM rx WHERE r1 < 0.85 AND d1 <= valid_until AND d1 < CURRENT_DATE
UNION ALL
SELECT prescription_id, customer_id, branch_id, 2, d2
FROM rx WHERE r1 < 0.85 AND r2 < 0.60 AND d2 <= valid_until AND d2 < CURRENT_DATE;

-- Fill quantities: fill #1 dispenses everything if ≤ 2 packs, otherwise half
-- (rounded up); fill #2 dispenses the remainder. So the total never exceeds
-- quantity_prescribed (rule 4).
CREATE TEMP TABLE seed_fill_line AS
SELECT f.prescription_id, f.customer_id, f.branch_id, f.fill_no, f.fill_date,
       pi.prescription_item_id, pi.medication_id,
       CASE WHEN f.fill_no = 1 THEN CASE WHEN pi.quantity_prescribed <= 2 THEN pi.quantity_prescribed
                                         ELSE ceil(pi.quantity_prescribed / 2.0)::int END
            ELSE CASE WHEN pi.quantity_prescribed <= 2 THEN 0
                      ELSE pi.quantity_prescribed - ceil(pi.quantity_prescribed / 2.0)::int END
       END AS qty
FROM seed_fill f
JOIN prescription_item pi ON pi.prescription_id = f.prescription_id;
DELETE FROM seed_fill_line WHERE qty <= 0;   -- fill #2 has nothing left for small items

-- Give every fill receipt a sale_id after the 40,000 OTC receipts.
CREATE TEMP TABLE seed_fill_sale AS
SELECT 40000 + row_number() OVER (ORDER BY prescription_id, fill_no) AS sale_id,
       prescription_id, fill_no, customer_id, branch_id,
       fill_date + TIME '10:00' + floor(random() * 600) * INTERVAL '1 minute' AS sale_time
FROM (SELECT DISTINCT prescription_id, fill_no, customer_id, branch_id, fill_date FROM seed_fill_line) x;

CREATE TEMP TABLE seed_fill_line_batch AS
SELECT fs.sale_id, b.batch_id, fl.medication_id, fs.sale_time, fl.qty, fl.prescription_item_id
FROM seed_fill_line fl
JOIN seed_fill_sale fs ON fs.prescription_id = fl.prescription_id AND fs.fill_no = fl.fill_no
CROSS JOIN LATERAL (
    SELECT ib.batch_id FROM inventory_batch ib
    WHERE ib.branch_id = fs.branch_id AND ib.medication_id = fl.medication_id
      AND ib.received_date <= fs.sale_time::date AND ib.expiry_date >= fs.sale_time::date
    ORDER BY ib.expiry_date LIMIT 1
) b;

-- 6d. Write sale headers (only receipts that ended up with at least one line).
INSERT INTO sale (sale_id, branch_id, employee_id, customer_id, sale_time, payment_method)
OVERRIDING SYSTEM VALUE
SELECT s.sale_id, s.branch_id, s.employee_id, s.customer_id, s.sale_time,
       CASE WHEN s.pay_r < 0.50 THEN 'CASH' ELSE 'CARD' END
FROM seed_sale s
WHERE EXISTS (SELECT 1 FROM seed_line_batch lb WHERE lb.sale_id = s.sale_id)
UNION ALL
SELECT fs.sale_id, fs.branch_id,
       ss.pharmacists[1 + floor(random() * array_length(ss.pharmacists, 1))::int],
       fs.customer_id, fs.sale_time,
       (ARRAY['INSURANCE','INSURANCE','CARD','CASH'])[1 + floor(random() * 4)::int]
FROM seed_fill_sale fs
JOIN seed_sellers ss ON ss.branch_id = fs.branch_id
WHERE EXISTS (SELECT 1 FROM seed_fill_line_batch lb WHERE lb.sale_id = fs.sale_id)
ORDER BY 1;
SELECT setval(pg_get_serial_sequence('pharmacy.sale', 'sale_id'), (SELECT max(sale_id) FROM sale));

-- 6e. Write sale lines.
--   unit_price  = list price snapshot. Prices rose ~7 % a year ago, so lines
--                 older than 12 months carry the old (lower) price — this is
--                 exactly why the price is stored on the line.
--   discount    = per-unit; ~30 % of loyalty-customer lines, ~4 % of walk-ins,
--                 5 / 10 / 15 % of the list price (≈ 20 % of all lines).
--   Duplicate (sale, batch) pairs are merged by summing quantity (UNIQUE rule).
INSERT INTO sale_item (sale_id, batch_id, quantity, unit_price, discount_amount, prescription_item_id)
SELECT x.sale_id, x.batch_id, x.quantity, x.list_price,
       CASE WHEN random() < CASE WHEN x.customer_id IS NOT NULL THEN 0.30 ELSE 0.04 END
            THEN round(x.list_price * (ARRAY[0.05, 0.10, 0.15])[1 + floor(random() * 3)::int], 2)
            ELSE 0 END,
       NULL
FROM (
    SELECT lb.sale_id, lb.batch_id, lb.customer_id, sum(lb.qty)::int AS quantity,
           CASE WHEN lb.sale_time < now() - INTERVAL '12 months'
                THEN round(m.unit_price / 1.07, 2) ELSE m.unit_price END AS list_price
    FROM seed_line_batch lb
    JOIN medication m ON m.medication_id = lb.medication_id
    GROUP BY lb.sale_id, lb.batch_id, lb.customer_id, lb.sale_time, m.unit_price
) x
ORDER BY x.sale_id, x.batch_id;

-- Prescription lines: linked to their prescription_item, no discount.
INSERT INTO sale_item (sale_id, batch_id, quantity, unit_price, discount_amount, prescription_item_id)
SELECT lb.sale_id, lb.batch_id, lb.qty,
       CASE WHEN lb.sale_time < now() - INTERVAL '12 months'
            THEN round(m.unit_price / 1.07, 2) ELSE m.unit_price END,
       0, lb.prescription_item_id
FROM seed_fill_line_batch lb
JOIN medication m ON m.medication_id = lb.medication_id
ORDER BY lb.sale_id, lb.batch_id;

-- -----------------------------------------------------------------------------
-- 7. Reconcile stock (rule 1). For every batch:
--      sold         = SUM(sale_item.quantity)
--      transferred  = SUM(stock_transfer.quantity) where it is the source
--      inbound      = units that arrived by transfer (destination batches)
--      left         = what remains on the shelf today
--    quantity_received = sold + transferred + left   (enough was delivered)
--    quantity_on_hand  = left
--    so  on_hand = received - sold - transferred  holds exactly.
--    "left" is random: ~12 % empty, ~18 % low (1–15), rest 20–180 units.
--    Destination batches keep quantity_received = units transferred in
--    (+ extra if they sold more than that, as if topped up by a receipt).
-- -----------------------------------------------------------------------------
WITH sold AS (
    SELECT batch_id, sum(quantity)::int AS qty FROM sale_item GROUP BY batch_id
), moved_out AS (
    SELECT source_batch_id AS batch_id, sum(quantity)::int AS qty FROM stock_transfer GROUP BY source_batch_id
), moved_in AS (
    SELECT destination_batch_id AS batch_id, sum(quantity)::int AS qty FROM stock_transfer GROUP BY destination_batch_id
), calc AS (
    SELECT ib.batch_id,
           COALESCE(s.qty, 0) AS sold,
           COALESCE(o.qty, 0) AS out_qty,
           COALESCE(i.qty, 0) AS in_qty,
           CASE WHEN r < 0.12 THEN 0
                WHEN r < 0.30 THEN 1 + floor(random() * 15)::int
                ELSE 20 + floor(random() * 160)::int END AS left_qty
    FROM (SELECT batch_id, random() AS r FROM inventory_batch ORDER BY batch_id) ib
    LEFT JOIN sold s      ON s.batch_id = ib.batch_id
    LEFT JOIN moved_out o ON o.batch_id = ib.batch_id
    LEFT JOIN moved_in  i ON i.batch_id = ib.batch_id
)
UPDATE inventory_batch b
SET quantity_received = GREATEST(c.sold + c.out_qty + c.left_qty, c.in_qty, 1),
    quantity_on_hand  = GREATEST(c.sold + c.out_qty + c.left_qty, c.in_qty, 1) - c.sold - c.out_qty
FROM calc c
WHERE c.batch_id = b.batch_id;

DROP INDEX seed_ib_lookup;   -- seed-only helper; real indexes are created in 04

-- Fresh statistics for the planner.
ANALYZE;

-- Quick summary (row counts) — printed when run in psql.
SELECT 'branch' AS table_name, count(*) FROM branch UNION ALL
SELECT 'person', count(*) FROM person UNION ALL
SELECT 'employee', count(*) FROM employee UNION ALL
SELECT 'customer', count(*) FROM customer UNION ALL
SELECT 'medication', count(*) FROM medication UNION ALL
SELECT 'active_ingredient', count(*) FROM active_ingredient UNION ALL
SELECT 'inventory_batch', count(*) FROM inventory_batch UNION ALL
SELECT 'prescription', count(*) FROM prescription UNION ALL
SELECT 'prescription_item', count(*) FROM prescription_item UNION ALL
SELECT 'sale', count(*) FROM sale UNION ALL
SELECT 'sale_item', count(*) FROM sale_item UNION ALL
SELECT 'stock_transfer', count(*) FROM stock_transfer;
