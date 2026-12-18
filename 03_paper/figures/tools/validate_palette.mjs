#!/usr/bin/env node
/* WCAG contrast of each token colour against white, plus pairwise OKLab deltaE
   (x100) in normal vision and under simulated protanopia, deuteranopia and
   tritanopia (Machado 2009, severity 1.0, applied in linear sRGB).
     node figures/tools/validate_palette.mjs            # the five series hues
     node figures/tools/validate_palette.mjs "#aabbcc,#112233"
   Reads the hues from lib/tokens.css when no list is given. Notes only, exit 0,
   unless the list is empty. Thresholds: contrast 3:1 for marks (WCAG 1.4.11),
   4.5:1 for text; deltaE below 10 is flagged as hard to tell apart. */
import { readFileSync } from 'node:fs';
import { dirname, resolve } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
function tokenHex(name) {
  const css = readFileSync(resolve(HERE, '..', 'lib', 'tokens.css'), 'utf8');
  const m = css.match(new RegExp('--' + name + ': *(#[0-9A-Fa-f]{6})'));
  if (!m) throw new Error('token not found: ' + name);
  return m[1].toUpperCase();
}
const NAMED = process.argv[2]
  ? process.argv[2].split(',').map((h, i) => [`c${i + 1}`, h.trim().toUpperCase()])
  : [['blue (baseline, CO2e)', tokenHex('cat-blue')], ['orange (scenario)', tokenHex('cat-orange')],
     ['yellow (MOVESAI)', tokenHex('cat-yellow')], ['purple (NOx)', tokenHex('cat-purple')],
     ['pink (PM2.5)', tokenHex('cat-pink')]];

const toLin = c => { c /= 255; return c <= 0.04045 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4; };
const rgb = h => [1, 3, 5].map(i => toLin(parseInt(h.slice(i, i + 2), 16)));
const lum = ([r, g, b]) => 0.2126 * r + 0.7152 * g + 0.0722 * b;
const contrast = (a, b) => { const [x, y] = [lum(a), lum(b)].sort((p, q) => q - p); return (x + 0.05) / (y + 0.05); };
function oklab([r, g, b]) {
  const l = Math.cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b);
  const m = Math.cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b);
  const s = Math.cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b);
  return [0.2104542553 * l + 0.793617785 * m - 0.0040720468 * s,
          1.9779984951 * l - 2.428592205 * m + 0.4505937099 * s,
          0.0259040371 * l + 0.7827717662 * m - 0.808675766 * s];
}
const dE = (a, b) => { const p = oklab(a), q = oklab(b); return 100 * Math.hypot(p[0] - q[0], p[1] - q[1], p[2] - q[2]); };
const MATS = {
  protan: [[0.152286, 1.052583, -0.204868], [0.114503, 0.786281, 0.099216], [-0.003882, -0.048116, 1.051998]],
  deutan: [[0.367322, 0.860646, -0.227968], [0.280085, 0.672501, 0.047413], [-0.011820, 0.042940, 0.968881]],
  tritan: [[1.255528, -0.076749, -0.178779], [-0.078411, 0.930809, 0.147602], [0.004733, 0.691367, 0.303900]],
};
const clamp = v => Math.min(1, Math.max(0, v));
const sim = (c, M) => M.map(row => clamp(row[0] * c[0] + row[1] * c[1] + row[2] * c[2]));

const WHITE = rgb('#FFFFFF');
console.log('Contrast vs #FFFFFF (marks need >= 3.0, text >= 4.5)');
for (const [n, h] of NAMED) {
  const c = contrast(rgb(h), WHITE);
  console.log(`  ${n.padEnd(24)} ${h}  ${c.toFixed(2)}:1  ${c >= 4.5 ? 'text+mark OK' : c >= 3 ? 'mark OK, not for small text' : 'FAILS 3:1 as a bare mark on white (outline it / pair with ink)'}`);
}
console.log('\nPairwise OKLab deltaE x100 (normal | protan | deutan | tritan); < 10 flagged');
let worst = Infinity;
for (let i = 0; i < NAMED.length; i++) for (let j = i + 1; j < NAMED.length; j++) {
  const [na, ha] = NAMED[i], [nb, hb] = NAMED[j];
  const a = rgb(ha), b = rgb(hb);
  const v = [dE(a, b), ...Object.values(MATS).map(M => dE(sim(a, M), sim(b, M)))];
  const mn = Math.min(...v); worst = Math.min(worst, mn);
  console.log(`  ${na.split(' ')[0].padEnd(7)} vs ${nb.split(' ')[0].padEnd(7)} ` + v.map(x => x.toFixed(1).padStart(5)).join(' | ') + (mn < 10 ? '   <- hard to tell apart for some viewers; add labels/position' : ''));
}
console.log(`\nWorst-case pair deltaE: ${worst.toFixed(1)}`);
console.log('Note: fills are never the only encoding; direct-label series and keep the yellow ink outline.');
