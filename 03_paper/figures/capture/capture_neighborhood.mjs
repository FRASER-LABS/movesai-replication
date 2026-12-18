// Recapture the five Neighborhood-tab figures (Figures 8a, 8b, 9, 10, A1) as real screenshots of the app.
//   Start the app (Neighborhood tab build) and its API proxy first, then:
//   NBHD_BASE=http://localhost:5237/ node figures/capture/capture_neighborhood.mjs
// Default state: Tompkins County 2024, CO2e, tracts 16 (reference), 10, 20. Injected CSS only changes the
// capture page (hides the app chrome and the "Add a tract" control, un-sticks the map); site code is untouched.
// Writes figures/out/{figure8a,figure8b2,fig_neighborhood_trends,fig_neighborhood_model_error2,fig_neighborhood_robustness}.png
import { chromium } from 'playwright';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';
import { existsSync } from 'node:fs';

const HERE = dirname(fileURLToPath(import.meta.url));
const OUT = resolve(HERE, '../out');
const BASE = process.env.NBHD_BASE ?? 'http://localhost:5237/';
const CHROME = process.env.CHROME_EXE ?? '';
const W = { a: 1130, b: 540, t: 830, d: 640, r: 1000 };
const DSF = 3, VIEW = { width: 1500, height: 1100 };

const CHROME_CSS = `
  .sb, #app-sidebar, .topbar, .page-actions, .health-chip, .search, .me, .sb-foot { display: none !important; }
  .app, .app[data-sb-pos] { grid-template-columns: 1fr !important; }
  .nbhd .nb-add { display: none !important; }
  .nbhd .nb-mapcard { position: static !important; }
  .nb-workspace { align-items: stretch !important; }
  .nb-col-left { display: flex !important; flex-direction: column !important; }
  .nb-col-left > .nb-mapcard { flex: 1 1 auto !important; }
  .nb-mapcard { display: flex !important; flex-direction: column !important; }
  .nb-mapcard .nb-map { flex: 1 1 auto !important; }
  .nb-map-head h2 { padding-left: 40px !important; }  /* room for the a badge */
  .leaflet-control-zoom a { font-size: 22px !important; }
`;
const TRIM_8A = `
  .nb-before-after .nb-ba-row, .nb-before-after ~ * { display: none !important; }
`;
const HIDE_8A = `.nb-o-drivers, .nb-o-budget, .nb-o-trend, .nb-o-robust { display: none !important; }`;
// new two-column layout: stack one panel at a time for the single-card figures
const SOLO = (keep) => `.nb-workspace{display:block !important} .nb-workspace > *, .nb-col-left > *, .nb-results > *{display:none !important} ${keep}{display:block !important} .nb-col-left,.nb-results{display:block !important}`;

const HEADS = '.nb-trend > .nb-card-head, .nbhd section.nb-panel:not(.nb-trend):not(.nb-mapcard) > .nb-card-head{display:none !important}';
const BASES = [BASE];
// Record only: this is how the 2026-12-15 browser capture was made. Stop with one plain sentence when the live app is not reachable.
const reachable = await Promise.all(BASES.map(b => fetch(b, { method: 'HEAD', signal: AbortSignal.timeout(8000) }).then(r => r.ok).catch(() => false)));
if (!reachable.some(Boolean)) { console.error('This script is a record of the 2026-12-15 browser capture and needs the live MOVESAI app, which is not reachable; the captured results are already frozen in figures/data and figures/assets (and figures/out).'); process.exit(1); }
const launchOpts = CHROME && existsSync(CHROME) ? { executablePath: CHROME } : {};
const browser = await chromium.launch(launchOpts);
const ctx = await browser.newContext({ viewport: VIEW, deviceScaleFactor: DSF });
const page = await ctx.newPage();
page.setDefaultTimeout(60000);
await page.goto(BASE + '#/scenarios?tab=neighborhood', { waitUntil: 'domcontentloaded' });
await page.waitForSelector('.nb-compare-row');
await page.waitForTimeout(8000);                       // tiles + tract data
await page.addStyleTag({ content: CHROME_CSS });
await page.getByRole('button', { name: 'Estimate impact' }).click();
for (const re of [/Show 2020-2024 trend/, /Show model error and robustness/]) {   // panels load by default now
  const b = page.getByRole('button', { name: re }); if (await b.count()) await b.first().click();
}
await page.waitForSelector('.nb-robust-card');
await page.waitForSelector('.nb-trend-grid svg');
await page.waitForTimeout(5000);

// union bounding box (page coordinates) of the selectors, padded
async function box(sels, pad = 0) {
  return page.evaluate(([sels, pad]) => {
    let x0 = 1e9, y0 = 1e9, x1 = 0, y1 = 0;
    for (const s of sels) {
      const e = document.querySelector(s); if (!e) throw new Error('missing ' + s);
      const r = e.getBoundingClientRect();
      x0 = Math.min(x0, r.left + scrollX); y0 = Math.min(y0, r.top + scrollY);
      x1 = Math.max(x1, r.right + scrollX); y1 = Math.max(y1, r.bottom + scrollY);
    }
    return { x: Math.max(0, x0 - pad), y: Math.max(0, y0 - pad), width: x1 - x0 + 2 * pad, height: y1 - y0 + 2 * pad };
  }, [sels, pad]);
}
// the page column's CSS width (the app stays in its desktop layout); proportions of each figure follow from it
async function setWidth(px, extra = '') {
  await page.evaluate(([px, extra]) => {
    let t = document.getElementById('fig-w'); if (!t) { t = document.createElement('style'); t.id = 'fig-w'; document.head.appendChild(t); }
    t.textContent = `.nbhd { width: ${px}px !important; max-width: ${px}px !important; } .nb-workspace { width: ${px}px !important; } ${extra}`;
    window.dispatchEvent(new Event('resize'));
  }, [px, extra]);
  await page.waitForTimeout(2500);
}
async function shoot(name, sels, { pad = 0, badge = null, width = null, extra = '' } = {}) {
  if (width) await setWidth(width, extra);
  const c = await box(sels, pad);
  if (badge) await page.evaluate(([b, c]) => {
    const d = document.createElement('div'); d.id = 'fig-badge'; d.textContent = b;
    d.style.cssText = `position:absolute;z-index:99999;left:${c.x + 2}px;top:${c.y + 2}px;width:38px;height:38px;border-radius:50%;background:#000;color:#fff;font:700 26px/38px Inter,Arial,sans-serif;text-align:center`;
    document.body.appendChild(d);
  }, [badge, c]);
  await page.screenshot({ path: resolve(OUT, name), fullPage: true, clip: c });
  await page.evaluate(() => document.getElementById('fig-badge')?.remove());
  console.log(name, Math.round(c.width) + 'x' + Math.round(c.height), (c.width / c.height).toFixed(3));
}

// 8b first (full card), then trim for 8a
await shoot('figure8b2.png', ['.nb-o-whatif'], { pad: 8, badge: 'b', width: W.b, extra: '.nb-o-whatif > h2{padding-left:40px}' + SOLO('.nb-results, .nb-o-whatif') });
await page.addStyleTag({ content: TRIM_8A });
await page.evaluate(c => { const t = document.createElement('style'); t.id = 'hide8a'; t.textContent = c; document.head.appendChild(t); }, HIDE_8A);
await page.waitForTimeout(500);
await shoot('figure8a.png', ['.nb-workspace'], { pad: 8, badge: 'a', width: W.a });
await page.evaluate(() => document.getElementById('hide8a')?.remove());
await shoot('fig_neighborhood_trends.png', ['.nb-trend-legend', '.nb-trend-grid'], { pad: 18, width: W.t, extra: HEADS });
await shoot('fig_neighborhood_model_error2.png', ['.nb-drivers'], { pad: 16, width: W.d, extra: HEADS + SOLO('.nb-col-left, .nb-o-drivers') });
await shoot('fig_neighborhood_robustness.png', ['.nb-budget', '.nb-robust'], { pad: 16, width: W.r, extra: HEADS + '.nb-workspace{display:block !important} .nb-mapcard,.nb-o-drivers,.nb-results,.nb-o-trend{display:none !important} .nb-col-left{display:block !important}' });
await browser.close();
