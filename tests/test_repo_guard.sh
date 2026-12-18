#!/usr/bin/env bash
# Repository guard: fails on secrets, private hosts, absolute paths, big files,
# and paths that must never be published.
#   bash tests/test_repo_guard.sh              scan this repository
#   bash tests/test_repo_guard.sh --self-test  plant nine strings in a temp folder, check each is caught
# Allow-list: tests/guard_allow.txt, lines "path-regex:text-regex  # reason".
# Regexes below are written so that this file does not match itself.

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(cd "$HERE/.." && pwd)"
ALLOW="$HERE/guard_allow.txt"
MAXBYTES=99614720   # 95 MiB

# name|regex|path-regex where the match is tolerated (empty = nowhere)
RULES=(
  'jwt|eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}|'
  'sk-key|(^|[^A-Za-z0-9])sk-[A-Za-z0-9_-]{20,}|'
  'aws-key|AKIA[0-9A-Z]{16}|'
  'private-key|-----BEGIN [A-Z ]*PRIVATE KEY-----|'
  'windows-path|[A-Za-z]:[/\\]Users[/\\]|'
  'home-path|/hom[e]/|'
  'training-path|/opt/movesai-trai[n]|^(models/.*/manifest\.json|01_emissions/production_run/.*)$'
  'supabase|supabase\.c[o]|'
  'amazonaws|amazonaw[s]\.com|'
  'apprunner|awsapprunne[r]\.com|'
  'gcs-url|(^|[^A-Za-z0-9])g[s]://|'
  's3-url|(^|[^A-Za-z0-9])s[3]://|'
  'connect-host|connect\.systems-app[s]\.com|'
  'cornell-mail|@cornel[l]\.edu|^(README\.md|CITATION\.cff)$'
  'cat-hash-link|cat-apps\.com/?#/|'
)

# paths that must never be tracked (regex on the repo-relative path)
NEVER='^(app/|deploy/|\.github/|\.nightshift/|\.cursor/|\.claude/(hooks|settings|agents|commands)|data/secret/|results/plan\.md$|results/RUN_2026-09-06\.md$)|(^|/)\.env($|\.)|(^|/)secret/|build_serving_bundle_v3\.R$|cloud-sql-proxy|MOVES5CheatsheetOnroad|orders_granddata_[^/]*\.csv$|corpus_v3_sources\.csv$|(^|/)orders\.rds$|manual_macros\.csv$|^models/.*\.c$'

# scan ROOT; prints FAIL lines; returns number of failures
scan() {
  local root="$1" mode="$2" list fails=0 rule name re okpath hits line f
  list="$(mktemp)"
  if [ "$mode" = git ]; then
    ( cd "$root" && { git ls-files -z; git ls-files -z -o --exclude-standard; } | sort -zu ) > "$list"
  else
    ( cd "$root" && find . -type f -print0 | sed -z 's|^\./||' ) > "$list"
  fi
  # path rules and size
  while IFS= read -r -d '' f; do
    if [[ "$f" =~ $NEVER ]]; then echo "FAIL never-publish: $f"; fails=$((fails+1)); fi
    if [ -f "$root/$f" ]; then
      local sz; sz=$(stat -c %s "$root/$f" 2>/dev/null || wc -c < "$root/$f")
      if [ "$sz" -gt "$MAXBYTES" ]; then echo "FAIL over-95MB: $f ($sz bytes)"; fails=$((fails+1)); fi
    fi
  done < "$list"
  # content rules
  for rule in "${RULES[@]}"; do
    name="${rule%%|*}"; rule="${rule#*|}"
    re="${rule%|*}"; okpath="${rule##*|}"
    hits="$(cd "$root" && xargs -0 -a "$list" grep -nIHE -e "$re" -- 2>/dev/null)"
    [ -z "$hits" ] && continue
    while IFS= read -r line; do
      [ -z "$line" ] && continue
      f="${line%%:*}"
      if [ -n "$okpath" ] && [[ "$f" =~ $okpath ]]; then continue; fi
      if allowed "$f" "${line#*:}"; then continue; fi
      echo "FAIL $name: ${line:0:200}"; fails=$((fails+1))
    done <<< "$hits"
  done
  rm -f "$list"
  [ "$fails" -eq 0 ]
}

# allowed FILE "LINENO:TEXT" -> 0 when an allow-list entry covers it
allowed() {
  local f="$1" text="${2#*:}" entry pre tre
  [ -f "$ALLOW" ] || return 1
  while IFS= read -r entry; do
    entry="${entry%%  #*}"
    [[ -z "$entry" || "$entry" == \#* ]] && continue
    pre="${entry%%:*}"; tre="${entry#*:}"
    if [[ "$f" =~ $pre ]] && [[ "$text" =~ $tre ]]; then return 0; fi
  done < "$ALLOW"
  return 1
}

self_test() {
  local d; d="$(mktemp -d)"
  # strings are assembled here so this file never contains them whole
  local jwt="eyJhbGciOiJIUzI1NiJ9"".eyJzdWIiOiIxMjM0NTY3ODkwIn0"".abcdefghij"
  local sk="sk-""abcdefghijklmnopqrstuvwxyz0123"
  local aws="AKIA""ABCDEFGHIJKLMNOP"
  local pk="-----BEGIN RSA PRIVATE ""KEY-----"
  local win="C:/Us""ers/someone/file.csv"
  local hom="/ho""me/someone/file.csv"
  local sup="https://abc.supa""base.co/x"
  local s3u="s""3://bucket/key"
  local cat="https://cat-apps.""com/#/home"
  mkdir -p "$d/pkg"
  local i=0 s
  for s in "$jwt" "$sk" "$aws" "$pk" "$win" "$hom" "$sup" "$s3u" "$cat"; do
    i=$((i+1)); printf 'line one\nvalue = %s\n' "$s" > "$d/pkg/plant$i.txt"
  done
  local out; out="$(scan "$d" find)"; local n=$?
  local ok=0 j
  for j in 1 2 3 4 5 6 7 8 9; do
    if grep -q "plant$j.txt:2:" <<< "$out"; then ok=$((ok+1)); else echo "NOT CAUGHT: plant$j.txt"; fi
  done
  rm -rf "$d"
  echo "self-test: caught $ok of 9"
  [ "$ok" -eq 9 ]
}

if [ "${1:-}" = "--self-test" ]; then
  self_test; exit $?
fi

if git -C "$REPO" rev-parse --git-dir >/dev/null 2>&1; then
  out="$(scan "$REPO" git)"; n=$?
else
  out="$(scan "$REPO" find)"; n=$?
fi
[ -n "$out" ] && echo "$out"
if [ "$n" -eq 0 ]; then echo "PASS repo guard: no findings"; exit 0; fi
echo "FAIL repo guard: $(grep -c "^FAIL" <<< "$out") finding(s)"; exit 1
