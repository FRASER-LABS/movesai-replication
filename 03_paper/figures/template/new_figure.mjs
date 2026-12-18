#!/usr/bin/env node
/* Scaffold a new figure in 03_paper/figures.
     node figures/template/new_figure.mjs <id> "<Title>" [out-name]
   Writes figures/src/fig_<id>.html from figure_template.html and registers it in
   figures/manifest.json (PNG goes to figures/out/<out-name or id>.png). Will
   not overwrite an existing figure. Then edit the HTML, render, and look at it. */
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';

const HERE = dirname(fileURLToPath(import.meta.url));
const FIG = resolve(HERE, '..');
const [id, title, outName] = process.argv.slice(2);
if (!id || !title) { console.error('usage: new_figure.mjs <id> "<Title>" [out-name]'); process.exit(1); }
if (!/^[a-z0-9][a-z0-9-]*$/.test(id)) { console.error('id must be kebab-case (a-z, 0-9, -)'); process.exit(1); }

const file = 'fig_' + id.split('-').join('_') + '.html';
const dest = resolve(FIG, 'src', file);
if (existsSync(dest)) { console.error('refusing to overwrite ' + dest); process.exit(1); }
const manifestPath = resolve(FIG, 'manifest.json');
const manifest = JSON.parse(readFileSync(manifestPath, 'utf8'));
if (manifest.figures.some(f => f.id === id)) { console.error('manifest already has ' + id); process.exit(1); }

writeFileSync(dest, readFileSync(resolve(HERE, 'figure_template.html'), 'utf8').split('__TITLE__').join(title));
manifest.figures.push({
  id, src: file, out: 'figures/out/' + (outName || id.split('-').join('_')) + '.png',
  width: 940, data: { stats: 'paper_stats.json' },
});
writeFileSync(manifestPath, JSON.stringify(manifest, null, 2) + '\n');
console.log('created figures/src/' + file + ' and a manifest entry.\nnext: edit it, then  node figures/render.mjs ' + id);
