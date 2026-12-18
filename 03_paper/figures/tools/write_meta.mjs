#!/usr/bin/env node
/* Write <dest>.meta.json provenance beside a data file synced from the movesai
   checkout. Called by the sync step of the private source repository (record only, not run here):
     node write_meta.mjs <srcFile> <destFile> <srcRepoRoot> <srcGitCommit>
   Fields: source_repo_path, source_file, source_git_commit, snapshot_fingerprint
   (+ where it was found), synced_utc. render.mjs injects it as FIGMETA.<key>. */
import { readFileSync, writeFileSync, existsSync } from 'node:fs';
import { dirname, resolve, relative } from 'node:path';

const [srcFile, destFile, srcRoot, commit] = process.argv.slice(2);
if (!srcFile || !destFile || !srcRoot) { console.error('usage: write_meta.mjs src dest srcRoot commit'); process.exit(2); }

const j = JSON.parse(readFileSync(srcFile, 'utf8'));
let fp = null, fpFrom = null;
const tryFp = (v, from) => { if (!fp && typeof v === 'string' && v) { fp = v; fpFrom = from; } };
tryFp(j?._meta?.snapshot_fingerprint, '_meta.snapshot_fingerprint');
tryFp(j?.snapshot_fingerprint, 'snapshot_fingerprint');
tryFp(j?.fingerprint, 'fingerprint');
if (!fp) {
  const prov = resolve(dirname(srcFile), '..', '_provenance.json');
  const p2 = resolve(dirname(srcFile), '_provenance.json');
  for (const p of [p2, prov]) if (!fp && existsSync(p)) {
    try { tryFp(JSON.parse(readFileSync(p, 'utf8')).snapshot_fingerprint, '_provenance.json (directory-level, not file-specific)'); } catch {}
  }
}
const meta = {
  source_repo_path: srcRoot,
  source_file: relative(srcRoot, srcFile).split(String.fromCharCode(92)).join('/'),
  source_git_commit: commit || null,
  snapshot_fingerprint: fp,
  snapshot_fingerprint_from: fpFrom,
  synced_utc: new Date().toISOString().replace(/\.\d+Z$/, 'Z'),
};
writeFileSync(destFile + '.meta.json', JSON.stringify(meta, null, 2) + '\n');
console.log(`  ${relative(process.cwd(), destFile)}  commit ${String(commit).slice(0, 8)}  fingerprint ${fp ?? 'none'}`);
