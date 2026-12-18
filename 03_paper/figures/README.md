# figures: the paper's HTML figures

Each figure is HTML and inline SVG in `src/`, drawn from the frozen JSON in `data/`
(nothing is typed in by hand). Playwright screenshots it at 3x scale to a PNG in `out/`.

## Render

```
cd 03_paper/figures
npm ci                          # Playwright 1.56.1, pinned by package-lock.json
npx playwright install chromium
node render.mjs                 # all nine manifest entries; node render.mjs county for one
```

The renderer fails on any page error and checks each PNG is exactly 3x its authored width.
Set `FIGURE_CHROMIUM` to use a specific browser binary. Needs only the frozen `data/`, no network.

## Which figure is which (`manifest.json`)

smoke (renderer check), overview (Fig 1), national (Fig 3), countymap (Fig 4),
animations and app (the two browser-capture panels, Figs 2 and 5), q6a-tompkins,
q6b-ladder and q6c-texas (case-study and rate-ladder figures).

## Browser captures, recorded 2026-12-15

`capture/capture_animations.mjs` and `capture/capture_app.mjs` took screenshots of the
live MOVESAI app (Figs 2 and 5); `capture/capture_neighborhood.mjs` took the five
Neighborhood-tab screenshots (Figs 8a, 8b, 9, 10, A1). They are records. Without the live
app they stop with one sentence. Their results are frozen in `assets/` and `data/`
(`capture_*.json`), and the Neighborhood PNGs are in `out/`.

`tools/build_county_map_data.py` and `tools/build_tract_geo.py` fetch from the network
and are records too: the frozen output is `data/county_map_2025.json` and
`data/tompkins_tracts_geo.json`. `template/` and `tools/write_meta.mjs` need the private
source repository and are not part of replication.

## `out/`

`out/` holds the paper's committed PNGs (and three PDFs from the R scripts) as the frozen
reference. `node render.mjs` overwrites the nine rendered ones; a different browser build
gives small anti-aliasing differences (about 1 to 6 percent of pixels differ, almost all by
under 32 of 255). Restore the reference with `git checkout -- out/`.
