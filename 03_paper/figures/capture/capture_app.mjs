// Recapture the MOVESAI Calculator and Timeseries views for Figure 5 (read-only guest use).
//   node figures/capture/capture_app.mjs
// Writes figures/assets/app_{calculator,timeseries}.png (+ .json sidecars) and figures/data/capture_app.json.
import { chromium } from 'playwright';
import { writeFileSync, mkdirSync, readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const FIG = resolve(HERE, '..');
const ASSETS = resolve(FIG, 'assets'), DATA = resolve(FIG, 'data');
mkdirSync(ASSETS, { recursive: true });

const BASES = ['https://movesai.org/'];
// Record only: this is how the 2026-12-15 browser capture was made. Stop with one plain sentence when the live app is not reachable.
const reachable = await Promise.all(BASES.map(b => fetch(b, { method: 'HEAD', signal: AbortSignal.timeout(8000) }).then(r => r.ok).catch(() => false)));
if (!reachable.some(Boolean)) { console.error('This script is a record of the 2026-12-15 browser capture and needs the live MOVESAI app, which is not reachable; the captured results are already frozen in figures/data and figures/assets (and figures/out).'); process.exit(1); }
const VIEWPORT = { width: 800, height: 1400 };  // desktop layout (phone layout is below 768 px)
const ZOOM = 1.15;                              // CSS zoom on <html>; viewport stays 800 so media queries are unchanged
const DSF = 3;
const PRINT_PT = 468;                           // panels print at the full 6.5 in width (stacked)
const SETTINGS_KEY = 'movesai-console:settings:v1';

const CHROME_CSS = `
  .sb, #app-sidebar, .topbar, .page-head, .page-actions, .health-chip, .search, .me, .sb-foot { display: none !important; }
  .app, .app[data-sb-pos] { grid-template-columns: 1fr !important; }
  html { zoom: ${ZOOM}; }
`;
const HIDE_CSS = `
  .status-chip, .scen-explainer, .hint, .interval-toggle, .action-bar, .help-tip-wrap, [data-testid="calc-scope-note"] { display: none !important; }
`;
const CALC_CSS = `
  .calc-input > .scen-card-head { display: none !important; }
  .scenarios-calculator > .scen-card { display: none !important; }
  .calc-shell { gap: 8px !important; }
  .dim-grid { display: grid !important; grid-template-columns: repeat(4, 1fr) !important; gap: 8px !important; }
  .metric-stack-col { display: grid !important; grid-template-columns: repeat(3, 1fr) !important; gap: 8px !important; }
  .metric-stack-col > .accent-meta { display: none !important; }
`;
// applied after the selectors are set (the app's own controls), so the panel opens on the answer
const CALC_TRIM_CSS = `
  .calc-input .form-grid.g2, .calc-input .scen-scope { display: none !important; }
`;
const TS_CSS = `
  .controls-duo { display: none !important; }
  .scenarios-timeseries > .scen-card:not(.scen-ts-card) .scen-card-head { display: none !important; }
  .condition-row .btn-danger, .condition-list > .btn, .condition-row .muted { display: none !important; }
  .scen-ts-card .scen-card-head { display: none !important; }
  .scen-ts-card .profile-box, .scen-ts-card .metric-stack-col, .scen-ts-card .kpi-row { display: none !important; }
  .condition-grid { grid-template-columns: 1fr 1.4fr 1fr !important; }
`;

async function openApp(browser, hash, onResponse) {
  for (const base of BASES) {
    const ctx = await browser.newContext({ viewport: VIEWPORT, deviceScaleFactor: DSF });
    await ctx.addInitScript(([k, v]) => localStorage.setItem(k, v), [SETTINGS_KEY, JSON.stringify({
      sidebarPos: 'hidden', sidebarCollapsed: true, showHero: false, showStatusStrip: false,
      defaultGeoid: '36109', defaultYear: '2026', defaultPollutant: '98', defaultAggregation: 'overall' })]);
    const page = await ctx.newPage();
    page.setDefaultTimeout(90000);
    if (onResponse) page.on('response', onResponse);
    const resp = await page.goto(base + hash, { waitUntil: 'domcontentloaded' });
    try {
      await page.waitForSelector('.scenarios-calculator, .scenarios-timeseries', { timeout: 60000 });
      return { page, base, httpDate: resp.headers()['date'], status: resp.status() };
    } catch (e) { await ctx.close(); }
  }
  throw new Error('app did not load on any base URL');
}

// Smallest visible text in the clip, in effective CSS px (computed font-size x page zoom; SVG text x viewBox scale).
async function measureText(page, clip) {
  return page.evaluate((clip) => {
    const t = document.createElement('div');
    t.style.cssText = 'position:absolute;width:100px;height:1px;visibility:hidden';
    document.body.appendChild(t);
    const k = t.getBoundingClientRect().width / 100;   // zoom actually applied
    t.remove();
    const sy = window.scrollY;
    const inClip = (r) => r.width > 0 && r.height > 0 && r.right > clip.x && r.left < clip.x + clip.width && r.bottom + sy > clip.y && r.top + sy < clip.y + clip.height;
    const visible = (el) => { const s = getComputedStyle(el); return s.display !== 'none' && s.visibility !== 'hidden' && s.opacity !== '0'; };
    const seen = [];
    const add = (el, text, fs) => seen.push({ text: text.trim().slice(0, 40), cls: String((el.className && el.className.baseVal !== undefined) ? el.className.baseVal : el.className || el.tagName), px: +fs.toFixed(2) });
    const w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
    for (let n = w.nextNode(); n; n = w.nextNode()) {
      if (!n.textContent.trim()) continue;
      const el = n.parentElement;
      if (!el || ['SCRIPT', 'STYLE', 'OPTION'].includes(el.tagName) || !visible(el)) continue;
      const rg = document.createRange(); rg.selectNodeContents(n);
      if (!inClip(rg.getBoundingClientRect())) continue;
      let fs = parseFloat(getComputedStyle(el).fontSize) * k;
      const svg = el.closest('svg');
      if (svg && svg.viewBox && svg.viewBox.baseVal && svg.viewBox.baseVal.width) fs *= svg.getBoundingClientRect().width / svg.viewBox.baseVal.width / k;
      add(el, n.textContent, fs);
    }
    for (const s of document.querySelectorAll('select, input')) {
      if (!visible(s) || !inClip(s.getBoundingClientRect())) continue;
      const txt = s.tagName === 'SELECT' ? ((s.selectedOptions[0] || {}).textContent || '') : (s.value || '');
      if (txt.trim()) add(s, txt, parseFloat(getComputedStyle(s).fontSize) * k);
    }
    seen.sort((a, b) => a.px - b.px);
    return { appliedZoom: k, smallest: seen.slice(0, 5), nTextItems: seen.length };
  }, clip);
}

async function unionClip(page, selectors, pad = 6) {
  return page.evaluate(({ selectors, pad }) => {
    let x0 = 1e9, y0 = 1e9, x1 = 0, y1 = 0;
    for (const sel of selectors) for (const el of document.querySelectorAll(sel)) {
      const r = el.getBoundingClientRect(); if (!r.width || !r.height) continue;
      x0 = Math.min(x0, r.left); y0 = Math.min(y0, r.top + scrollY); x1 = Math.max(x1, r.right); y1 = Math.max(y1, r.bottom + scrollY);
    }
    return { x: Math.max(0, Math.floor(x0 - pad)), y: Math.max(0, Math.floor(y0 - pad)), width: Math.ceil(x1 - x0 + 2 * pad), height: Math.ceil(y1 - y0 + 2 * pad) };
  }, { selectors, pad });
}

const TS_TRIM_CSS = `
  .scenarios-timeseries { gap: 6px !important; row-gap: 6px !important; }
  .scenarios-timeseries > .scen-card .scen-card-body { padding-bottom: 8px !important; }
  .condition-row { margin-bottom: 0 !important; }
  .scenarios-timeseries > .scen-card:not(.scen-ts-card) > .scen-card-body { padding: 8px !important; }
  .scen-ts-card .recharts-responsive-container { height: 250px !important; min-height: 0 !important; }
  .scen-ts-card, .scen-ts-card .scen-card-body, .scen-ts-card *:has(> .recharts-responsive-container),
  .scen-ts-card *:has(* > .recharts-responsive-container) { height: auto !important; min-height: 0 !important; grid-template-rows: none !important; }
  .scenarios-timeseries > .scen-card:not(.scen-ts-card), .condition-list { min-height: 0 !important; padding-bottom: 0 !important; margin-bottom: 0 !important; }
`;

// Plot-area box, axis ticks and the two curves' vertex pixels, in CSS px relative to the screenshot clip.
async function chartGeometry(page, clip) {
  return page.evaluate((clip) => {
    const svg = document.querySelector('.scen-ts-card svg.recharts-surface');
    const r = svg.getBoundingClientRect(), sy = window.scrollY;
    const sc = r.width / svg.viewBox.baseVal.width;
    const X = (x) => +(r.left + x * sc - clip.x).toFixed(2), Y = (y) => +(r.top + sy + y * sc - clip.y).toFixed(2);
    const cr = svg.querySelector('clipPath rect');
    const bx = +cr.getAttribute('x'), by = +cr.getAttribute('y'), bw = +cr.getAttribute('width'), bh = +cr.getAttribute('height');
    const plot = { left: X(bx), top: Y(by), right: X(bx + bw), bottom: Y(by + bh), svg_box: [bx, by, bw, bh], svg_scale: +sc.toFixed(4) };
    const curves = {};
    for (const p of svg.querySelectorAll('path.recharts-line-curve')) {
      const nums = p.getAttribute('d').match(/-?\d+(\.\d+)?/g).map(Number);
      const pts = [[nums[0], nums[1]]];
      for (let i = 2; i + 5 < nums.length; i += 6) pts.push([nums[i + 4], nums[i + 5]]);
      curves[p.getAttribute('name')] = { stroke: p.getAttribute('stroke'), svg_pts: pts, px: pts.map(([x, y]) => [X(x), Y(y)]) };
    }
    const texts = [...svg.querySelectorAll('text')].map((t) => {
      const tr = t.getBoundingClientRect();
      return { label: t.textContent, left_px: +(tr.left - clip.x).toFixed(2), right_px: +(tr.right - clip.x).toFixed(2), cy_px: +((tr.top + tr.bottom) / 2 + sy - clip.y).toFixed(2), cx_px: +((tr.left + tr.right) / 2 - clip.x).toFixed(2) };
    });
    const yticks = texts.filter((t) => /K$|M$/.test(t.label) || /^\d+$/.test(t.label) && +t.label > 3000);
    const xticks = texts.filter((t) => /^20\d\d$/.test(t.label));
    const gridY = [...svg.querySelectorAll('.recharts-cartesian-grid-horizontal line')].map((l) => Y(+l.getAttribute('y1')));
    return { plot_px: plot, curves, yticks, xticks, grid_y_px: gridY, clip_css: { width: clip.width, height: clip.height } };
  }, clip);
}

// Plotted series by year, from the API bodies the page fetched. Verified against the curve pixels.
function buildSeries(calls, chart, chosen) {
  const cond = chosen.condition;
  const st = (cond['Source type'].match(/\((\d+)\)/) || [])[1], ft = (cond['Fuel type'].match(/\((\d+)\)/) || [])[1];
  const byYear = {};
  for (const c of calls) {
    const yr = (c.req.data[0] || {}).year;
    const o = (byYear[yr] = byYear[yr] || { year: yr });
    if (c.path.endsWith('baseline')) {
      const rows = c.body.data, sel = rows.filter((r) => r.sourcetype === st && r.fueltype === ft);
      o.baseline_total_us_tons = rows.reduce((a, r) => a + r.emissions, 0);
      o.baseline_rows = rows.length;
      o.baseline_selected_rows_us_tons = sel.reduce((a, r) => a + r.emissions, 0);
      o.baseline_selected_rows_n = sel.length;
      o.baseline_selected_vmt = sel.reduce((a, r) => a + r.vmt, 0);
    } else {
      o.scenario_model_rows_us_tons = c.body.predictions.reduce((a, b) => a + b, 0);
      o.scenario_model_rows_n = c.body.predictions.length;
      o.scenario_model_vmt = c.req.data.reduce((a, r) => a + r.vmt, 0);
    }
  }
  const years = Object.values(byYear).sort((a, b) => a.year - b.year);
  for (const o of years) if (o.baseline_total_us_tons != null && o.scenario_model_rows_us_tons != null)
    o.scenario_total_us_tons = o.baseline_total_us_tons - o.baseline_selected_rows_us_tons + o.scenario_model_rows_us_tons;
  // calibrate pixel y -> value on the baseline curve, then read both curves from the pixels as a cross-check
  const bl = chart.curves.Baseline.svg_pts, sc = chart.curves.Scenario.svg_pts;
  const x0 = bl[0][0], x1 = bl[bl.length - 1][0], yrs = Object.keys(byYear).map(Number);
  const firstYear = Math.min(...yrs) - 1;                        // the chart starts one year before the first fetched year
  const yearOfX = (x) => Math.round(firstYear + (x - x0) / (x1 - x0) * (bl.length - 1));
  const pts = bl.map(([x, y]) => ({ y, year: yearOfX(x) })).filter((p) => byYear[p.year] && byYear[p.year].baseline_total_us_tons != null);
  const L = Math.log;
  let a = 0, b = 0;
  if (pts.length >= 2) {
    const n = pts.length, my = pts.reduce((s, p) => s + p.y, 0) / n, mv = pts.reduce((s, p) => s + L(byYear[p.year].baseline_total_us_tons), 0) / n;
    b = pts.reduce((s, p) => s + (p.y - my) * (L(byYear[p.year].baseline_total_us_tons) - mv), 0) / pts.reduce((s, p) => s + (p.y - my) ** 2, 0);
    a = mv - b * my;
  }
  const val = (y) => Math.exp(a + b * y);
  const [, by, , bh] = chart.plot_px.svg_box;
  const resid = pts.map((p) => +(val(p.y) - byYear[p.year].baseline_total_us_tons).toFixed(2));
  const pixelRead = bl.map(([x, y], i) => ({ year: yearOfX(x), baseline: +val(y).toFixed(1), scenario: +val(sc[i][1]).toFixed(1) }));
  return {
    unit: 'US tons CO2e, Tompkins County NY, all vehicles (plotted totals)',
    selected_condition: cond, source_type_code: st, fuel_type_code: ft,
    api_paths: [...new Set(calls.map((c) => c.path))], n_api_calls: calls.length,
    scenario_rule_check: 'scenario = baseline total - baseline of selected rows + model output for the selected rows',
    by_year: years,
    y_axis_scale: 'logarithmic (tick spacing in pixels is equal for equal ratios); calibrated on the five fetched baseline totals',
    y_axis_domain_from_pixels: { min: +val(by + bh).toFixed(1), max: +val(by).toFixed(1), calibration_residuals_us_tons: resid },
    pixel_read: pixelRead,
  };
}

async function shoot(page, clip, file) {
  await page.mouse.move(0, 0);
  await page.waitForTimeout(400);
  await page.screenshot({ path: file, clip, fullPage: true, animations: 'disabled' });
}

const pt = (px, widthCss) => +(px * PRINT_PT / widthCss).toFixed(2);

function sidecar(name, base, hash, meta, chosen, clip, text, overrides) {
  const small = text.smallest[0];
  return {
    png: 'assets/' + name + '.png', url: base + hash, base_url: base, http_status: meta.status, http_date_utc: meta.httpDate,
    viewport: VIEWPORT, css_zoom: ZOOM, layout_width_css: +(VIEWPORT.width / ZOOM).toFixed(1), deviceScaleFactor: DSF,
    layout: 'desktop layout (phone layout starts below 768 px); viewport width 800 kept, CSS zoom on html',
    selectors_chosen: chosen, crop_box_css: clip, png_expected_px: [clip.width * DSF, clip.height * DSF],
    text_check: { ...text, captured_css_width: clip.width, print_width_pt: PRINT_PT, smallest_px: small.px,
      smallest_pt: pt(small.px, clip.width), pass_7pt: pt(small.px, clip.width) >= 7 },
    css_overrides: overrides,
  };
}

// --calculator-only: recapture panel a (Calculator) only; Timeseries sidecar and data are kept as they are.
// CHROMIUM_PATH: use this Chromium instead of Playwright's own (a fresh browser, not a shared one).
const CAL_ONLY = process.argv.includes('--calculator-only');
const browser = await chromium.launch(process.env.CHROMIUM_PATH ? { executablePath: process.env.CHROMIUM_PATH } : {});
const out = CAL_ONLY ? JSON.parse(readFileSync(resolve(DATA, 'capture_app.json'), 'utf8')) : {};

// ---------------- Calculator ----------------
{
  const hash = '#/scenarios?tab=calculator';
  const app = await openApp(browser, hash);
  const page = app.page;
  await page.addStyleTag({ content: CHROME_CSS + HIDE_CSS + CALC_CSS });
  await page.waitForTimeout(3000);
  const sel = page.locator('.scenarios-calculator select');
  await sel.nth(0).selectOption('98');
  await sel.nth(1).selectOption('2026');
  await page.waitForFunction(() => /2026/.test((document.querySelector('.calc-display .expr') || {}).textContent || ''), null, { timeout: 60000 });
  await page.waitForTimeout(4000);
  const chosen = await page.evaluate(() => {
    const sels = document.querySelectorAll('.scenarios-calculator select');
    return {
      pollutant: sels[0].selectedOptions[0].textContent, year: sels[1].selectedOptions[0].textContent,
      scope: (document.querySelector('.scen-scope') || {}).innerText,
      dimension_filters: [...document.querySelectorAll('.dim-grid select')].map(s => s.closest('label').innerText.split('\n')[0] + ': ' + s.selectedOptions[0].textContent),
      display_expr: document.querySelector('.calc-display .expr').textContent,
      readout: document.querySelector('.calc-display .readout').textContent,
      unit: document.querySelector('.calc-display .unit').textContent,
      cards: [...document.querySelectorAll('.calc-results .profile-box')].map(b => b.innerText.replace(/\s+/g, ' ')),
    };
  });
  await page.addStyleTag({ content: CALC_TRIM_CSS });
  await page.waitForTimeout(1000);
  const clip = await unionClip(page, ['.calc-input', '.calc-results']);
  const text = await measureText(page, clip);
  // element boxes in CSS px relative to the crop, so annotations are placed from data rather than by eye
  const boxes = await page.evaluate((clip) => {
    const sy = window.scrollY;
    const bx = (el) => { const r = el.getBoundingClientRect(); return { left: +(r.left - clip.x).toFixed(2), top: +(r.top + sy - clip.y).toFixed(2), right: +(r.right - clip.x).toFixed(2), bottom: +(r.bottom + sy - clip.y).toFixed(2) }; };
    const cards = [...document.querySelectorAll('.calc-results .profile-box')].filter((b) => b.getBoundingClientRect().width > 0);
    return { county_total_card: bx(document.querySelector('.calc-display')), vehicle_filters_row: bx(document.querySelector('.dim-grid')),
      result_cards: cards.map((c) => ({ eyebrow: c.querySelector('.eyebrow') ? c.querySelector('.eyebrow').textContent : '', ...bx(c) })) };
  }, clip);
  await shoot(page, clip, resolve(ASSETS, 'app_calculator.png'));
  out.calculator = sidecar('app_calculator', app.base, hash, app, chosen, clip, text,
    'chrome hidden; pollutant, year and county selectors hidden (the result card names them); breakdown table hidden; four dimension filters in one row; three result cards (emissions, vehicles, VMT) in one row; query card hidden');
  out.calculator.boxes_px = boxes;
  writeFileSync(resolve(ASSETS, 'app_calculator.json'), JSON.stringify(out.calculator, null, 2));
  await page.context().close();
}

// ---------------- Timeseries ----------------
if (!CAL_ONLY) {
  const hash = '#/scenarios?tab=timeseries';
  // Record what the page fetches when Compute runs: URL path + JSON body only (never request headers, keys or tokens).
  const calls = [];
  const onResponse = async (r) => {
    try {
      const u = new URL(r.url());
      if (r.request().method() !== 'POST' || !/\/ml\/(emissions\/baseline|predict\/batch|predict\/delta)$/.test(u.pathname)) return;
      const req = JSON.parse(r.request().postData() || '{}'), body = await r.json();
      calls.push({ path: u.pathname.replace(/^.*\/ml\//, '/ml/'), req, body });
    } catch (e) { /* ignore non-JSON */ }
  };
  const app = await openApp(browser, hash, onResponse);
  const page = app.page;
  await page.addStyleTag({ content: CHROME_CSS });
  await page.waitForTimeout(2000);
  await page.getByRole('button', { name: /Add condition/ }).click();
  const cond = page.locator('.condition-row').first();
  await cond.waitFor({ state: 'visible', timeout: 15000 });
  await cond.locator('label').filter({ hasText: 'Source type' }).locator('select').selectOption('21');
  // Card 2026-10-02-209: a 15% cut (default is 10%) so the scenario band separates from the baseline band.
  await cond.locator('label').filter({ hasText: /^Value/ }).locator('input').fill('15');
  await page.getByRole('button', { name: /Compute/ }).click();
  await page.waitForSelector('.scen-ts-card', { timeout: 90000 });
  await page.waitForTimeout(8000);
  await page.addStyleTag({ content: HIDE_CSS + TS_CSS });
  await page.waitForTimeout(2500);
  const chosen = await page.evaluate(() => {
    const o = {};
    for (const l of document.querySelector('.condition-row').querySelectorAll('label')) {
      const s = l.querySelector('select'), i = l.querySelector('input');
      o[l.querySelector('span').textContent] = s ? s.selectedOptions[0].textContent : i.value;
    }
    const first = document.querySelectorAll('.scenarios-timeseries select')[0];
    return { condition: o, scope: (document.querySelector('.scen-scope') || {}).innerText,
      pollutant_select_first: first && first.selectedOptions[0].textContent };
  });
  await page.addStyleTag({ content: TS_TRIM_CSS });
  await page.waitForTimeout(1500);
  const clip = await unionClip(page, ['.scenarios-timeseries > .scen-card']);
  const text = await measureText(page, clip);
  const chart = await chartGeometry(page, clip);
  await shoot(page, clip, resolve(ASSETS, 'app_timeseries.png'));
  out.timeseries = sidecar('app_timeseries', app.base, hash, app, chosen, clip, text,
    'chrome hidden; query and scope cards hidden; condition row kept; KPI cards under the chart hidden; condition fields in 3 columns');
  out.timeseries.source_type_selected = chosen.condition['Source type'];
  out.timeseries.series = buildSeries(calls, chart, chosen);
  out.timeseries.chart_px = chart;
  out.timeseries.css_overrides += '; gap between condition card and chart trimmed, condition card padding trimmed, chart container 250 px tall (TS_TRIM_CSS)';
  writeFileSync(resolve(ASSETS, 'app_timeseries.json'), JSON.stringify(out.timeseries, null, 2));
  await page.context().close();
}

writeFileSync(resolve(DATA, 'capture_app.json'), JSON.stringify(out, null, 2));
// Paper macros for numbers printed in the two panels (read by results_a.tex and fig_app.tex).
{
  const ms = /([\d,.]+)\s*ms/.exec(out.calculator.selectors_chosen.unit);
  if (!ms) throw new Error('no "N ms" in the Calculator readout: ' + out.calculator.selectors_chosen.unit);
  const yt = out.timeseries.chart_px.yticks.slice().sort((a, b) => b.cy_px - a.cy_px)[0].label;
  writeFileSync(resolve(FIG, '..', 'results', 'block', '_app_capture.tex'),
    '% Written by figures/capture/capture_app.mjs: numbers printed in Figure 2 as captured (a: time shown by the app; b: first y tick).\n' +
    '\\newcommand{\\StatAppCalcMs}{' + ms[1].replace(/,/g, '') + '}\n' +
    '\\newcommand{\\StatAppAxisStart}{' + yt + '}\n');
}
await browser.close();
for (const k of Object.keys(out)) {
  const o = out[k];
  console.log(k, JSON.stringify({ crop: o.crop_box_css, smallest: o.text_check.smallest.slice(0, 3), pt: o.text_check.smallest_pt, ok: o.text_check.pass_7pt, date: o.http_date_utc, k: o.text_check.appliedZoom }));
}
