// Recapture the two public MOVESAI animations at print scale (read-only, guest).
//   node figures/capture/capture_animations.mjs
// wide, short frame: CSS 1200 x 480 (viewport 1256; at <=1200 px the LightGBM page hides its text explainer), deviceScaleFactor 4.2 (5040 px PNGs). Writes figures/assets/anim_{a,b}.png
// + .json sidecars and figures/data/capture_animations.json.
import { chromium } from '../node_modules/playwright/index.mjs';
import { writeFileSync, mkdirSync, existsSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const FIG = resolve(HERE, '..');
const BASES = ['https://movesai.org/'];
const WIDTH = 1256, HEIGHT = 900, DSF = 4.2, FRAME_H = 480;
const SETTLE_MS = 9000;          // fixed settle time after the iframe appears
const SETTINGS_KEY = 'movesai-console:settings:v1';
const SETTINGS = { sidebarPos: 'hidden', sidebarTheme: 'dark', sidebarCollapsed: true, density: 'cozy',
  fontScale: 'md', topbarDensity: 'compact', pageMaxWidth: 'fluid', showStatusStrip: false, showHero: false,
  showSidebarPills: false, showLiveDot: false, consoleLayout: 'full' };
const HIDE = `.sb,#app-sidebar,.topbar,.page-head,.page-actions,.health-chip,.search,.me,.sb-foot{display:none!important}
.app,.app[data-sb-pos]{grid-template-columns:1fr!important}.profile-col{display:none!important}
.animation-frame,.animation-frame iframe{flex:none!important;height:${FRAME_H}px!important;min-height:${FRAME_H}px!important}`;
const JOBS = [
  { key: 'a', route: '#/animations/fleet-flow', file: 'anim_a.png',
    collapse: '.panel-collapse-head',
    method: 'Fleet-flow runs continuously and has no pause control; the County / Vehicle type side panel is collapsed (one click on its header, guest, read-only) so the emissions tower is visible; frame taken right after the collapse, about 9-11 s after the iframe appears (year slider at its initial year).' },
  { key: 'b', route: '#/animations/lightgbm', file: 'anim_b.png',
    method: 'LightGBM animation starts paused at its initial year; frame taken a fixed 9 s after the iframe appears, no Play press.' },
];

async function headerDate(url) {
  const r = await fetch(url, { method: 'HEAD' });
  return { status: r.status, date: r.headers.get('date') };
}
let base = null;
for (const b of BASES) { try { const h = await headerDate(b); if (h.status === 200) { base = b; break; } } catch {} }
if (!base) { console.error('This script is a record of the 2026-12-15 browser capture and needs the live MOVESAI app, which is not reachable; the captured results are already frozen in figures/data and figures/assets.'); process.exit(1); }

const browser = await chromium.launch({ args: ['--no-sandbox'] });
const ctx = await browser.newContext({ viewport: { width: WIDTH, height: HEIGHT }, deviceScaleFactor: DSF });
await ctx.addInitScript(p => localStorage.setItem(p.k, JSON.stringify(p.s)), { k: SETTINGS_KEY, s: SETTINGS });
const page = await ctx.newPage();
page.setDefaultTimeout(90000);
mkdirSync(resolve(FIG, 'assets'), { recursive: true });
const out = { base, captures: {} };
for (const j of JOBS) {
  const url = base + j.route;
  await page.goto(url, { waitUntil: 'domcontentloaded' });
  await page.addStyleTag({ content: HIDE });
  await page.waitForSelector('.animation-frame iframe');
  await page.waitForTimeout(SETTLE_MS);
  if (j.collapse) {
    // collapse the side panel only if the page left it open; verify the state afterwards
    const head = page.frameLocator('.animation-frame iframe').first().locator(j.collapse).first();
    for (let k = 0; k < 2 && (await head.getAttribute('aria-expanded')) === 'true'; k++) {
      await head.click(); await page.waitForTimeout(1500);
    }
    if ((await head.getAttribute('aria-expanded')) === 'true') throw new Error('side panel still expanded');
  }
  const loc = page.locator('.animation-frame').first();
  const box = await loc.boundingBox();
  const hd = await headerDate(base);
  await loc.screenshot({ path: resolve(FIG, 'assets', j.file) });
  const side = { url, viewport: { width: WIDTH, height: HEIGHT }, deviceScaleFactor: DSF, frame_height_override_css: FRAME_H,
    frame_css: { width: Math.round(box.width), height: Math.round(box.height) },
    frame_method: j.method, ui_state: j.collapse ? { collapsed: j.collapse } : {}, settle_ms: SETTLE_MS,
    print_adjustment: "CSS filter brightness(1.6) applied uniformly to both frames in figures/src/fig_animations.html; caption says 'brightened for print'; no content altered (the animation pages expose no exposure or light-theme control)", http_date_utc: hd.date, file: 'assets/' + j.file };
  writeFileSync(resolve(FIG, 'assets', j.file.replace('.png', '.json')), JSON.stringify(side, null, 2));
  out.captures[j.key] = side;
  console.log('wrote', j.file, side.frame_css);
}
writeFileSync(resolve(FIG, 'data', 'capture_animations.json'), JSON.stringify(out, null, 2));
await browser.close();
