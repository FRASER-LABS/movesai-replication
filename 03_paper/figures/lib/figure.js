/* =============================================================================
   Shared helpers for the HTML print figures.

   DATA CONTRACT. figures/render.mjs reads the files named in the manifest
   entry's `data` map and injects them as window.FIGDATA.<key> before the page
   runs. A figure never fetches and never types a number; it reads FIGDATA and,
   when drawing is finished, sets window.FIG_READY = true (render.mjs waits).

   Convention: manifest data key "stats" -> data/paper_stats.json, so
     window.FIGDATA.stats.macros[<StatName>] = { formatted, macro, source }
     window.FIGDATA.stats.claims[<claim_key>] = { value, ci_lo, ci_hi, se,
                                    formatted, formatted_ci, unit, pollutant,
                                    year, geoid, ... }
   Each data file has a sibling <file>.meta.json (source repo path, source git
   commit, snapshot fingerprint, UTC date) written when the data was frozen;
   render.mjs injects it as window.FIGMETA.<key>.

     MACRO('StatNCounties')   -> macro record or null
     CLAIM('tompkins_total_98') -> claim record or null
     S('StatNCounties')       -> "3,225" (LaTeX unescaped; "--" when missing)
     V('tompkins_total_98')   -> numeric claim value (NaN when missing)
     figMeta('stats')         -> the provenance block (FIGMETA.stats)
     figProvenance()          -> one-line "source @ commit, fingerprint, date"

   A missing key yields "--" / NaN rather than throwing, so one stale key never
   blanks a figure but is visible in the render.
   ============================================================================= */
(function () {
  function D(name) { return (window.FIGDATA && window.FIGDATA[name]) || null; }
  function statsRoot() { return D('stats') || {}; }

  function MACRO(key) { var m = statsRoot().macros; return (m && m[key]) || null; }
  function CLAIM(key) { var c = statsRoot().claims; return (c && c[key]) || null; }

  function unescapeTex(s) {
    var BS = String.fromCharCode(92);   // backslash, spelled out so no tool can eat it
    return String(s)
      .split('{,}').join(',')           // LaTeX digit grouping
      .split(BS + '%').join('%')
      .split(BS + '(').join('').split(BS + ')').join('')   // inline math delimiters
      .split(BS + ' ').join(' ')
      .split(BS + ',').join(' ');       // thin space
  }
  function S(key) {
    var m = MACRO(key);
    if (m && m.formatted != null) return unescapeTex(m.formatted);
    var c = CLAIM(key);
    if (c && c.formatted != null) return unescapeTex(c.formatted);
    return '--';
  }
  function V(key) {
    var c = CLAIM(key);
    return c && typeof c.value === 'number' ? c.value : NaN;
  }
  function figMeta(name) {
    return (window.FIGMETA && window.FIGMETA[name]) || null;
  }
  function figProvenance() {
    var out = [];
    var d = window.FIGDATA || {};
    Object.keys(d).forEach(function (k) {
      var m = figMeta(k);
      if (!m) return;
      out.push(k + ': ' + (m.source_repo_path || '?') + ' @ ' + String(m.source_git_commit || '?').slice(0, 8) +
        (m.snapshot_fingerprint ? ', snapshot ' + m.snapshot_fingerprint : '') +
        ', synced ' + (m.synced_utc || '?'));
    });
    return out.join(' | ');
  }

  window.MACRO = MACRO; window.CLAIM = CLAIM; window.S = S; window.V = V;
  window.figMeta = figMeta; window.figProvenance = figProvenance;
})();
