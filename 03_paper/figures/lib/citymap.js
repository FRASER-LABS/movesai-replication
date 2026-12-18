/* =============================================================================
   citymap.js — shared choropleth for the Local Effects city maps.

   One implementation, two figures (New York, London), so the two maps are
   guaranteed to use the same projection, the same diverging scale and the same
   legend. If they diverged, a reader comparing them would be misled by styling
   rather than informed by data.

   Colours come from the CP Portal / Claude design tokens in figure.css: the
   signed ramp --neg-1..5 / --pos-1..5, which is the same ramp the LaTeX tables
   use for their cells, so a borough that is dark green here is dark green in
   Table 3.
   ============================================================================= */
(function (global) {
  'use strict';

  const MINUS = '−';
  const sg = (v, d) => (v < 0 ? MINUS : '+') + Math.abs(v).toFixed(d === undefined ? 2 : d);

  // isFinite() COERCES: isFinite(null) === true, because Number(null) === 0.
  // Every "is there an estimate here?" guard below therefore has to be a real
  // number test — a borough with att = null (London has six) would otherwise
  // sail through the guard and either print "+0.00", a fabricated null result,
  // or throw on null.toFixed(). Use num(), never isFinite(), on pin values.
  const num = v => typeof v === 'number' && isFinite(v);
  global.figIsNum = num;

  // Signed diverging ramp, five classes a side. Class chosen on magnitude;
  // a district whose interval spans zero is drawn neutral regardless of its
  // point estimate, so the map never implies precision the data lack.
  function fill(d) {
    if (!d || !num(d.att)) return 'var(--null-fill)';
    const sig = d.att_hi < 0 || d.att_lo > 0;
    if (!sig) return 'var(--null-fill)';
    const a = Math.abs(d.att);
    const k = a < 0.5 ? 1 : a < 1 ? 2 : a < 2 ? 3 : a < 3.5 ? 4 : 5;
    return `var(--${d.att < 0 ? 'neg' : 'pos'}-${k})`;
  }

  function ringsOf(geom) {
    if (!geom) return [];
    if (geom.type === 'Polygon') return geom.coordinates;
    if (geom.type === 'MultiPolygon') return geom.coordinates.flat();
    return [];
  }

  /**
   * Draw a city choropleth into an <svg>.
   * opts: { svg, areas, zone, monitors, width, height, labels, valueOf }
   *   areas    [{name, geometry}]
   *   valueOf  name -> {att, att_lo, att_hi, obs_mean, n_monitors}
   */
  global.drawCityMap = function (opts) {
    const S = opts.svg, W = opts.width, H = opts.height;
    const areas = opts.areas || [];
    const zone = opts.zone;
    const mons = opts.monitors || [];
    const valueOf = opts.valueOf || (() => null);

    // bounds over the subdivisions only (monitors can sit far outside)
    let minx = 1e9, maxx = -1e9, miny = 1e9, maxy = -1e9;
    areas.forEach(a => ringsOf(a.geometry).forEach(r => r.forEach(p => {
      if (p[0] < minx) minx = p[0]; if (p[0] > maxx) maxx = p[0];
      if (p[1] < miny) miny = p[1]; if (p[1] > maxy) maxy = p[1];
    })));

    // Equirectangular with a cos(lat) correction on x. Adequate at city scale
    // and keeps the figure dependency-free; a real projection would not change
    // any shape enough to matter at this size.
    const latm = (miny + maxy) / 2;
    const kx = Math.cos(latm * Math.PI / 180);
    const pad = 8;
    const spanx = (maxx - minx) * kx, spany = maxy - miny;
    const sc = Math.min((W - 2 * pad) / spanx, (H - 2 * pad) / spany);
    const ox = (W - spanx * sc) / 2, oy = (H - spany * sc) / 2;
    const X = lon => ox + (lon - minx) * kx * sc;
    const Y = lat => H - oy - (lat - miny) * sc;
    const path = geom => ringsOf(geom)
      .map(r => 'M' + r.map(p => `${X(p[0]).toFixed(1)},${Y(p[1]).toFixed(1)}`).join('L') + 'Z')
      .join('');

    let s = '';
    // Context layer: neighbouring administrative units drawn as outlines only.
    // Without it, monitors that sit outside the shaded subdivisions float on
    // blank paper and read as errors rather than as what they are — sites in
    // the surrounding counties that the metro panel legitimately includes.
    (opts.context || []).forEach(a => {
      s += `<path d="${path(a.geometry)}" fill="var(--rule-2)" fill-opacity="0.45"
             stroke="var(--rule)" stroke-width="0.7"/>`;
    });
    areas.forEach(a => {
      const v = valueOf(a.name);
      s += `<path d="${path(a.geometry)}" fill="${fill(v)}" stroke="#fff" stroke-width="0.9">` +
           `<title>${a.name}${v && num(v.att) ? ': ' + sg(v.att) + ' µg/m³' : ' — no estimate'}</title></path>`;
    });

    if (zone) {
      s += `<path d="${path(zone)}" fill="var(--sun)" fill-opacity="0.16"
             stroke="var(--sun-ink)" stroke-width="2" stroke-linejoin="round"/>`;
    }

    mons.forEach(m => {
      s += `<circle cx="${X(m.lon).toFixed(1)}" cy="${Y(m.lat).toFixed(1)}"
             r="${m.in_zone ? 3.4 : 2.4}"
             fill="${m.in_zone ? 'var(--sun-ink)' : 'var(--ink-2)'}"
             fill-opacity="${m.in_zone ? 1 : 0.55}" stroke="#fff" stroke-width="0.8"/>`;
    });

    (opts.labels || []).forEach(l => {
      const v = valueOf(l.name);
      const x = X(l.lon), y = Y(l.lat);
      s += `<text x="${x.toFixed(1)}" y="${y.toFixed(1)}" font-size="${l.size || 10}"
             text-anchor="${l.anchor || 'middle'}" font-weight="700" fill="var(--ink)"
             stroke="#fff" stroke-width="3" paint-order="stroke">${l.text || l.name}</text>`;
      if (v && num(v.att))
        s += `<text x="${x.toFixed(1)}" y="${(y + 10).toFixed(1)}" font-size="9"
               text-anchor="${l.anchor || 'middle'}" fill="var(--ink-2)" stroke="#fff"
               stroke-width="3" paint-order="stroke" class="num">${sg(v.att)}</text>`;
    });

    // Everything is clipped to the frame: the context layer extends well past
    // the cropped view by design.
    S.setAttribute('viewBox', `0 0 ${W} ${H}`);
    S.setAttribute('width', W);
    S.setAttribute('height', H);
    S.innerHTML = `<defs><clipPath id="${opts.clipId || 'mapclip'}">` +
      `<rect x="0" y="0" width="${W}" height="${H}"/></clipPath></defs>` +
      `<g clip-path="url(#${opts.clipId || 'mapclip'})">${s}</g>`;
    return { X, Y };
  };

  /** Effect (with interval) and exposure (observed vs counterfactual) per row.
   *
   * Two things this has to make visible that a plain bar cannot:
   *   1. UNCERTAINTY. A point estimate drawn as a solid bar reads as a fact.
   *      Effects here are drawn as a dot with its 95% interval, so a district
   *      whose interval straddles zero looks like what it is.
   *   2. THE COUNTERFACTUAL. "Effect -0.7" does not tell a reader whether the
   *      district went from 8 to 7.3 or from 20 to 19.3. The exposure column
   *      therefore shows the modelled no-policy level AND the observed level,
   *      with the gap between them shaded — that shaded gap IS the effect,
   *      drawn on the same axis as the level it moved.
   */
  global.drawRankedBars = function (opts) {
    const S = opts.svg, W = opts.width, rows = opts.rows, who = opts.who, epa = opts.epa;
    const RH = opts.rowHeight || 17, T = 30, L = opts.labelWidth || 118;
    const H = T + rows.length * RH + 34;

    // effect column: symmetric around zero, wide enough for every interval
    const mag = v => (num(v) ? Math.abs(v) : 0);
    const mx = Math.max(...rows.map(r =>
      Math.max(mag(num(r.att_lo) ? r.att_lo : r.att),
               mag(num(r.att_hi) ? r.att_hi : r.att)))) * 1.08 || 1;
    const BL = L, BR = L + 104, mid = (BL + BR) / 2;
    const X = v => mid + (v / mx) * ((BR - BL) / 2);

    // exposure column
    const lvlL = BR + 46, lvlR = W - 30;
    const lvlMax = Math.max(...rows.map(r =>
      Math.max(num(r.obs_mean) ? r.obs_mean : 0, num(r.cf_mean) ? r.cf_mean : 0)), epa) * 1.06;
    const XL = v => lvlL + (v / lvlMax) * (lvlR - lvlL);

    let s = '';
    s += `<text x="${mid}" y="${T - 16}" font-size="9" text-anchor="middle" fill="var(--ink-3)">effect (95% CI)</text>`;
    s += `<text x="${(lvlL + lvlR) / 2}" y="${T - 16}" font-size="9" text-anchor="middle" fill="var(--ink-3)">no-policy level → breathed (µg/m³)</text>`;
    s += `<line x1="${mid}" y1="${T - 8}" x2="${mid}" y2="${T + rows.length * RH}" stroke="var(--ink-2)" stroke-width="1"/>`;
    s += `<text x="${mid}" y="${T - 2}" font-size="7.5" text-anchor="middle" fill="var(--ink-3)">0</text>`;
    [[who, 'WHO'], [epa, 'EPA']].forEach(([v, lab]) => {
      s += `<line x1="${XL(v).toFixed(1)}" y1="${T - 8}" x2="${XL(v).toFixed(1)}" y2="${T + rows.length * RH}"
             stroke="var(--accent)" stroke-width="1" stroke-dasharray="3 2"/>`;
      s += `<text x="${XL(v).toFixed(1)}" y="${T + rows.length * RH + 11}" font-size="8"
             text-anchor="middle" fill="var(--accent)">${lab} ${v}</text>`;
    });

    rows.forEach((r, i) => {
      const y = T + i * RH + RH / 2;
      const sig = num(r.att_hi) && num(r.att_lo) && (r.att_hi < 0 || r.att_lo > 0);
      const col = !sig ? 'var(--null)' : (r.att < 0 ? 'var(--good-ink)' : 'var(--bad-ink)');
      s += `<text x="${L - 6}" y="${y + 3}" font-size="9" text-anchor="end"
             fill="var(--ink-${sig ? '2' : '3'})">${r.name}</text>`;

      // --- effect: interval + point ---
      if (num(r.att_lo) && num(r.att_hi)) {
        s += `<line x1="${X(r.att_lo).toFixed(1)}" y1="${y}" x2="${X(r.att_hi).toFixed(1)}" y2="${y}"
               stroke="${col}" stroke-width="1.6" stroke-opacity="0.5" stroke-linecap="round"/>`;
        [r.att_lo, r.att_hi].forEach(v => {
          s += `<line x1="${X(v).toFixed(1)}" y1="${y - 3}" x2="${X(v).toFixed(1)}" y2="${y + 3}"
                 stroke="${col}" stroke-width="1" stroke-opacity="0.7"/>`;
        });
      }
      // A row with no fitted estimate arrives with att = null. Number(null) is
      // 0, so drawing it unguarded would park a point exactly on the zero line
      // and print "+0.00" — a fabricated null result. Draw a gap instead.
      // isFinite(null) is true, which is exactly how that guard used to leak.
      if (num(r.att)) {
        s += `<circle cx="${X(r.att).toFixed(1)}" cy="${y}" r="3.2" fill="${col}"
               stroke="#fff" stroke-width="1"/>`;
        s += `<text x="${(BR + 6).toFixed(1)}" y="${y + 3}" font-size="8.5" text-anchor="start"
               fill="${sig ? col : 'var(--ink-3)'}" ${sig ? 'font-weight="700"' : ''} class="num">${sg(r.att)}</text>`;
      } else {
        s += `<line x1="${BL.toFixed(1)}" y1="${y}" x2="${BR.toFixed(1)}" y2="${y}"
               stroke="var(--rule-2)" stroke-width="1" stroke-dasharray="2 3"/>`;
        s += `<circle cx="${mid.toFixed(1)}" cy="${y}" r="3.2" fill="none" stroke="var(--null)"
               stroke-width="1.1" stroke-dasharray="1.5 1.5"/>`;
        s += `<text x="${(BR + 6).toFixed(1)}" y="${y + 3}" font-size="8" text-anchor="start"
               font-style="italic" fill="var(--null)">no estimate</text>`;
      }

      // --- exposure: counterfactual, observed, and the gap between them ---
      if (num(r.obs_mean)) {
        const cf = num(r.cf_mean) ? r.cf_mean : r.obs_mean;
        const a = XL(Math.min(r.obs_mean, cf)), b = XL(Math.max(r.obs_mean, cf));
        const base = r.obs_mean > epa ? 'var(--pos-2)' : r.obs_mean > who ? 'var(--sun-fill)' : 'var(--neg-1)';
        // the level people breathed
        s += `<rect x="${XL(0).toFixed(1)}" y="${(y - 4.5).toFixed(1)}"
               width="${(XL(r.obs_mean) - XL(0)).toFixed(1)}" height="9" fill="${base}"
               stroke="var(--rule)" stroke-width="0.4"/>`;
        // the gap to the no-policy level: what the policy moved, on the level axis
        if (Math.abs(b - a) > 0.4) {
          s += `<rect x="${a.toFixed(1)}" y="${(y - 4.5).toFixed(1)}" width="${(b - a).toFixed(1)}"
                 height="9" fill="${r.obs_mean < cf ? 'var(--good)' : 'var(--bad)'}" fill-opacity="0.75"/>`;
        }
        // the no-policy level itself
        s += `<line x1="${XL(cf).toFixed(1)}" y1="${(y - 6).toFixed(1)}" x2="${XL(cf).toFixed(1)}"
               y2="${(y + 6).toFixed(1)}" stroke="var(--ink-2)" stroke-width="1.4"/>`;
        s += `<text x="${(XL(Math.max(r.obs_mean, cf)) + 4).toFixed(1)}" y="${y + 3}" font-size="8"
               fill="var(--ink-3)" class="num">${r.obs_mean.toFixed(1)}</text>`;
      }
    });

    S.setAttribute('viewBox', `0 0 ${W} ${H}`);
    S.setAttribute('width', W); S.setAttribute('height', H);
    S.innerHTML = s;
  };

  global.mapLegendHTML = function () {
    return '<span><span class="sw" style="background:var(--neg-4)"></span>cleaner (interval clears zero)</span>' +
           '<span><span class="sw" style="background:var(--pos-4)"></span>dirtier</span>' +
           '<span><span class="sw" style="background:var(--null-fill)"></span>interval spans zero, or no monitor</span>' +
           '<span><span class="sw" style="background:var(--sun);opacity:0.5;border:1px solid var(--sun-ink)"></span>priced zone</span>' +
           '<span><span class="sw dot" style="background:var(--sun-ink)"></span>monitor in zone</span>' +
           '<span><span class="sw dot" style="background:var(--ink-2)"></span>monitor outside</span>' +
           '<span><span class="sw" style="background:var(--good);opacity:0.75"></span>pollution avoided vs no-policy</span>' +
           '<span><span class="sw" style="background:none;border-left:2px solid var(--ink-2);width:2px"></span>modelled no-policy level</span>';
  };
})(window);
