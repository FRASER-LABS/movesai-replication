#!/usr/bin/env python3
# Source: results/check_units.py in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Calls the MOVESAI service; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
"""check_units.py — contract P44-PAPER-UNITS.

The ML API and the training data report emissions in US tons per year. This check fails if the
paper's printed masses drift from that:

1. The Tompkins County CO2e 2026 total in results/block/_stats.tex equals the live API value
   (GET /emissions/baseline, by=overall) in US tons, to the printed precision.
2. The implied fleet CO2e rate (tons / vehicle-miles) is physically plausible: 300 to 600 g per mile.
3. No generated block file prints a mass in grams, kilograms or tonnes.
4. Optional (--manuscript PATH): the manuscript text has no gram-based mass wording.

Usage:
  MOVESAI_API_BASE=<service address> \
  python 03_paper/scripts/check_units.py [--manuscript ../movesai_super/manuscript_nature.tex]

Exit 0 when every check passes, 1 otherwise.
"""
import argparse, glob, json, os, re, sys, urllib.request

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..')  # 03_paper/
GRAMS_PER_US_TON = 907184.74

ap = argparse.ArgumentParser()
ap.add_argument('--manuscript', default='')
args = ap.parse_args()
fails = []


def api_baseline(geoid, year, pollutant):
    base = os.environ.get('MOVESAI_API_BASE', '').rstrip('/')
    key = os.environ.get('MOVESAI_ML_API_KEY', '')
    q = f'/emissions/baseline?geoid={geoid}&year={year}&pollutant={pollutant}&by=overall'
    if base and key:
        req = urllib.request.Request(base + q, headers={'X-Movesai-Auth': 'Bearer ' + key})
    else:
        raise SystemExit('Record script: set MOVESAI_API_BASE and MOVESAI_ML_API_KEY to rerun it.')
    d = json.load(urllib.request.urlopen(req, timeout=60))
    row = d['data'][0]
    return float(row['emissions']), float(row['vmt'])


stats = open(os.path.join(ROOT, 'block', '_stats.tex'), encoding='utf8').read()

# 1. Tompkins total
m = re.search(r'StatCaseOneTotal@98\\endcsname\{([^}]*)\}', stats)
year_m = re.search(r'\\newcommand\{\\StatCaseOneYear\}\{(\d{4})\}', stats)
geo_m = re.search(r'\\newcommand\{\\StatCaseOneGeoid\}\{(\d{5})\}', stats)
if not (m and year_m and geo_m):
    fails.append('could not find StatCaseOneTotal@98 / StatCaseOneYear / StatCaseOneGeoid in _stats.tex')
else:
    printed = m.group(1)
    num = re.match(r'(-?[\d,.]+)~(million~|thousand~)?US~tons$', printed.replace(chr(92) + ',', ',').replace('$-$', '-'))
    if not num:
        fails.append(f'Tompkins CO2e prints as {printed!r}, not as US tons')
    else:
        scale = {'million~': 1e6, 'thousand~': 1e3}.get(num.group(2) or '', 1)
        val = float(num.group(1).replace(',', '')) * scale
        api_tons, vmt = api_baseline(geo_m.group(1), year_m.group(1), '98')
        tol = scale / 10 if num.group(2) else 1.0  # rounding of the last printed digit
        print(f'Tompkins {geo_m.group(1)} {year_m.group(1)} CO2e: paper {printed} | API {api_tons:,.1f} US tons')
        if abs(val - api_tons) > tol:
            fails.append(f'paper {val:,.1f} differs from API {api_tons:,.1f} US tons')
        # 2. plausibility
        g_per_mile = api_tons * GRAMS_PER_US_TON / vmt
        print(f'implied fleet CO2e rate: {g_per_mile:,.0f} g per vehicle-mile')
        if not 300 <= g_per_mile <= 600:
            fails.append(f'implied rate {g_per_mile:.0f} g/mile is outside 300-600; the unit assumption is wrong')

# 3. block files
bad = re.compile(r'\d~(g|kg|t)\b|\d\s?(grams|tonnes)\b')
for f in sorted(glob.glob(os.path.join(ROOT, 'block', '*.tex'))):
    for i, line in enumerate(open(f, encoding='utf8'), 1):
        if line.lstrip().startswith('%'):
            continue
        if bad.search(line):
            fails.append(f'{os.path.basename(f)}:{i}: gram-based mass label: {line.strip()[:90]}')
            break

# 4. manuscript
if args.manuscript:
    txt = open(args.manuscript, encoding='utf8').read()
    for pat in [r'\(grams[,)]', r'units \(grams', r'MOVES units \(grams\)', r'~g per activity row', r'\d~g\)', r'activity basis']:
        for mm in re.finditer(pat, txt):
            line = txt.count('\n', 0, mm.start()) + 1
            fails.append(f'manuscript line {line}: gram-based or legacy unit wording: {txt[mm.start():mm.start()+60]!r}')

if fails:
    print('FAIL')
    for f in fails:
        print('  -', f)
    sys.exit(1)
print('PASS: masses are US tons')
