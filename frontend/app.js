'use strict';
/* =============================================================================
   Pharmacy DB — single-page frontend (vanilla JS, no build step).

   Talks to the FastAPI backend (/api/*). Every SQL text shown here comes from
   the annotated blocks in /sql via GET /api/catalog — the page never contains
   its own copy of rubric SQL.

   Layout: sidebar = 14 demonstration checkpoints (routes #/1 … #/14),
           top bar = global branch selector, Medication Finder, DB status.
   Audit-log rows are shown inside each trigger/procedure/transaction demo,
   read in the same transaction as the change.
   ============================================================================= */

const state = {
  branches: [],
  branchId: Number(safeGet('branchId')) || 1,
  catalog: null,        // { "7": [items…], … }
  items: {},            // id -> item
  lookups: null,
  schema: null,
  section: 1,
  public: false,        // true on the public read-only deployment (from /api/health)
};

// ---------------------------------------------------------------------------
// helpers
// ---------------------------------------------------------------------------
function safeGet(k) { try { return localStorage.getItem(k); } catch { return null; } }
function safeSet(k, v) { try { localStorage.setItem(k, v); } catch { /* private mode */ } }
const $ = (sel, root = document) => root.querySelector(sel);
const $$ = (sel, root = document) => [...root.querySelectorAll(sel)];
function h(html) { const t = document.createElement('template'); t.innerHTML = html.trim(); return t.content.firstElementChild; }
function esc(v) {
  return String(v ?? '').replace(/[&<>"']/g, c => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c]));
}
async function api(path, body) {
  const opts = body === undefined ? {} : { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(body) };
  const res = await fetch(path, opts);
  let data = {};
  try { data = await res.json(); } catch { /* empty body */ }
  if (!res.ok) {
    const pg = data.error || { message: typeof data.detail === 'string' ? data.detail : res.statusText };
    throw Object.assign(new Error(pg.message), { pg });
  }
  return data;
}
function highlight(sql) {
  try { return hljs.highlight(sql, { language: 'sql', ignoreIllegals: true }).value; } catch { return esc(sql); }
}
const sqlBlock = sql => `<pre class="sql"><code class="hljs language-sql">${highlight(sql)}</code></pre>`;
const branchName = id => (state.branches.find(b => b.branch_id === Number(id)) || {}).name || `branch ${id}`;
const fmtMs = ms => (ms == null ? '–' : ms >= 100 ? `${Math.round(ms)} ms` : `${Number(ms).toFixed(2)} ms`);
const badge = (text, cls = 'bg-slate-100 text-slate-600') => `<span class="inline-block text-[11px] font-medium px-1.5 py-0.5 rounded ${cls}">${esc(text)}</span>`;

function errorBox(err) {
  if (!err) return '';
  return `<div class="fade-in border border-red-200 bg-red-50 rounded-lg p-3 text-sm">
    <div class="flex items-center gap-2 flex-wrap">
      <span class="font-semibold text-red-700">ERROR</span>
      ${err.sqlstate ? badge('SQLSTATE ' + err.sqlstate, 'bg-red-100 text-red-700 font-mono') : ''}
    </div>
    <div class="mt-1 text-red-800">${esc(err.message)}</div>
    ${err.detail ? `<div class="mt-1 text-red-700/80"><b>Detail:</b> ${esc(err.detail)}</div>` : ''}
    ${err.hint ? `<div class="mt-1 text-red-700/80"><b>Hint:</b> ${esc(err.hint)}</div>` : ''}
  </div>`;
}

function cell(v) {
  if (v === null || v === undefined) return '<span class="null">NULL</span>';
  if (typeof v === 'boolean') return v ? '<span class="text-brand-700">true</span>' : '<span class="text-slate-400">false</span>';
  if (typeof v === 'object') return `<span class="font-mono text-xs">${esc(JSON.stringify(v))}</span>`;
  return esc(v);
}

function resultTable(columns, rows, { maxHeight = '22rem', statusmessage = '' } = {}) {
  if (!columns || !columns.length) {
    return `<div class="text-sm text-slate-500 italic">${esc(statusmessage || 'Statement executed')} — no result set.</div>`;
  }
  return `<div class="fade-in border border-slate-200 rounded-lg overflow-auto bg-white" style="max-height:${maxHeight}">
    <table class="result-table w-full">
      <thead><tr>${columns.map(c => `<th class="font-semibold text-slate-600">${esc(c)}</th>`).join('')}</tr></thead>
      <tbody>${rows.length ? rows.map(r => `<tr>${r.map(v => `<td>${cell(v)}</td>`).join('')}</tr>`).join('')
        : `<tr><td colspan="${columns.length}" class="text-slate-400 italic">(0 rows)</td></tr>`}</tbody>
    </table></div>`;
}

function sectionHeader(n, title, subtitle) {
  return `<div class="mb-6 fade-in">
    <div class="text-xs font-semibold text-brand-700 uppercase tracking-wider">Checkpoint ${n}</div>
    <h1 class="text-2xl font-bold text-slate-900 mt-1">${esc(title)}</h1>
    ${subtitle ? `<p class="text-slate-600 mt-1 max-w-3xl">${subtitle}</p>` : ''}
  </div>`;
}

// ---------------------------------------------------------------------------
// navigation
// ---------------------------------------------------------------------------
const SECTIONS = [
  { n: 1, title: 'Objective & requirements', icon: '🎯', render: renderObjective },
  { n: 2, title: 'ER / EER diagrams', icon: '🧩', render: renderDiagrams },
  { n: 3, title: 'Relational schema', icon: '🗂️', render: renderSchema },
  { n: 4, title: 'Tables & relationships', icon: '📋', render: renderTables },
  { n: 5, title: 'Normalization', icon: '🧮', render: renderNormalization },
  { n: 6, title: 'Sample data', icon: '🧪', render: renderSampleData },
  { n: 7, title: 'SQL queries', icon: '🔍', render: (n, root) => renderRunnerSection(n, root) },
  { n: 8, title: 'Views', icon: '👁️', render: (n, root) => renderProgramSection(n, root, 'view') },
  { n: 9, title: 'Functions', icon: 'ƒ', render: (n, root) => renderProgramSection(n, root, 'function') },
  { n: 10, title: 'Stored procedures', icon: '⚙️', render: (n, root) => renderProgramSection(n, root, 'procedure') },
  { n: 11, title: 'Triggers', icon: '⚡', render: (n, root) => renderProgramSection(n, root, 'trigger') },
  { n: 12, title: 'Transactions', icon: '🔁', render: renderTransactions },
  { n: 13, title: 'Indexes', icon: '📇', render: renderIndexes },
  { n: 14, title: 'Query performance', icon: '🚀', render: renderPerformance },
];

function renderNav() {
  $('#nav').innerHTML = SECTIONS.map(s => `
    <a href="#/${s.n}" data-n="${s.n}"
       class="nav-link flex items-center gap-3 px-3 py-2 rounded-lg text-sm text-slate-600 hover:bg-slate-100 transition">
      <span class="w-6 h-6 shrink-0 rounded-md bg-slate-100 text-slate-500 grid place-items-center text-[11px] font-semibold">${s.n}</span>
      <span class="truncate">${esc(s.title)}</span>
    </a>`).join('');
}

function route() {
  const n = Number((location.hash.match(/#\/(\d+)/) || [])[1]) || 1;
  state.section = SECTIONS.some(s => s.n === n) ? n : 1;
  $$('.nav-link').forEach(a => {
    const on = Number(a.dataset.n) === state.section;
    a.classList.toggle('bg-brand-50', on);
    a.classList.toggle('text-brand-800', on);
    a.classList.toggle('font-medium', on);
    const num = a.querySelector('span');
    num.classList.toggle('bg-brand-600', on); num.classList.toggle('text-white', on);
    num.classList.toggle('bg-slate-100', !on); num.classList.toggle('text-slate-500', !on);
  });
  $('#sidebar').classList.add('-translate-x-full');
  renderSection();
}

async function renderSection() {
  const sec = SECTIONS.find(s => s.n === state.section);
  const content = $('#content');
  content.innerHTML = '<div class="text-slate-400 text-sm">Loading…</div>';
  try {
    await sec.render(sec.n, content);
  } catch (e) {
    content.innerHTML = sectionHeader(sec.n, sec.title) + errorBox(e.pg || { message: e.message });
  }
  window.scrollTo({ top: 0 });
}

// ---------------------------------------------------------------------------
// catalog item cards (used by checkpoints 6–11)
// ---------------------------------------------------------------------------
const CATEGORY_LABELS = {
  basic: 'Basic queries', filter_sort: 'Filtering & sorting', multi_table: 'Multi-table queries',
  join: 'INNER / LEFT joins', aggregate: 'Aggregate queries', group_by_having: 'GROUP BY + HAVING',
  subquery: 'Nested & correlated subqueries', advanced: 'Advanced: window functions, CTEs, FILTER',
};

function paramInputs(item) {
  const names = Object.keys(item.params || {});
  if (!names.length) return '';
  return `<div class="flex flex-wrap gap-2 items-end">${names.map(name => {
    if (name === 'branch_id') {
      return `<div class="text-xs"><div class="text-slate-500 mb-1">branch_id</div>
        <div class="px-2 py-1.5 rounded-md bg-brand-50 text-brand-800 border border-brand-100">${state.branchId} · ${esc(branchName(state.branchId))} <span class="text-brand-600/70">(global)</span></div></div>`;
    }
    const v = item.params[name];
    return `<label class="text-xs"><div class="text-slate-500 mb-1">${esc(name)}</div>
      <input data-param="${esc(name)}" value="${esc(v ?? '')}"
        class="border border-slate-300 rounded-md px-2 py-1.5 text-sm w-36 focus:ring-2 focus:ring-brand-400 outline-none"></label>`;
  }).join('')}</div>`;
}

function collectParams(root, item) {
  const params = {};
  if (item && 'branch_id' in (item.params || {})) params.branch_id = state.branchId;
  $$('[data-param]', root).forEach(inp => { params[inp.dataset.param] = inp.value; });
  return params;
}

/** Render the response of /api/run or /api/sandbox. */
function renderRunResult(res) {
  const steps = res.steps.filter(s => s.kind === 'step');
  const controls = res.steps.filter(s => s.kind === 'control').map(s => s.sql);
  const outcomeCls = res.outcome === 'COMMIT' ? 'bg-brand-100 text-brand-800' : res.outcome === 'ROLLBACK' ? 'bg-amber-100 text-amber-800' : 'bg-slate-100 text-slate-700';
  let expectation = '';
  if (res.expected_error) {
    expectation = res.expectation_met
      ? badge(`✓ raised the expected ${res.expected_error}`, 'bg-brand-100 text-brand-800')
      : badge(`✗ expected ${res.expected_error}`, 'bg-red-100 text-red-700');
  }
  const head = `<div class="flex flex-wrap items-center gap-2 text-xs text-slate-500">
      ${badge(res.outcome, outcomeCls)}
      ${res.error ? '' : `<span><b class="text-slate-700">${res.row_count}</b> row${res.row_count === 1 ? '' : 's'}</span>`}
      <span>· ${fmtMs(res.ms)}</span>
      ${expectation}
      <span class="flex-1"></span>
      <span class="font-mono text-[11px] text-slate-400" title="Transaction control sent by the backend">${esc(controls.join(' → '))}</span>
    </div>`;

  if (steps.length === 1 && !steps[0].label) {
    const s = steps[0];
    return `<div class="space-y-2 fade-in">${head}
      ${s.status === 'error' ? errorBox(s.error) : resultTable(s.columns, s.rows, { statusmessage: s.statusmessage })}
      ${s.truncated ? '<div class="text-xs text-amber-700">Showing the first 1000 rows.</div>' : ''}</div>`;
  }
  return `<div class="space-y-3 fade-in">${head}
    ${steps.map((s, i) => `
      <div class="border-l-2 ${s.status === 'error' ? 'border-red-300' : 'border-brand-200'} pl-3 slide-in" style="animation-delay:${i * 60}ms">
        <div class="flex items-center gap-2 text-sm">
          <span class="w-5 h-5 rounded-full text-[10px] grid place-items-center text-white ${s.status === 'error' ? 'bg-red-500' : 'bg-brand-500'}">${s.status === 'error' ? '✕' : i + 1}</span>
          <span class="font-medium text-slate-700">${esc(s.label || 'Statement')}</span>
          ${s.ms != null ? `<span class="text-xs text-slate-400">${fmtMs(s.ms)}</span>` : ''}
          ${s.statusmessage ? `<span class="text-xs text-slate-400 font-mono">${esc(s.statusmessage)}</span>` : ''}
        </div>
        <details class="mt-1"><summary class="text-xs text-slate-500 cursor-pointer hover:text-brand-700">SQL of this step</summary>${sqlBlock(s.sql)}</details>
        ${s.gset ? `<div class="mt-1 flex flex-wrap gap-1">${Object.entries(s.gset).map(([k, v]) => badge(`:${k} = ${v}`, 'bg-indigo-50 text-indigo-700 font-mono')).join('')}</div>
                    <div class="text-[11px] text-slate-400 mt-0.5">\\gset stored these values for the next steps</div>` : ''}
        <div class="mt-2">${s.status === 'error' ? errorBox(s.error) : (s.gset ? '' : resultTable(s.columns, s.rows, { maxHeight: '16rem', statusmessage: s.statusmessage }))}</div>
      </div>`).join('')}
  </div>`;
}

function itemCard(item, { startOpen = false, compact = false } = {}) {
  const fail = !!item.expect_error;
  const card = h(`<div class="card ${fail ? 'fail' : ''} bg-white border border-slate-200 rounded-xl slide-in" id="card-${esc(item.id)}"></div>`);
  const catBadge = item.is_definition
    ? badge('definition', 'bg-slate-800 text-white')
    : fail ? badge('make it fail · ' + item.expect_error, 'bg-red-100 text-red-700')
      : item.mutates ? badge('changes data · rolled back', 'bg-amber-100 text-amber-800') : '';
  card.innerHTML = `
    <button class="card-head w-full text-left px-4 py-3 flex items-start gap-3">
      <span class="mt-0.5 ${fail ? 'text-red-500' : 'text-brand-600'}">${fail ? '✕' : item.is_definition ? '◆' : '▶'}</span>
      <span class="flex-1 min-w-0">
        <span class="block font-medium text-slate-800">${esc(item.title)}</span>
        <span class="flex flex-wrap items-center gap-1.5 mt-1">
          <span class="font-mono text-[11px] text-slate-400">${esc(item.id)}</span>
          ${catBadge} ${badge(item.file, 'bg-slate-50 text-slate-400')}
        </span>
      </span>
      <span class="chev text-slate-400 transition-transform">▾</span>
    </button>
    <div class="card-body hidden px-4 pb-4 space-y-3 border-t border-slate-100 pt-3">
      ${item.explain ? `<p class="text-sm text-slate-600">${esc(item.explain)}</p>` : ''}
      ${paramInputs(item)}
      <div class="sql-view">${sqlBlock(item.sql)}</div>
      <div class="edit-view hidden space-y-2">
        <textarea class="sql-edit w-full border border-slate-300 rounded-lg p-3 focus:ring-2 focus:ring-brand-400 outline-none" rows="${Math.min(28, item.sql.split('\n').length + 2)}">${esc(item.sql)}</textarea>
        <div class="text-xs text-slate-500">One statement per step; separate steps with <code>-- @step: label</code>. Parameters like <code>:branch_id</code> are filled from the inputs above. Runs with a 5&nbsp;s timeout inside a transaction that is <b>rolled back</b> unless you tick “commit”.</div>
      </div>
      <div class="flex flex-wrap items-center gap-2">
        ${item.is_definition ? '' : `<button class="btn-run px-3 py-1.5 rounded-md text-sm text-white ${fail ? 'bg-red-600 hover:bg-red-700' : 'bg-brand-600 hover:bg-brand-700'} transition">${fail ? 'Make it fail' : 'Run'}</button>`}
        <button class="btn-edit ${state.public ? 'hidden' : ''} px-3 py-1.5 rounded-md text-sm border border-slate-300 hover:bg-slate-50 transition">Edit &amp; run</button>
        <button class="btn-run-edit hidden px-3 py-1.5 rounded-md text-sm text-white bg-indigo-600 hover:bg-indigo-700 transition">Run edited SQL</button>
        <label class="persist-wrap ${item.mutates && !state.public ? '' : 'hidden'} flex items-center gap-1.5 text-xs text-slate-600 ml-1">
          <input type="checkbox" class="persist"> commit changes (persist)
        </label>
      </div>
      <div class="result"></div>
    </div>`;

  const body = $('.card-body', card), result = $('.result', card);
  let ranOnce = false;

  async function run(edited) {
    result.innerHTML = '<div class="text-sm text-slate-400">Running…</div>';
    const persist = $('.persist', card).checked;
    if (persist && !confirm('Commit the changes permanently to the database?')) { result.innerHTML = ''; return; }
    try {
      const res = edited
        ? await api('/api/sandbox', { sql: $('.sql-edit', card).value, params: collectParams(card, item), persist, item_id: item.id })
        : await api(`/api/run/${item.id}`, { params: collectParams(card, item), persist });
      result.innerHTML = renderRunResult(res);
    } catch (e) {
      result.innerHTML = errorBox(e.pg || { message: e.message });
    }
  }

  function toggle(open) {
    const isOpen = open ?? body.classList.contains('hidden');
    body.classList.toggle('hidden', !isOpen);
    $('.chev', card).style.transform = isOpen ? 'rotate(180deg)' : '';
    if (isOpen && !ranOnce && !item.is_definition && !compact) { ranOnce = true; run(false); }
  }

  $('.card-head', card).addEventListener('click', () => toggle());
  $('.btn-run', card)?.addEventListener('click', () => run(false));
  $('.btn-edit', card).addEventListener('click', () => {
    const editing = $('.edit-view', card).classList.toggle('hidden') === false;
    $('.sql-view', card).classList.toggle('hidden', editing);
    $('.btn-run-edit', card).classList.toggle('hidden', !editing);
    $('.persist-wrap', card).classList.toggle('hidden', state.public || (!editing && !item.mutates));
    $('.btn-edit', card).textContent = editing ? 'Back to original' : 'Edit & run';
  });
  $('.btn-run-edit', card).addEventListener('click', () => run(true));
  if (startOpen) toggle(true);
  return card;
}

async function ensureCatalog() {
  if (state.catalog) return;
  const data = await api('/api/catalog');
  state.catalog = data.checkpoints;
  state.items = {};
  Object.values(state.catalog).flat().forEach(i => { state.items[i.id] = i; });
}
const itemsOf = n => (state.catalog[String(n)] || []);

// ---------------------------------------------------------------------------
// 1. Objective & requirements
// ---------------------------------------------------------------------------
async function renderObjective(n, root) {
  const stats = await api('/api/stats');
  const count = t => (stats.find(s => s.table === t) || {}).rows ?? '–';
  const roles = [
    ['Admin', 'Head-office staff with no fixed branch (branch_id NULL). May record sales, transfers, receipts and write-offs at any branch.'],
    ['Branch manager', 'Runs exactly one branch (branch.manager_id). Sells, receives deliveries, transfers stock out of the branch.'],
    ['Pharmacist', 'Licensed; the only role that dispenses prescription-only medication in the sample data; supervises technicians.'],
    ['Technician', 'Certified; handles stock and shelves under a supervising pharmacist; does not sell.'],
    ['Cashier', 'Records over-the-counter sales at their own branch.'],
  ];
  const rules = [
    'Stock is tracked per batch per branch; quantity on hand can never go negative. Expiry belongs to the batch, not to the medication.',
    'A sale line may only take stock from a batch of the same branch, not expired on the sale date, with enough quantity.',
    'Regular employees belong to exactly one branch; admins have none and may act anywhere. A sale\'s employee must be active and either work at that branch or be an admin.',
    'A prescription-only medication can only be sold against a prescription item for the same medication and customer, not cancelled, not expired, without exceeding the prescribed quantity.',
    'Each sale line stores the list price at the time of sale and a per-unit discount (0 ≤ discount ≤ price). Selling prices and totals are derived, never stored.',
    'Every batch sits on a shelf of its own branch. Prescription-only medication may not be stored on OTC_FRONT shelves.',
    'Every change to quantity on hand is written to the inventory audit log with a reason.',
    'A stock transfer moves quantity from a batch in branch A to the batch with the same batch number in branch B, atomically.',
    'A branch manager must be an employee of that same branch.',
  ];
  root.innerHTML = sectionHeader(n, 'Project objective & requirements',
    'A PostgreSQL database for a chain of pharmacies in Azerbaijan (prices in AZN). The catalog, customers, prescribers and suppliers are shared centrally; every branch has its own staff, shelves, batch-level stock with expiry dates, sales and prescription fulfilment.') + `
    <div class="grid sm:grid-cols-3 gap-3 mb-6">
      ${state.branches.map(b => `<div class="card bg-white border border-slate-200 rounded-xl p-4 fade-in">
        <div class="text-xs text-slate-400 font-mono">${esc(b.branch_code)}</div>
        <div class="font-semibold">${esc(b.name)}</div>
        <div class="text-sm text-slate-500">${esc(b.address)}</div>
        <div class="text-sm text-slate-500">${esc(b.phone)} · manager ${esc(b.manager)}</div></div>`).join('')}
    </div>
    <div class="grid sm:grid-cols-4 gap-3 mb-8">
      ${[['Medications', count('medication')], ['Batches', count('inventory_batch')], ['Sales', count('sale')], ['Sale lines', count('sale_item')]]
        .map(([k, v]) => `<div class="bg-white border border-slate-200 rounded-xl p-4"><div class="text-xs text-slate-500">${k}</div><div class="text-2xl font-bold text-slate-900">${Number(v).toLocaleString()}</div></div>`).join('')}
    </div>
    <div class="grid lg:grid-cols-2 gap-6">
      <div>
        <h2 class="font-semibold text-lg mb-3">Users / roles</h2>
        <div class="space-y-2">${roles.map(([r, d]) => `<div class="bg-white border border-slate-200 rounded-lg p-3"><div class="font-medium">${r}</div><div class="text-sm text-slate-600">${d}</div></div>`).join('')}</div>
        <h2 class="font-semibold text-lg mt-6 mb-3">Main functional requirements</h2>
        <ul class="list-disc pl-5 text-sm text-slate-700 space-y-1">
          <li>Maintain a shared medication catalog with categories, manufacturers and active-ingredient composition.</li>
          <li>Track stock per branch at batch level (batch number, expiry, shelf, supplier, cost).</li>
          <li>Record sales with discounts, and dispense prescription items with partial fills.</li>
          <li>Transfer stock between branches; receive deliveries; write off expired stock.</li>
          <li>Report revenue, top sellers, expiring and low stock per branch; locate a product on the shelves.</li>
          <li>Keep a complete audit trail of every stock change.</li>
        </ul>
      </div>
      <div>
        <h2 class="font-semibold text-lg mb-3">Business rules (enforced in the database)</h2>
        <ol class="space-y-2">${rules.map((r, i) => `<li class="flex gap-3 bg-white border border-slate-200 rounded-lg p-3 text-sm"><span class="w-6 h-6 shrink-0 rounded-full bg-brand-100 text-brand-800 grid place-items-center text-xs font-semibold">${i + 1}</span><span>${esc(r)}</span></li>`).join('')}</ol>
        <h2 class="font-semibold text-lg mt-6 mb-3">Assumptions</h2>
        <ul class="list-disc pl-5 text-sm text-slate-700 space-y-1">
          <li>Quantities are counted in packs; prices and costs are per pack in AZN.</li>
          <li>All dates use the Asia/Baku time zone. A batch is usable up to and including its expiry date.</li>
          <li>Returns are recorded as new transactions; sale lines are never edited.</li>
          <li>Low stock = fewer than 20 usable packs of a product at a branch.</li>
        </ul>
      </div>
    </div>`;
}

// ---------------------------------------------------------------------------
// 2. ER / EER diagrams (SVGs exported by scripts/export_diagrams.py, Chen notation)
// ---------------------------------------------------------------------------
const DIAGRAMS = [
  { group: 'ER', name: 'er-diagram', label: 'Complete ER',
    note: 'All 21 entity types, 25 relationship types (double line = total participation, drawn by business intent) and both IS-A specializations. Attributes are shown in the four parts.' },
  { group: 'ER', name: 'er-1-organization', label: 'Organization',
    note: 'WORKS_AT (1:N, partial: admins work for no branch), MANAGES (1:1, every branch has a manager), REGISTERED_AT (1:N), the disjoint specialization of EMPLOYEE and SUPERVISES (every technician has a supervisor).' },
  { group: 'ER', name: 'er-2-catalog', label: 'Catalog',
    note: 'CONTAINS is an M:N relationship with its own attributes strength_value and strength_unit.' },
  { group: 'ER', name: 'er-3-inventory', label: 'Inventory',
    note: 'SHELF is a weak entity identified by BRANCH through HAS_SHELF (partial key shelf_code); change_qty is derived.' },
  { group: 'ER', name: 'er-detail-sales', label: 'Sales (detail)',
    note: 'Every sale has at least one line (double line at SALE); a line may dispense a prescription item.' },
  { group: 'ER', name: 'er-4-prescriptions-sales', label: 'Prescriptions & sales',
    note: 'total_amount, line_total, quantity_dispensed and status are derived attributes (dashed ovals).' },
  { group: 'EER', name: 'eer-diagram', label: 'EER',
    note: 'As in the EER lecture: class boxes with their own attributes, IS-A lines to the subclasses. PERSON → {EMPLOYEE, CUSTOMER}: overlapping + partial. EMPLOYEE → {PHARMACIST, TECHNICIAN}: disjoint + partial, defined by job_title.' },
  { group: 'Relational', name: 'relational-1-organization', label: 'Organization',
    note: 'Primary keys underlined; arrows go from each foreign key to the referenced key.' },
  { group: 'Relational', name: 'relational-2-catalog', label: 'Catalog',
    note: 'MEDICATION_INGREDIENT is the relation for the M:N relationship CONTAINS.' },
  { group: 'Relational', name: 'relational-3-inventory', label: 'Inventory',
    note: 'Composite foreign keys (shelf_id, branch_id) and (batch_id, branch_id) keep the stored branch consistent.' },
  { group: 'Relational', name: 'relational-4-prescriptions', label: 'Prescriptions', note: '' },
  { group: 'Relational', name: 'relational-5-sales', label: 'Sales', note: '' },
];

async function renderDiagrams(n, root) {
  root.innerHTML = sectionHeader(n, 'ER, EER and relational diagrams',
    'Chen notation, as in the course: rectangles = entity types, diamonds = relationship types, ovals = attributes (key underlined, derived dashed), ' +
    'double rectangle / diamond = weak entity and its identifying relationship, 1 / N / M on the lines, double line = total participation; ' +
    'specializations as IS-A boxes with the constraints in words. ' +
    'Drawn with Graphviz; the same diagrams are used in the report.') + `
    <div class="bg-white border border-slate-200 rounded-xl p-4">
      <div id="dg-tabs" class="flex flex-wrap items-center gap-x-4 gap-y-2 mb-3 text-sm"></div>
      <div class="flex items-start gap-2 mb-2">
        <div id="dg-note" class="text-sm text-slate-600 flex-1"></div>
        <a id="dg-open" target="_blank" rel="noopener" class="text-xs px-2 py-1 border border-slate-300 rounded hover:bg-slate-50">Open SVG</a>
        <button id="dg-zoom" class="text-xs px-2 py-1 border border-slate-300 rounded hover:bg-slate-50">Actual size</button>
      </div>
      <div class="overflow-auto border border-slate-100 rounded-lg bg-white" style="max-height:78vh">
        <img id="dg-img" class="fade-in block mx-auto" alt="" style="max-width:100%">
      </div>
    </div>`;
  const groups = [...new Set(DIAGRAMS.map(d => d.group))];
  $('#dg-tabs').innerHTML = groups.map(g => `<div class="flex items-center gap-1"><span class="text-xs font-semibold text-slate-500 mr-1">${g}</span>` +
    DIAGRAMS.filter(d => d.group === g).map(d =>
      `<button data-dg="${d.name}" class="dg-tab px-2 py-1 rounded border border-slate-200 hover:bg-slate-50">${d.label}</button>`).join('') + '</div>').join('');
  let fit = true;
  const img = $('#dg-img');
  const setFit = () => { img.style.maxWidth = fit ? '100%' : 'none'; $('#dg-zoom').textContent = fit ? 'Actual size' : 'Fit to width'; };
  const show = name => {
    const d = DIAGRAMS.find(x => x.name === name);
    const url = `/api/diagrams/${name}.svg`;
    img.src = url;
    img.alt = `${d.group} diagram: ${d.label}`;
    $('#dg-open').href = url;
    $('#dg-note').textContent = d.note;
    $$('.dg-tab', root).forEach(b => {
      const on = b.dataset.dg === name;
      b.classList.toggle('bg-emerald-50', on);
      b.classList.toggle('border-emerald-400', on);
      b.classList.toggle('text-emerald-800', on);
    });
  };
  $$('.dg-tab', root).forEach(b => b.addEventListener('click', () => show(b.dataset.dg)));
  $('#dg-zoom').addEventListener('click', () => { fit = !fit; setFit(); });
  setFit();
  show('er-diagram');
}

// ---------------------------------------------------------------------------
// 3. Relational schema explorer
// ---------------------------------------------------------------------------
async function ensureSchema() {
  if (!state.schema) state.schema = await api('/api/schema');
  return state.schema;
}
function fkInfo(schema) {
  const out = {}, inc = {};
  schema.forEach(t => {
    out[t.name] = new Set(); inc[t.name] = inc[t.name] || new Set();
  });
  schema.forEach(t => t.constraints.filter(c => c.type === 'FOREIGN KEY').forEach(c => {
    if (c.ref_table !== t.name) { out[t.name].add(c.ref_table); (inc[c.ref_table] = inc[c.ref_table] || new Set()).add(t.name); }
  }));
  return { out, inc };
}
function colFlags(table) {
  const flags = {};
  const add = (col, f) => { (flags[col] = flags[col] || new Set()).add(f); };
  table.constraints.forEach(c => {
    const f = c.type === 'PRIMARY KEY' ? 'PK' : c.type === 'FOREIGN KEY' ? 'FK' : c.type === 'UNIQUE' ? 'UQ' : null;
    if (f) c.columns.forEach(col => add(col, f));
  });
  return flags;
}

async function renderSchema(n, root) {
  const schema = await ensureSchema();
  const { out, inc } = fkInfo(schema);
  const order = ['branch', 'person', 'employee', 'pharmacist', 'technician', 'customer', 'category', 'manufacturer', 'medication',
    'active_ingredient', 'medication_ingredient', 'supplier', 'prescriber', 'shelf', 'inventory_batch', 'prescription',
    'prescription_item', 'sale', 'sale_item', 'stock_transfer', 'inventory_audit_log'];
  const tables = [...schema].sort((a, b) => order.indexOf(a.name) - order.indexOf(b.name));
  root.innerHTML = sectionHeader(n, 'Relational schema',
    'Read live from PostgreSQL\'s system catalogs (<code>information_schema</code> + <code>pg_constraint</code>). Hover a table to see its foreign keys — green lines go to tables it references, purple lines come from tables that reference it. Click a table to pin it, click a column to see its constraints.') + `
    <div class="flex flex-wrap gap-3 text-xs mb-3">${badge('PK primary key', 'bg-amber-100 text-amber-800')} ${badge('FK foreign key', 'bg-brand-100 text-brand-800')} ${badge('UQ unique', 'bg-indigo-100 text-indigo-700')} ${badge('NN not null', 'bg-slate-100 text-slate-600')}</div>
    <div class="grid lg:grid-cols-[1fr_18rem] gap-4">
      <div id="schema-wrap" class="schema-wrap">
        <svg class="schema-svg" id="schema-svg"></svg>
        <div class="grid sm:grid-cols-2 xl:grid-cols-3 gap-3" id="schema-grid">
          ${tables.map(t => {
            const flags = colFlags(t);
            return `<div class="tcard bg-white border border-slate-200 rounded-lg overflow-hidden" data-table="${t.name}">
              <div class="px-3 py-2 bg-slate-50 border-b border-slate-200 flex items-center gap-2">
                <span class="font-semibold text-sm">${t.name}</span><span class="flex-1"></span>
                <span class="text-[10px] text-slate-400">${t.columns.length} cols</span></div>
              <div class="py-1">${t.columns.map(c => {
                const f = flags[c.column_name] || new Set();
                return `<div class="col px-3 py-0.5 flex items-center gap-1.5 text-xs" data-col="${c.column_name}">
                  <span class="${f.has('PK') ? 'font-semibold' : ''} truncate">${c.column_name}</span>
                  ${f.has('PK') ? badge('PK', 'bg-amber-100 text-amber-800') : ''}${f.has('FK') ? badge('FK', 'bg-brand-100 text-brand-800') : ''}${f.has('UQ') ? badge('UQ', 'bg-indigo-100 text-indigo-700') : ''}
                  <span class="flex-1"></span><span class="text-slate-400 font-mono text-[10px]">${esc(c.data_type)}</span></div>`;
              }).join('')}</div></div>`;
          }).join('')}
        </div>
      </div>
      <div class="lg:sticky lg:top-20 self-start bg-white border border-slate-200 rounded-xl p-3 text-sm" id="schema-detail">
        <div class="text-slate-500">Click a table or a column…</div>
      </div>
    </div>`;

  const wrap = $('#schema-wrap'), svg = $('#schema-svg');
  let pinned = null;

  function draw(name) {
    svg.innerHTML = '';
    $$('.tcard', wrap).forEach(c => c.classList.remove('active', 'related'));
    if (!name) { wrap.classList.remove('focus'); return; }
    wrap.classList.add('focus');
    const card = $(`.tcard[data-table="${name}"]`, wrap);
    card.classList.add('active');
    const base = wrap.getBoundingClientRect();
    const r1 = card.getBoundingClientRect();
    const link = (other, cls) => {
      const c2 = $(`.tcard[data-table="${other}"]`, wrap);
      if (!c2) return;
      c2.classList.add('related');
      const r2 = c2.getBoundingClientRect();
      const x1 = r1.left + r1.width / 2 - base.left, y1 = r1.top + 18 - base.top;
      const x2 = r2.left + r2.width / 2 - base.left, y2 = r2.top + 18 - base.top;
      const dy = Math.max(40, Math.abs(x2 - x1) / 3);
      const p = document.createElementNS('http://www.w3.org/2000/svg', 'path');
      p.setAttribute('d', `M${x1},${y1} C${x1},${y1 - dy} ${x2},${y2 - dy} ${x2},${y2}`);
      if (cls) p.setAttribute('class', cls);
      svg.appendChild(p);
    };
    out[name].forEach(t => link(t, ''));
    (inc[name] || new Set()).forEach(t => link(t, 'incoming'));
  }

  function showTable(name) {
    const t = schema.find(x => x.name === name);
    $('#schema-detail').innerHTML = `<div class="font-semibold mb-1">${name}</div>
      <div class="text-xs text-slate-500 mb-2">references → ${[...out[name]].join(', ') || '—'}<br>referenced by ← ${[...(inc[name] || [])].join(', ') || '—'}</div>
      <div class="space-y-1">${t.constraints.map(c => `<div class="text-xs"><span class="font-mono text-slate-700">${esc(c.name)}</span>
        <div class="font-mono text-[11px] text-slate-500 break-words">${esc(c.definition)}</div></div>`).join('')}</div>`;
  }
  function showColumn(tname, cname) {
    const t = schema.find(x => x.name === tname);
    const col = t.columns.find(c => c.column_name === cname);
    const cons = t.constraints.filter(c => c.columns.includes(cname));
    $('#schema-detail').innerHTML = `<div class="font-semibold">${tname}.${cname}</div>
      <div class="text-xs text-slate-600 mt-1">type <span class="font-mono">${esc(col.data_type)}</span> · ${col.nullable ? 'NULL allowed' : 'NOT NULL'}
      ${col.is_identity ? ' · identity' : ''}${col.column_default ? ` · default <span class="font-mono">${esc(col.column_default)}</span>` : ''}</div>
      <div class="mt-2 space-y-2">${cons.length ? cons.map(c => `<div class="bg-slate-50 rounded p-2 text-xs">
        <div>${badge(c.type)} <span class="font-mono">${esc(c.name)}</span></div>
        <div class="font-mono text-[11px] mt-1 break-words">${esc(c.definition)}</div></div>`).join('') : '<div class="text-xs text-slate-400">No constraint besides its type / nullability.</div>'}</div>`;
  }

  $$('.tcard', wrap).forEach(card => {
    const name = card.dataset.table;
    card.addEventListener('mouseenter', () => { if (!pinned) draw(name); });
    card.addEventListener('mouseleave', () => { if (!pinned) draw(null); });
    card.addEventListener('click', e => {
      const col = e.target.closest('.col');
      if (col) { showColumn(name, col.dataset.col); return; }
      pinned = pinned === name ? null : name;
      draw(pinned || name);
      showTable(name);
    });
  });
  window.addEventListener('resize', () => { if (pinned) draw(pinned); }, { passive: true });
}

// ---------------------------------------------------------------------------
// 4. Tables & relationships (browse rows)
// ---------------------------------------------------------------------------
async function renderTables(n, root) {
  const [schema, stats] = await Promise.all([ensureSchema(), api('/api/stats')]);
  const { out, inc } = fkInfo(schema);
  const current = safeGet('tableBrowse') || 'sale';
  root.innerHTML = sectionHeader(n, 'Tables & relationships',
    'Browse the rows of any table. Tables with a <code>branch_id</code> (or <code>home_branch_id</code>) column can be filtered by the selected branch. The SQL actually executed is shown under the grid.') + `
    <div class="flex flex-wrap items-center gap-3 mb-3">
      <select id="tb-table" class="border border-slate-300 rounded-md px-2 py-1.5 text-sm">${stats.map(s => `<option value="${s.table}" ${s.table === current ? 'selected' : ''}>${s.table} (${s.rows.toLocaleString()})</option>`).join('')}</select>
      <label class="text-sm flex items-center gap-1.5"><input type="checkbox" id="tb-branch" checked> filter by selected branch</label>
      <span class="flex-1"></span>
      <button id="tb-prev" class="px-2 py-1 border border-slate-300 rounded text-sm hover:bg-slate-50">← prev</button>
      <span id="tb-page" class="text-sm text-slate-500"></span>
      <button id="tb-next" class="px-2 py-1 border border-slate-300 rounded text-sm hover:bg-slate-50">next →</button>
    </div>
    <div id="tb-rel" class="mb-3 text-sm"></div>
    <div id="tb-grid"></div>
    <div id="tb-sql" class="mt-3"></div>`;
  let offset = 0;
  const limit = 25;
  async function load() {
    const name = $('#tb-table').value;
    safeSet('tableBrowse', name);
    const qs = new URLSearchParams({ limit, offset });
    if ($('#tb-branch').checked) qs.set('branch_id', state.branchId);
    const data = await api(`/api/table/${name}?${qs}`);
    const rel = [...out[name]].map(t => `<button data-goto="${t}" class="underline decoration-dotted hover:text-brand-700">${t}</button>`).join(', ') || '—';
    const relIn = [...(inc[name] || [])].map(t => `<button data-goto="${t}" class="underline decoration-dotted hover:text-indigo-700">${t}</button>`).join(', ') || '—';
    $('#tb-rel').innerHTML = `<span class="text-slate-500">References →</span> ${rel} &nbsp; <span class="text-slate-500">Referenced by ←</span> ${relIn}
      ${data.branch_filter ? ` &nbsp; ${badge(`WHERE ${data.branch_filter} = ${state.branchId}`, 'bg-brand-50 text-brand-700 font-mono')}` : (qs.has('branch_id') ? ` &nbsp; ${badge('no branch column — showing all rows')}` : '')}`;
    $$('[data-goto]', $('#tb-rel')).forEach(b => b.addEventListener('click', () => { $('#tb-table').value = b.dataset.goto; offset = 0; load(); }));
    $('#tb-grid').innerHTML = resultTable(data.columns, data.rows, { maxHeight: '32rem' });
    $('#tb-page').textContent = `${data.total ? offset + 1 : 0}–${Math.min(offset + limit, data.total)} of ${data.total.toLocaleString()}`;
    $('#tb-sql').innerHTML = `<div class="text-xs text-slate-500 mb-1">Executed (parameters bound separately):</div>${sqlBlock(data.sql)}`;
    $('#tb-prev').disabled = offset === 0;
    $('#tb-next').disabled = offset + limit >= data.total;
  }
  $('#tb-table').addEventListener('change', () => { offset = 0; load(); });
  $('#tb-branch').addEventListener('change', () => { offset = 0; load(); });
  $('#tb-prev').addEventListener('click', () => { offset = Math.max(0, offset - limit); load(); });
  $('#tb-next').addEventListener('click', () => { offset += limit; load(); });
  await load();
}

// ---------------------------------------------------------------------------
// 5. Normalization (docs/normalization.md)
// ---------------------------------------------------------------------------
async function renderNormalization(n, root) {
  const doc = await api('/api/docs/normalization');
  root.innerHTML = sectionHeader(n, 'Normalization', 'Rendered from <code>docs/normalization.md</code>.') +
    `<article class="prose prose-slate max-w-none bg-white border border-slate-200 rounded-xl p-6 fade-in">${marked.parse(doc.markdown)}</article>`;
  $$('article pre code', root).forEach(c => { if (c.className.includes('sql')) c.innerHTML = highlight(c.textContent); });
}

// ---------------------------------------------------------------------------
// 6. Sample data
// ---------------------------------------------------------------------------
async function renderSampleData(n, root) {
  await ensureCatalog();
  const stats = await api('/api/stats');
  const max = Math.max(...stats.map(s => s.rows));
  root.innerHTML = sectionHeader(n, 'Sample experimental data',
    'Deterministic generated data (<code>setseed(0.42)</code>, dates relative to today): 3 branches, 30 staff, ~300 customers, 141 medications, ~1,200 batches, 600 prescriptions and ~40k sales / ~96k sale lines over 18 months. Every row obeys the business rules — the integrity checks below must all return 0 rows.') + `
    <div class="grid lg:grid-cols-2 gap-6">
      <div class="bg-white border border-slate-200 rounded-xl p-4">
        <h2 class="font-semibold mb-3">Rows per table <span class="text-xs text-slate-400 font-normal">(click to preview)</span></h2>
        <div class="space-y-1.5">${stats.sort((a, b) => b.rows - a.rows).map(s => `
          <button data-preview="${s.table}" class="w-full text-left group">
            <div class="flex items-center gap-2 text-sm"><span class="w-44 truncate group-hover:text-brand-700">${s.table}</span>
              <div class="flex-1 bg-slate-100 rounded-full h-2 overflow-hidden"><div class="bar bg-brand-400" style="width:${Math.max(1, Math.sqrt(s.rows / max) * 100)}%"></div></div>
              <span class="w-16 text-right font-mono text-xs">${s.rows.toLocaleString()}</span></div>
          </button>`).join('')}</div>
        <div class="text-[11px] text-slate-400 mt-2">Bar length uses a square-root scale so small tables stay visible.</div>
      </div>
      <div>
        <div class="flex items-center gap-2 mb-3"><h2 class="font-semibold">Integrity checks (rules 1–9)</h2><span class="flex-1"></span>
          <button id="run-checks" class="px-3 py-1.5 rounded-md text-sm text-white bg-brand-600 hover:bg-brand-700">Run all checks</button></div>
        <div id="checks" class="space-y-2"></div>
      </div>
    </div>
    <div id="preview" class="mt-6"></div>`;
  const checks = itemsOf(6);
  $('#checks').innerHTML = checks.map(c => `<div class="bg-white border border-slate-200 rounded-lg px-3 py-2 flex items-center gap-2 text-sm" data-check="${c.id}">
      <span class="status w-5 text-center text-slate-300">●</span><span class="flex-1">${esc(c.title)}</span><span class="res text-xs text-slate-400"></span></div>`).join('');
  $('#run-checks').addEventListener('click', async () => {
    for (const c of checks) {
      const row = $(`[data-check="${c.id}"]`);
      $('.status', row).textContent = '…';
      const res = await api(`/api/run/${c.id}`, { params: {} });
      const ok = !res.error && res.row_count === 0;
      $('.status', row).innerHTML = ok ? '<span class="text-brand-600">✓</span>' : '<span class="text-red-600">✕</span>';
      $('.res', row).textContent = res.error ? res.error.message : `${res.row_count} violating rows · ${fmtMs(res.ms)}`;
      row.classList.add('flash');
    }
  });
  const preview = $('#preview');
  preview.innerHTML = '<h2 class="font-semibold mb-2">Integrity check queries</h2>';
  const list = h('<div class="space-y-2"></div>');
  checks.forEach(c => list.appendChild(itemCard(c)));
  preview.appendChild(list);
  $$('[data-preview]').forEach(b => b.addEventListener('click', async () => {
    const t = b.dataset.preview;
    const data = await api(`/api/table/${t}?limit=8`);
    let box = $('#table-preview');
    if (!box) { box = h('<div id="table-preview" class="mt-6"></div>'); preview.before(box); }
    box.innerHTML = `<h2 class="font-semibold mb-2">Preview: ${t} <span class="text-xs text-slate-400 font-normal">first 8 of ${data.total.toLocaleString()} rows</span></h2>${resultTable(data.columns, data.rows)}`;
    box.scrollIntoView({ behavior: 'smooth', block: 'start' });
  }));
}

// ---------------------------------------------------------------------------
// 7. SQL queries
// ---------------------------------------------------------------------------
async function renderRunnerSection(n, root) {
  await ensureCatalog();
  const items = itemsOf(n);
  root.innerHTML = sectionHeader(n, 'Important SQL queries',
    'Click a query to see its SQL, explanation and live result for the selected branch. Every card has <b>Edit &amp; run</b> so a query can be modified live; edits run inside a transaction that is rolled back.');
  const cats = [...new Set(items.map(i => i.category))];
  cats.forEach(cat => {
    const sec = h(`<section class="mb-6"><h2 class="font-semibold text-slate-700 mb-2">${esc(CATEGORY_LABELS[cat] || cat)}</h2><div class="space-y-2"></div></section>`);
    items.filter(i => i.category === cat).forEach(i => $('div', sec).appendChild(itemCard(i)));
    root.appendChild(sec);
  });
}

// ---------------------------------------------------------------------------
// 8–11. Views / functions / procedures / triggers: definition + its demos
// ---------------------------------------------------------------------------
const PROGRAM_INTRO = {
  view: ['Views', 'A view is a stored, named SELECT. Each definition below is followed by a demo query that uses it. Totals, prices and statuses are derived here instead of being stored (3NF).'],
  function: ['Functions', 'SQL functions return a value or a table and can be used inside queries. All are STABLE: they read but never modify data.'],
  procedure: ['Stored procedures', 'Procedures (CALL) perform multi-step changes. They raise clear errors with custom SQLSTATEs (PHxxx) and never COMMIT themselves — the caller decides. Demos run inside a transaction that is rolled back.'],
  trigger: ['Triggers', 'Each trigger enforces a business rule that a declarative constraint cannot express. Every trigger has a demo that fires it (showing the state before/after) and a red “make it fail” demo showing the error it raises.'],
};

async function renderProgramSection(n, root, kind) {
  await ensureCatalog();
  const all = Object.values(state.items);
  const defs = all.filter(i => i.category === kind);
  const [title, intro] = PROGRAM_INTRO[kind];
  root.innerHTML = sectionHeader(n, title, intro);
  defs.forEach(def => {
    const demos = all.filter(i => i.uses === def.id);
    const sec = h(`<section class="mb-8 fade-in">
      <div class="flex items-center gap-2 mb-2"><h2 class="font-semibold text-slate-800 font-mono">${esc(def.id)}</h2>
        <span class="text-xs text-slate-400">${demos.length} demo${demos.length === 1 ? '' : 's'}</span></div>
      <div class="space-y-2 pl-0 sm:pl-4 sm:border-l-2 sm:border-slate-200"></div></section>`);
    const box = $('div.space-y-2', sec);
    box.appendChild(itemCard(def, { startOpen: true }));
    demos.sort((a, b) => !!a.expect_error - !!b.expect_error).forEach(d => box.appendChild(itemCard(d)));
    root.appendChild(sec);
  });
}

// ---------------------------------------------------------------------------
// 12. Transaction Lab
// ---------------------------------------------------------------------------
const TX_SCENARIOS = [
  { kind: 'sale', scenario: 'success', id: 'tx_sale_success', title: 'Sale with two lines', tag: 'COMMIT', cls: 'brand', note: 'Really commits: adds one sale to the database.' },
  { kind: 'sale', scenario: 'insufficient_stock', id: 'tx_sale_insufficient_stock', title: 'Second line fails', tag: 'ROLLBACK', cls: 'amber', note: 'Line 1 succeeds, line 2 fails → everything is undone.' },
  { kind: 'sale', scenario: 'no_transaction', id: 'tx_sale_no_transaction', title: 'Same mistake without a transaction', tag: 'AUTOCOMMIT', cls: 'red', note: 'Leaves an orphan sale header, then cleans it up.' },
  { kind: 'transfer', scenario: 'success', id: 'tx_transfer_success', title: 'Stock transfer (procedure)', tag: 'COMMIT', cls: 'brand', note: 'Really commits: moves 5 packs to another branch.' },
  { kind: 'transfer', scenario: 'fail_midway', id: 'tx_transfer_fail_midway', title: 'Transfer fails half-way', tag: 'ROLLBACK', cls: 'amber', note: 'Source already decremented when step 2 fails → restored.' },
];

async function renderTransactions(n, root) {
  await ensureCatalog();
  root.innerHTML = sectionHeader(n, 'Transaction Lab',
    'A sale (header + lines, each line changing stock and writing an audit row) and a stock transfer must happen <b>completely or not at all</b>. Each scenario runs the blocks of <code>sql/06_transactions.sql</code> step by step; the backend itself sends BEGIN / COMMIT / ROLLBACK so you can see every boundary.') + `
    ${state.public ? `<div class="mb-4 border border-amber-200 bg-amber-50 rounded-lg p-3 text-sm text-amber-900">
      <b>Public read-only demo:</b> COMMIT scenarios run the same statements but end in <b>ROLLBACK</b>, and the
      no-transaction scenario is disabled because it really writes to the database. Run the project locally for the full lab.</div>` : ''}
    <div class="grid sm:grid-cols-2 lg:grid-cols-5 gap-3 mb-6">${TX_SCENARIOS.map((s, i) => `
      <button data-tx="${i}" ${state.public && s.tag === 'AUTOCOMMIT' ? 'disabled title="Disabled in the public demo"' : ''}
        class="card text-left bg-white border border-slate-200 rounded-xl p-3 disabled:opacity-40 disabled:cursor-not-allowed">
        <div>${badge(s.tag, s.cls === 'brand' ? 'bg-brand-100 text-brand-800' : s.cls === 'amber' ? 'bg-amber-100 text-amber-800' : 'bg-red-100 text-red-700')}</div>
        <div class="font-medium text-sm mt-1.5">${esc(s.title)}</div>
        <div class="text-xs text-slate-500 mt-1">${esc(state.public && s.tag === 'COMMIT' ? 'Same statements, but ends in ROLLBACK in the public demo.' : s.note)}</div></button>`).join('')}</div>
    <div id="tx-out"></div>
    <div class="mt-8 grid md:grid-cols-2 gap-4 text-sm">
      <div class="bg-white border border-slate-200 rounded-xl p-4"><h3 class="font-semibold mb-1">What could go wrong without transactions?</h3>
        <ul class="list-disc pl-5 space-y-1 text-slate-600">
          <li>A receipt header without its lines (or with only some of them) — revenue reports and the customer's bill disagree.</li>
          <li>Stock taken out of branch A but never added to branch B — packs “vanish” during a transfer.</li>
          <li>A crash or power loss half-way leaves the same inconsistency; with a transaction PostgreSQL's WAL guarantees all-or-nothing after restart.</li>
          <li>Two cashiers selling the last pack at once: row locks (<code>SELECT … FOR UPDATE</code> in the trigger) inside transactions serialize them.</li>
        </ul></div>
      <div class="bg-white border border-slate-200 rounded-xl p-4"><h3 class="font-semibold mb-1">Which operations are transactions here?</h3>
        <ul class="list-disc pl-5 space-y-1 text-slate-600">
          <li>Recording a sale: <code>sale</code> + all <code>sale_item</code> rows (+ trigger stock updates + audit rows).</li>
          <li>Transferring stock: source UPDATE + destination INSERT/UPDATE + <code>stock_transfer</code> row + audit rows.</li>
          <li>Receiving a delivery and writing off expired stock (procedures: the caller commits).</li>
        </ul></div>
    </div>`;
  $$('[data-tx]').forEach(b => b.addEventListener('click', () => runTx(TX_SCENARIOS[Number(b.dataset.tx)])));
}

async function runTx(s) {
  const outBox = $('#tx-out');
  if (s.tag === 'COMMIT' && !state.public && !confirm('This scenario COMMITs: the change stays in the database. Continue?')) return;
  outBox.innerHTML = '<div class="text-sm text-slate-400">Running…</div>';
  let res;
  try { res = await api(`/api/tx/${s.kind}`, { scenario: s.scenario, params: { branch_id: state.branchId } }); }
  catch (e) { outBox.innerHTML = errorBox(e.pg || { message: e.message }); return; }

  const entries = res.steps.map(st => {
    if (st.kind === 'control') {
      const color = st.sql === 'COMMIT' ? 'bg-brand-600' : st.sql === 'ROLLBACK' ? 'bg-amber-500' : 'bg-indigo-500';
      return { dot: color, icon: st.sql === 'COMMIT' ? '✓' : st.sql === 'ROLLBACK' ? '↺' : '•', title: st.sql, body: '', control: true };
    }
    if (st.status === 'error') return { dot: 'bg-red-500', icon: '✕', title: st.label, body: errorBox(st.error), sql: st.sql };
    const auto = res.mode === 'autocommit' ? badge('auto-committed immediately', 'bg-red-50 text-red-700') : '';
    return {
      dot: 'bg-brand-500', icon: '✓', title: st.label, sql: st.sql,
      body: (st.gset ? `<div class="flex flex-wrap gap-1">${Object.entries(st.gset).map(([k, v]) => badge(`:${k} = ${v}`, 'bg-indigo-50 text-indigo-700 font-mono')).join('')}</div>`
        : resultTable(st.columns, st.rows, { maxHeight: '10rem', statusmessage: st.statusmessage })) + auto,
    };
  });
  if (res.mode === 'autocommit') entries.push({ dot: 'bg-red-500', icon: '!', title: 'No ROLLBACK possible — each statement was already committed', body: '' });

  const snap = list => (list || []).filter(x => x.kind === 'step' && x.status === 'ok').map(x =>
    `<div class="mb-2"><div class="text-xs text-slate-500 mb-1">${esc(x.label)}</div>${resultTable(x.columns, x.rows, { maxHeight: '10rem' })}</div>`).join('');

  outBox.innerHTML = `
    <div class="bg-white border border-slate-200 rounded-xl p-4 fade-in">
      <div class="flex flex-wrap items-center gap-2 mb-1"><h2 class="font-semibold">${esc(res.title)}</h2>
        ${badge('final: ' + res.outcome, res.outcome === 'COMMIT' ? 'bg-brand-100 text-brand-800' : res.outcome === 'ROLLBACK' ? 'bg-amber-100 text-amber-800' : 'bg-red-100 text-red-700')}
        ${res.expected_error ? (res.expectation_met ? badge('✓ failed as designed: ' + res.expected_error, 'bg-brand-50 text-brand-700') : badge('unexpected result', 'bg-red-100 text-red-700')) : ''}
        <span class="text-xs text-slate-400">branch ${esc(branchName(state.branchId))}</span></div>
      <p class="text-sm text-slate-600 mb-4">${esc(res.explain)}</p>
      ${res.forced_rollback ? `<div class="mb-4 text-sm border border-amber-200 bg-amber-50 rounded-lg p-2 text-amber-900">Public demo: this scenario would end in <b>COMMIT</b>; here it ended in <b>ROLLBACK</b>, so nothing was saved. The "after" snapshot therefore shows the original data.</div>` : ''}
      <div class="grid lg:grid-cols-[1fr_1fr] gap-6">
        <div id="tl" class="space-y-3">${entries.map(e => `
          <div class="tl-item tl-pending">
            <span class="tl-dot ${e.dot}">${e.icon}</span>
            <div class="${e.control ? 'font-mono font-semibold text-sm' : 'text-sm font-medium'}">${esc(e.title)}</div>
            ${e.sql ? `<details class="mt-0.5"><summary class="text-xs text-slate-500 cursor-pointer">SQL</summary>${sqlBlock(e.sql)}</details>` : ''}
            ${e.body ? `<div class="mt-1">${e.body}</div>` : ''}
          </div>`).join('')}</div>
        <div>
          <div class="grid sm:grid-cols-2 gap-3">
            <div><div class="text-xs font-semibold text-slate-500 uppercase mb-2">Before (inside the transaction)</div>${snap(res.before) || '<div class="text-xs text-slate-400">—</div>'}</div>
            <div><div class="text-xs font-semibold text-slate-500 uppercase mb-2">After ${esc(res.outcome)}</div>${snap(res.after && res.after.steps) || '<div class="text-xs text-slate-400">—</div>'}</div>
          </div>
          ${res.cleanup ? `<div class="mt-3 border border-amber-200 bg-amber-50 rounded-lg p-3 text-sm">
            <b>Cleanup:</b> the orphan header was found and deleted afterwards (${esc((res.cleanup.steps.find(x => x.kind === 'step') || {}).statusmessage || '')}) —
            a manual repair that a transaction would have made unnecessary.</div>` : ''}
          <details class="mt-3"><summary class="text-xs text-slate-500 cursor-pointer">Full block from sql/06_transactions.sql</summary>${sqlBlock(res.sql)}</details>
        </div>
      </div>
    </div>`;
  const items = $$('#tl .tl-item');
  items.forEach((el, i) => setTimeout(() => { el.classList.remove('tl-pending'); el.classList.add('tl-show'); }, 250 * i));
}

// ---------------------------------------------------------------------------
// 13. Indexes
// ---------------------------------------------------------------------------
async function renderIndexes(n, root) {
  const rows = await api('/api/indexes');
  const own = rows.filter(r => !r.from_constraint), cons = rows.filter(r => r.from_constraint);
  root.innerHTML = sectionHeader(n, 'Indexes',
    'Read live from <code>pg_indexes</code>, sizes from <code>pg_relation_size</code>. The rationale is the <code>@explain</code> text of each index in <code>sql/04_indexes.sql</code>. Indexes speed up reads but cost disk space and slow down every INSERT/UPDATE/DELETE on their table.') + `
    <h2 class="font-semibold mb-2">Secondary indexes we created (${own.length})</h2>
    <div class="space-y-3 mb-8">${own.map(r => `
      <div class="card bg-white border border-slate-200 rounded-xl p-4 fade-in">
        <div class="flex flex-wrap items-center gap-2"><span class="font-mono font-semibold">${esc(r.indexname)}</span>
          ${badge(r.tablename, 'bg-slate-100 text-slate-600')} ${badge(r.size, 'bg-brand-50 text-brand-700')}
          ${badge(`${r.idx_scan ?? 0} scans since stats reset`, 'bg-slate-50 text-slate-500')}
          <span class="flex-1"></span>
          ${r.benchmarks.map(b => `<a href="#/14" data-bench="${b}" class="text-xs underline text-brand-700">benchmark ${b.split('_')[0]}</a>`).join(' ')}</div>
        <div class="mt-2">${sqlBlock(r.indexdef + ';')}</div>
        <p class="text-sm text-slate-600 mt-2">${esc(r.rationale || '')}</p>
      </div>`).join('')}</div>
    <details><summary class="font-semibold cursor-pointer mb-2">Indexes created automatically by PRIMARY KEY / UNIQUE constraints (${cons.length})</summary>
      ${resultTable(['index', 'table', 'size', 'definition'], cons.map(r => [r.indexname, r.tablename, r.size, r.indexdef]), { maxHeight: '28rem' })}</details>`;
  $$('[data-bench]').forEach(a => a.addEventListener('click', () => safeSet('bench', a.dataset.bench)));
}

// ---------------------------------------------------------------------------
// 14. Performance Lab
// ---------------------------------------------------------------------------
async function renderPerformance(n, root) {
  await ensureCatalog();
  const benches = itemsOf(14);
  const chosen = safeGet('bench') && state.items[safeGet('bench')] ? safeGet('bench') : benches[0].id;
  root.innerHTML = sectionHeader(n, 'Query performance lab',
    'Pick a benchmark and run its <code>EXPLAIN (ANALYZE, BUFFERS)</code> with and without its index. “Without” runs <code>BEGIN; DROP INDEX …; EXPLAIN …; ROLLBACK;</code> — DDL is transactional in PostgreSQL, so the ROLLBACK brings the index back and nothing is permanently changed.') + `
    <div class="flex flex-wrap items-center gap-2 mb-4">
      <select id="pf-select" class="border border-slate-300 rounded-md px-2 py-1.5 text-sm max-w-full">${benches.map(b => `<option value="${b.id}" ${b.id === chosen ? 'selected' : ''}>${esc(b.id.split('_')[0])} — ${esc(b.title)}</option>`).join('')}</select>
      <button id="pf-both" class="px-3 py-1.5 rounded-md text-sm text-white bg-brand-600 hover:bg-brand-700">Run with &amp; without index</button>
      <button id="pf-compare" class="hidden px-3 py-1.5 rounded-md text-sm text-white bg-indigo-600 hover:bg-indigo-700">Compare restructured query</button>
    </div>
    <div id="pf-info" class="mb-4"></div>
    <div id="pf-out"></div>`;

  const showInfo = () => {
    const item = state.items[$('#pf-select').value];
    safeSet('bench', item.id);
    $('#pf-compare').classList.toggle('hidden', !item.compare);
    $('#pf-info').innerHTML = `<div class="bg-white border border-slate-200 rounded-xl p-4 space-y-2">
      <div class="flex flex-wrap items-center gap-2"><span class="font-semibold">${esc(item.title)}</span>${badge('index: ' + item.index, 'bg-brand-50 text-brand-700 font-mono')}</div>
      <p class="text-sm text-slate-600">${esc(item.explain)}</p>${paramInputs(item)}${sqlBlock(item.sql)}</div>`;
    $('#pf-out').innerHTML = '';
  };
  $('#pf-select').addEventListener('change', showInfo);
  showInfo();

  $('#pf-both').addEventListener('click', async () => {
    const item = state.items[$('#pf-select').value];
    const params = collectParams($('#pf-info'), item);
    $('#pf-out').innerHTML = '<div class="text-sm text-slate-400">Running EXPLAIN ANALYZE twice per mode (warm-up + measured)…</div>';
    try {
      const withIdx = await api(`/api/explain/${item.id}`, { mode: 'with_index', params });
      const without = await api(`/api/explain/${item.id}`, { mode: 'without_index', params });
      $('#pf-out').innerHTML = comparePlans(withIdx, without, 'With index', 'Without index (dropped inside a rolled-back transaction)');
    } catch (e) { $('#pf-out').innerHTML = errorBox(e.pg || { message: e.message }); }
  });
  $('#pf-compare').addEventListener('click', async () => {
    const item = state.items[$('#pf-select').value];
    const other = state.items[item.compare];
    const params = collectParams($('#pf-info'), item);
    $('#pf-out').innerHTML = '<div class="text-sm text-slate-400">Running both formulations…</div>';
    try {
      const a = await api(`/api/explain/${item.id}`, { mode: 'with_index', params });
      const b = await api(`/api/explain/${other.id}`, { mode: 'with_index', params });
      const a2 = await api(`/api/explain/${item.id}`, { mode: 'without_index', params });
      const b2 = await api(`/api/explain/${other.id}`, { mode: 'without_index', params });
      $('#pf-out').innerHTML = `<h3 class="font-semibold mb-2">Both with the index</h3>${comparePlans(a, b, item.title, other.title)}
        <h3 class="font-semibold mt-6 mb-2">Both without ${esc(item.index)}</h3>${comparePlans(a2, b2, item.title, other.title)}`;
    } catch (e) { $('#pf-out').innerHTML = errorBox(e.pg || { message: e.message }); }
  });
}

function planColumn(p, label, maxMs) {
  const nodeCls = node => /Seq Scan/.test(node.node_type) ? 'node-seq' : /Index|Bitmap/.test(node.node_type) ? 'node-idx' : 'node-other';
  const buffers = (p.shared_hit || 0) + (p.shared_read || 0);
  return `<div class="bg-white border border-slate-200 rounded-xl p-4 min-w-0 fade-in">
    <div class="font-semibold text-sm mb-3">${esc(label)}</div>
    <div class="space-y-2 text-sm">
      <div><div class="flex justify-between"><span class="text-slate-500">Execution</span><b>${fmtMs(p.execution_ms)}</b></div>
        <div class="bg-slate-100 rounded-full"><div class="bar ${p.uses_index ? 'bg-brand-500' : 'bg-orange-400'}" style="width:${Math.max(2, (p.execution_ms / maxMs) * 100)}%"></div></div></div>
      <div class="flex justify-between"><span class="text-slate-500">Planning</span><span>${fmtMs(p.planning_ms)}</span></div>
      <div class="flex justify-between"><span class="text-slate-500">Buffers (8 kB pages)</span><span>${buffers.toLocaleString()} <span class="text-xs text-slate-400">hit ${p.shared_hit ?? 0} / read ${p.shared_read ?? 0}</span></span></div>
      <div class="flex justify-between"><span class="text-slate-500">Estimated total cost</span><span>${p.total_cost}</span></div>
      <div class="flex justify-between"><span class="text-slate-500">Uses ${esc(p.index || '')}?</span><span>${p.uses_index ? '<b class="text-brand-700">yes</b>' : '<b class="text-orange-600">no</b>'}</span></div>
    </div>
    <div class="mt-3 space-y-1">${p.nodes.map(nd => `
      <div class="${nodeCls(nd)} rounded px-2 py-1 text-xs" style="margin-left:${nd.depth * 12}px">
        <b>${esc(nd.node_type)}</b>${nd.relation ? ` on <span class="font-mono">${esc(nd.relation)}</span>` : ''}${nd.index ? ` using <span class="font-mono">${esc(nd.index)}</span>` : ''}
        <span class="text-slate-500"> · rows ${nd.actual_rows}${nd.loops > 1 ? ` × ${nd.loops} loops` : ''} · ${fmtMs(nd.actual_ms)}</span>
        ${nd.rows_removed ? `<span class="text-orange-600"> · ${Number(nd.rows_removed).toLocaleString()} rows removed by filter</span>` : ''}
      </div>`).join('')}</div>
    <details class="mt-3"><summary class="text-xs text-slate-500 cursor-pointer">PostgreSQL text plan</summary><pre class="plan bg-slate-50 border border-slate-200 rounded p-2 mt-1">${esc(p.plan_text)}</pre></details>
    <details class="mt-1"><summary class="text-xs text-slate-500 cursor-pointer">Statements executed</summary>${sqlBlock(p.statements.join('\n'))}</details>
  </div>`;
}

function comparePlans(a, b, labelA, labelB) {
  const maxMs = Math.max(a.execution_ms, b.execution_ms, 0.001);
  const ratio = a.execution_ms && b.execution_ms ? (b.execution_ms / a.execution_ms) : null;
  const verdict = ratio == null ? '' : ratio >= 1.15 ? `<b>${ratio.toFixed(1)}×</b> faster on the left`
    : ratio <= 0.87 ? `<b>${(1 / ratio).toFixed(1)}×</b> faster on the right` : 'about the same speed — the planner did (almost) the same work';
  return `<div class="text-sm text-slate-600 mb-2">${verdict}</div>
    <div class="grid lg:grid-cols-2 gap-4">${planColumn(a, labelA, maxMs)}${planColumn(b, labelB, maxMs)}</div>`;
}

// ---------------------------------------------------------------------------
// Medication Finder drawer
// ---------------------------------------------------------------------------
let finderTimer = null, finderLastSql = null;
function openFinder(open) {
  $('#finder').classList.toggle('translate-x-full', !open);
  $('#finder-backdrop').classList.toggle('hidden', !open);
  if (open) { $('#finder-branch').textContent = branchName(state.branchId); $('#finder-text').focus(); runFinder(); }
}
async function runFinder() {
  const params = {
    branch_id: state.branchId,
    category_id: $('#finder-category').value,
    ingredient_id: $('#finder-ingredient').value,
    search_text: $('#finder-text').value.trim(),
  };
  const box = $('#finder-results');
  try {
    const res = await api('/api/run/d_fn_find_medications_finder', { params });
    finderLastSql = res;
    if (res.error) { box.innerHTML = errorBox(res.error); return; }
    const c = res.columns, idx = name => c.indexOf(name);
    $('#finder-count').textContent = `${res.row_count} result${res.row_count === 1 ? '' : 's'} · ${fmtMs(res.ms)}`;
    box.innerHTML = res.rows.map(r => {
      const stock = r[idx('stock')];
      const stockCls = stock === 0 ? 'bg-red-100 text-red-700' : stock < 20 ? 'bg-amber-100 text-amber-800' : 'bg-brand-100 text-brand-800';
      return `<div class="card bg-white border border-slate-200 rounded-lg p-3 fade-in">
        <div class="flex flex-wrap items-center gap-2"><span class="font-semibold">${esc(r[idx('brand_name')])}</span>
          <span class="text-xs text-slate-500">${esc(String(r[idx('dosage_form')]).toLowerCase())} · ${r[idx('pack_size')]} per pack</span>
          ${r[idx('requires_prescription')] ? badge('Rx', 'bg-red-50 text-red-700') : badge('OTC', 'bg-slate-100 text-slate-600')}
          ${badge(r[idx('category')], 'bg-indigo-50 text-indigo-700')}
          <span class="flex-1"></span><span class="font-semibold">${esc(r[idx('unit_price')])} ₼</span></div>
        <div class="text-sm text-slate-600 mt-1">${esc(r[idx('composition')])}</div>
        <div class="flex flex-wrap items-center gap-2 mt-2 text-xs">
          ${badge(`stock ${stock}`, stockCls)}
          <span class="text-slate-500">${r[idx('shelves')] ? '📍 ' + esc(r[idx('shelves')]) : 'not stocked at this branch'}</span>
          ${r[idx('nearest_expiry')] ? `<span class="text-slate-500">· nearest expiry ${esc(r[idx('nearest_expiry')])}</span>` : ''}</div></div>`;
    }).join('') || '<div class="text-sm text-slate-400">No medication matches.</div>';
    if (!$('#finder-sql').classList.contains('hidden')) showFinderSql();
  } catch (e) { box.innerHTML = errorBox(e.pg || { message: e.message }); }
}
function showFinderSql() {
  if (!finderLastSql) return;
  const p = finderLastSql.params;
  $('#finder-sql').innerHTML = `${sqlBlock(finderLastSql.sql)}
    <div class="text-xs text-slate-500 mt-1">Parameters: ${Object.entries(p).map(([k, v]) => `<code>${esc(k)} = ${v === null ? 'NULL' : esc(JSON.stringify(v))}</code>`).join(', ')}
    — sent separately from the SQL text (no string formatting).</div>`;
}

// ---------------------------------------------------------------------------
// DB status + startup
// ---------------------------------------------------------------------------
async function checkHealth() {
  const el = $('#db-status');
  try {
    const res = await fetch('/api/health');
    const hres = await res.json().catch(() => ({}));
    if (!res.ok || !hres.ok) throw new Error(hres.error_text || (hres.error && hres.error.message) || res.statusText);
    el.innerHTML = `<span class="status-dot bg-brand-500"></span><span class="hidden md:inline">${esc(hres.database)} · ${esc(hres.version.split(' ').slice(0, 2).join(' '))}</span>`;
    el.title = `${hres.version}\n${hres.mode}`;
    state.public = !!hres.public;
    showPublicBanner();
  } catch (e) {
    el.innerHTML = `<span class="status-dot bg-red-500"></span><span class="hidden md:inline text-red-600">DB offline</span>`;
    el.title = e.message;   // full libpq error text from /api/health
  }
}

/** Public deployment: demos still run, but always end in ROLLBACK. */
function showPublicBanner() {
  if (!state.public || $('#public-banner')) return;
  $('#db-status').before(h(`<div id="public-banner" title="The SQL sandbox and committing are disabled here; every demo runs in a transaction that is rolled back."
    class="hidden sm:block text-xs px-2 py-1 rounded-full bg-amber-100 text-amber-800 border border-amber-200">Public demo · read-only</div>`));
}

async function init() {
  renderNav();
  await checkHealth();             // also tells us whether this is the public read-only deployment
  setInterval(checkHealth, 15000);
  try {
    state.branches = await api('/api/branches');
  } catch (e) {
    $('#content').innerHTML = errorBox(e.pg || { message: 'Cannot reach the API: ' + e.message });
    return;
  }
  if (!state.branches.some(b => b.branch_id === state.branchId)) state.branchId = state.branches[0].branch_id;
  const sel = $('#branch-select');
  sel.innerHTML = state.branches.map(b => `<option value="${b.branch_id}">${esc(b.name)}</option>`).join('');
  sel.value = state.branchId;
  sel.addEventListener('change', () => {
    state.branchId = Number(sel.value); safeSet('branchId', state.branchId);
    $('#finder-branch').textContent = branchName(state.branchId);
    renderSection();
    if (!$('#finder').classList.contains('translate-x-full')) runFinder();
  });

  // finder
  api('/api/lookups').then(lk => {
    state.lookups = lk;
    $('#finder-category').innerHTML += lk.categories.map(c => `<option value="${c.category_id}">${esc(c.name)}</option>`).join('');
    $('#finder-ingredient').innerHTML += lk.ingredients.map(i => `<option value="${i.ingredient_id}">${esc(i.name)}</option>`).join('');
  });
  $('#finder-open').addEventListener('click', () => openFinder(true));
  $('#finder-close').addEventListener('click', () => openFinder(false));
  $('#finder-backdrop').addEventListener('click', () => openFinder(false));
  document.addEventListener('keydown', e => { if (e.key === 'Escape') openFinder(false); });
  $('#finder-text').addEventListener('input', () => { clearTimeout(finderTimer); finderTimer = setTimeout(runFinder, 250); });
  $('#finder-category').addEventListener('change', runFinder);
  $('#finder-ingredient').addEventListener('change', runFinder);
  $('#finder-sql-toggle').addEventListener('click', () => {
    const hidden = $('#finder-sql').classList.toggle('hidden');
    $('#finder-sql-toggle').textContent = hidden ? 'show SQL' : 'hide SQL';
    if (!hidden) showFinderSql();
  });

  $('#menu-toggle').addEventListener('click', () => $('#sidebar').classList.toggle('-translate-x-full'));
  window.addEventListener('hashchange', route);
  route();
}

init();
