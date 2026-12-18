#!/usr/bin/env bash
# Check the agent files: CLAUDE.md, AGENTS.md and .claude/skills/*/SKILL.md.
# Run from the repository root: bash tests/test_agent_files.sh   (exit 0 = all checks pass)
# Checks: skill front matter has name and description, and name is the folder name; every relative link
# resolves; every http(s) address is on the short allow-list below; no prose paragraph or list item over 400
# characters; AGENTS.md mentions CLAUDE.md; each SKILL.md is under 150 lines and CLAUDE.md under 200; the run
# commands the skills repeat appear in README.md; the front-door skill (movesai-replication) links every other
# skill, and CLAUDE.md, AGENTS.md and README.md each name it; no hash-style CAT links; exactly six skills.
# Adapted from timothyfraser/moves_anywhere tests/test_agent_files.sh.
set -u
cd "$(dirname "$0")/.."

# Folders written on other branches of the same release. A link into one that does not exist yet is reported
# as "pending (other branch)", not as a failure. Empty this list once they are merged.
PENDING="02_activity models/activity"

FILES="CLAUDE.md AGENTS.md $(ls .claude/skills/*/SKILL.md)"
fail=0
bad() { echo "FAIL: $*"; fail=1; }

python3 -I - "$PENDING" $FILES <<'PY' || fail=1
import os, re, sys
pending = sys.argv[1].split()
files = sys.argv[2:]
fail = 0
def bad(msg):
    global fail
    print("FAIL: " + msg); fail = 1
# addresses the agent files may mention (prefix match)
ALLOWED = ("https://movesai.org", "https://cat-apps.com", "https://doi.org/10.5281/zenodo.25367683",
           "https://doi.org/10.1038/sdata.2019.5")
readme = open("README.md", encoding="utf-8").read()
MD = re.compile(r"\]\(<?([^)\s>]+)>?\)")
URL = re.compile(r"https?://[^\s)<>`\"']+")
RUN = ("bash 03_paper/run_paper.sh", "python data/fetch_data.py --only data1_v3.parquet",
       "python 01_emissions/score_models.py --all --corpus data/raw/data1_v3.parquet --compare")
for f in files:
    text = open(f, encoding="utf-8").read()
    lines = text.splitlines()
    base = os.path.dirname(f)
    body = text
    if f.endswith("SKILL.md"):
        if not text.startswith("---"):
            bad(f + ": no front matter")
        else:
            fm = text.split("---", 2)[1]
            body = text.split("---", 2)[2]
            for key in ("name", "description"):
                if not re.search(r"^" + key + r":\s*\S", fm, re.M):
                    bad(f + ": front matter has no " + key)
            m = re.search(r"^name:\s*(\S+)", fm, re.M)
            if m and m.group(1) != os.path.basename(base):
                bad(f + ": name " + m.group(1) + " is not the folder name")
        if len(lines) >= 150:
            bad(f + ": %d lines (limit 149)" % len(lines))
        for cmd in RUN:
            if cmd in text and cmd not in readme:
                bad(f + ": run command not in README.md: " + cmd)
    if f == "CLAUDE.md" and len(lines) >= 200:
        bad(f + ": %d lines (limit 199)" % len(lines))
    # paragraph length: prose paragraphs and list items, not tables or code
    fenced = False
    for para in re.split(r"\n\s*\n", body):
        if para.count("```") % 2 == 1:
            fenced = not fenced
        if fenced or para.lstrip().startswith(("```", "|", "#", "<")):
            continue
        items = re.split(r"\n(?=\s*(?:[-*]|\d+\.)\s)", para)
        for it in items:
            if len(" ".join(it.split())) > 400:
                bad(f + ": paragraph over 400 characters: " + it.strip()[:60] + "...")
    for t in MD.findall(text):
        if re.match(r"^(https?:|mailto:)", t) or t.startswith("#"):
            continue
        path = t.split("#")[0]
        target = os.path.normpath(os.path.join(base, path)).replace(os.sep, "/")
        if os.path.exists(target):
            continue
        if any(target == p or target.startswith(p + "/") for p in pending):
            print("pending (other branch): " + f + " -> " + target)
            continue
        bad(f + ": broken link " + t)
    for u in URL.findall(text):
        u = u.rstrip(".,;:")
        if not u.startswith(ALLOWED):
            bad(f + ": address not on the allow-list: " + u)
sys.exit(fail)
PY

grep -q "CLAUDE.md" AGENTS.md || bad "AGENTS.md does not mention CLAUDE.md"

# One front door: movesai-replication must link every other skill, and the entry files must name it.
FRONT=.claude/skills/movesai-replication/SKILL.md
for d in .claude/skills/*/; do
  s=$(basename "$d"); [ "$s" = "movesai-replication" ] && continue
  grep -q "(../$s/SKILL.md)" "$FRONT" || bad "front door does not link $s"
done
for f in CLAUDE.md AGENTS.md README.md; do
  grep -q "skills/movesai-replication/SKILL.md" "$f" || bad "$f does not name the front-door skill"
done
grep -qi "front door" CLAUDE.md || bad "CLAUDE.md does not call movesai-replication the front door"

# No hash-style CAT links: use path addresses.
for f in $FILES README.md docs/*.md data/*.md; do
  grep -q "cat-apps.com/""#/" "$f" && bad "$f has a hash-style CAT link; use a path address"
done

n=$(ls .claude/skills/*/SKILL.md | wc -l)
[ "$n" -eq 6 ] || bad "expected 6 skills, found $n"

if [ "$fail" -eq 0 ]; then echo "test_agent_files: all checks pass"; else echo "test_agent_files: FAILED"; fi
exit "$fail"
