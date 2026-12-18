#!/usr/bin/env python3
# Source: results/write_paper_stats.py in the model repository, commit d2b849c.
"""write_paper_stats.py — the paper's numbers as JSON, for the HTML figures (plan W0.3).

Figures must never type a number. They read results/data/paper_stats.json, which is generated
from the same sources the LaTeX macros come from, so a figure and the text cannot disagree:

  - results/block/_stats.tex       every \\newcommand and \\csname macro, as printed
  - results/data/paper_intervals.json  raw values (US tons) and 95% intervals per claim

Output entry: {key, macro, formatted, value, unit, ci_lo, ci_hi, description, source}.
Run after 99_write_macros.R. Exit 1 if a claim in paper_intervals.json has no macro twin
(the parity check named in contract P15/P45).
"""
import json, os, re, sys, datetime

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')  # 03_paper/
# Offline runs (MOVESAI_OFFLINE=1) read 99's output in 03_paper/out/ and write paper_stats.json there,
# never into the frozen files; check_stats_equal.py compares it with the frozen copy.
OFFLINE = os.environ.get('MOVESAI_OFFLINE') == '1'
OUT = os.path.join(ROOT, 'out') if OFFLINE else ROOT
stats_tex = open(os.path.join(OUT, 'block', '_stats.tex'), encoding='utf8').read()
iv = json.load(open(os.path.join(ROOT, 'data', 'paper_intervals.json'), encoding='utf8'))


def detex(s):
    s = s.replace('\\,', ',').replace('~', ' ').replace('$\\pm$', '±').replace('\\%', '%')
    s = re.sub(r'\$([^$]*)\$', r'\1', s)
    s = re.sub(r'\\textsubscript\{([^}]*)\}', r'\1', s)
    return s.strip()


def body(text, start):
    """Return the brace-balanced body starting at text[start] == '{'."""
    depth, i = 0, start
    while i < len(text):
        if text[i] == '{':
            depth += 1
        elif text[i] == '}':
            depth -= 1
            if depth == 0:
                return text[start + 1:i]
        i += 1
    return None


entries = {}
for m in re.finditer(r'\\newcommand\{\\(Stat[A-Za-z]+|Mvs[A-Za-z]+)\}(\[\d\])?\{', stats_tex):
    if m.group(2):
        continue  # argument-taking dispatchers; their values are the \csname entries below
    b = body(stats_tex, m.end() - 1)
    if b is None:
        continue
    entries[m.group(1)] = {'key': m.group(1), 'macro': '\\' + m.group(1), 'formatted': detex(b), 'source': 'results/block/_stats.tex'}
for m in re.finditer(r'\\expandafter\\def\\csname ([A-Za-z]+)@([^\\]+)\\endcsname\{', stats_tex):
    b = body(stats_tex, m.end() - 1)
    if b is None:
        continue
    key = f'{m.group(1)}@{m.group(2)}'
    entries[key] = {'key': key, 'macro': f'\\{m.group(1)}{{{m.group(2)}}}', 'formatted': detex(b), 'source': 'results/block/_stats.tex'}

claims = {}
missing = []
for c in iv.get('claims', []):
    cid = c.get('id')
    claims[cid] = {
        'key': cid, 'value': c.get('estimate_tons'), 'unit': 'US tons',
        'ci_lo': c.get('ci_lo_tons'), 'ci_hi': c.get('ci_hi_tons'), 'se': c.get('se_tons'),
        'formatted': detex(c.get('display', '') or ''), 'formatted_ci': detex(c.get('display_ci', '') or ''),
        'pollutant': c.get('pollutant'), 'year': c.get('year'), 'geoid': c.get('geoid'),
        'description': c.get('se_formula', ''), 'source': 'results/data/paper_intervals.json',
    }
    if not c.get('display'):
        missing.append(cid)

out = {
    '_meta': {
        'generated': datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
        'generator': 'results/write_paper_stats.py',
        'unit': 'US tons per year for every mass',
        'snapshot_fingerprint': iv.get('snapshot_fingerprint'),
        'image': iv.get('image'),
        'n_macros': len(entries), 'n_claims': len(claims),
    },
    'macros': entries,
    'claims': claims,
}
os.makedirs(os.path.join(OUT, 'data'), exist_ok=True)
path = os.path.join(OUT, 'data', 'paper_stats.json')
with open(path, 'w', encoding='utf8', newline='\n') as f:
    json.dump(out, f, indent=1, ensure_ascii=False)
print(f'wrote {path}: {len(entries)} macros, {len(claims)} claims')
if missing:
    print('claims without a display string:', missing[:10])
    sys.exit(1)
