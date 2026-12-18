#!/usr/bin/env node
/* Check that figures/data is in step with the movesai checkout it was synced from.
     node figures/template/sync_stats.mjs [--check]
   The copy was made by a sync step in the private source repository (not shipped);
   this tool only reports. For every figures/data/*.json.meta.json it compares the
   recorded source commit with the source checkout's current HEAD and the file's
   bytes with the source file. Exit 1 under --check when anything is stale. */
import { readFileSync, readdirSync, existsSync } from 'node:fs';
import { resolve, dirname } from 'node:path';
import { fileURLToPath } from 'node:url';
import { execFileSync } from 'node:child_process';

const DATA = resolve(dirname(fileURLToPath(import.meta.url)), '..', 'data');
const check = process.argv.includes('--check');
let stale = 0;
for (const f of readdirSync(DATA).filter(n => n.endsWith('.meta.json'))) {
  const m = JSON.parse(readFileSync(resolve(DATA, f), 'utf8'));
  const dataFile = resolve(DATA, f.replace('.meta.json', ''));
  const srcFile = resolve(m.source_repo_path, m.source_file);
  let head = null;
  try { head = execFileSync('git', ['-C', m.source_repo_path, 'rev-parse', 'HEAD'], { encoding: 'utf8' }).trim(); } catch {}
  const same = existsSync(srcFile) && readFileSync(srcFile).equals(readFileSync(dataFile));
  const state = same ? 'in sync' : 'STALE (source file differs or is missing)';
  if (!same) stale++;
  console.log(f.replace('.meta.json', '').padEnd(28) + state + (head && head !== m.source_git_commit ? '  [source HEAD moved to ' + head.slice(0, 8) + ']' : ''));
}
if (stale) console.error('\nThis tool needs the private source checkout named in each .meta.json; it is a record, not part of the replication.');
if (check && stale) process.exit(1);
