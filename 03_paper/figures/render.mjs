#!/usr/bin/env node
/* =============================================================================
   Render HTML figures to print-resolution PNGs.

     node figures/render.mjs            # render every figure in the manifest
     node figures/render.mjs county     # render figures whose id matches

   Each figure is an HTML file under figures/src/. The renderer:
     1. injects the figure's data file(s) as window.FIGDATA (so the HTML stays
        static and the numbers stay traceable to the pipeline JSON),
     2. waits for window.FIG_READY (figures set it once drawing finishes),
     3. screenshots the #fig element at deviceScaleFactor 3 (≈300 dpi at the
        authored CSS width),
     4. writes the manifest `out` path (relative to 03_paper, by
      convention figures/out/<name>.png), checks the PNG is exactly 3x the
      authored width, and fails loudly on any page error.

   Data under figures/data/ is the frozen copy used for the paper; each file's
   .meta.json records the source commit and snapshot fingerprint.
   ============================================================================= */
import { chromium } from 'playwright';
import { readFileSync, existsSync, mkdirSync, openSync, readSync, closeSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const ROOT = resolve(HERE, '..');
const MANIFEST = JSON.parse(readFileSync(resolve(HERE, 'manifest.json'), 'utf8'));

const filter = process.argv[2];
const jobs = MANIFEST.figures.filter(f => !filter || f.id.includes(filter));
if (!jobs.length) {
  console.error(`no figures match "${filter}"`);
  process.exit(1);
}

/* Chromium location. The dev container ships one at a fixed path; a Windows or
   macOS checkout has Playwright's own download instead, which Playwright finds
   on its own when executablePath is omitted. Hardcoding the container path made
   this script container-only, so the figures could not be re-rendered from the
   machine they are authored on. Override with FIGURE_CHROMIUM if needed. */
const CHROMIUM = process.env.FIGURE_CHROMIUM
  || (existsSync('/opt/pw-browsers/chromium') ? '/opt/pw-browsers/chromium' : undefined);

const browser = await chromium.launch({
  ...(CHROMIUM ? { executablePath: CHROMIUM } : {}),
  args: ['--no-sandbox', '--font-render-hinting=none'],
});

/* PNG IHDR: width is the big-endian uint32 at byte 16. */
function pngWidth(path) {
  const fd = openSync(path, 'r'); const b = Buffer.alloc(24);
  readSync(fd, b, 0, 24, 0); closeSync(fd);
  return b.readUInt32BE(16);
}

let failed = 0;
for (const fig of jobs) {
  const src = resolve(HERE, 'src', fig.src);
  const out = resolve(ROOT, fig.out);
  mkdirSync(dirname(out), { recursive: true });

  const data = {}, meta = {};
  for (const [key, file] of Object.entries(fig.data || {})) {
    const p = resolve(HERE, 'data', file);
    if (!existsSync(p)) throw new Error(`${fig.id}: missing data file ${file} (figures/data is the frozen input set)`);
    data[key] = JSON.parse(readFileSync(p, 'utf8'));
    /* sibling provenance written by sync_paper_inputs.sh -> window.FIGMETA.<key> */
    if (existsSync(p + '.meta.json')) meta[key] = JSON.parse(readFileSync(p + '.meta.json', 'utf8'));
  }

  const page = await browser.newPage({
    viewport: { width: fig.width || 940, height: fig.height || 600 },
    deviceScaleFactor: 3,
  });
  const errors = [];
  page.on('pageerror', e => errors.push(String(e.message)));
  page.on('console', m => { if (m.type() === 'error') errors.push(m.text()); });

  await page.addInitScript(([d, m]) => { window.FIGDATA = d; window.FIGMETA = m; }, [data, meta]);
  await page.goto('file://' + src, { waitUntil: 'domcontentloaded' });
  await page.waitForFunction(() => window.FIG_READY === true, { timeout: 15000 })
    .catch(() => errors.push('FIG_READY never set (figure did not finish drawing)'));

  const el = await page.$('#fig');
  if (!el) { errors.push('#fig element not found'); }
  else await el.screenshot({ path: out, scale: 'device' });

  const box = el ? await el.boundingBox() : null;
  if (el && existsSync(out)) {
    const w = pngWidth(out);
    const want = (fig.width || 940) * 3;
    if (w !== want) errors.push(`PNG width ${w}px, expected ${want}px (3x the authored ${fig.width || 940}px); #fig must be exactly that wide`);
  }
  if (errors.length) {
    failed++;
    console.error(`FAIL ${fig.id}\n      ${errors.join('\n      ')}`);
  } else {
    console.log(`ok   ${fig.id.padEnd(22)} -> ${fig.out}  (${Math.round(box.width)}x${Math.round(box.height)} css, ${pngWidth(out)}px wide, 3x)`);
  }
  await page.close();
}

await browser.close();
if (failed) { console.error(`\n${failed} figure(s) failed`); process.exit(1); }
console.log(`\n${jobs.length} figure(s) rendered`);
