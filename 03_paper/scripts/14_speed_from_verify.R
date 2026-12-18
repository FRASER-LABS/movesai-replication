# Source: results/14_speed_from_verify.R in the model repository, commit d2b849c.
# Record of the 2026-12-15 run. Reads measurement files of the private development repository and the service's public pointer; not run by run_paper.sh. Its outputs are frozen in 03_paper/data/.
# results/14_speed_from_verify.R
#
# R4: consume already-measured speed files. Do NOT run the AWS speed gauge.
# Do NOT issue live country-tier compute.
#
# Sources (repo files the movesai side produced):
#   perf/speed_frontier/v18_verify/01_RESULTS.md  (preferred; compute = DRAFT)
#   perf/speed_frontier/v17_verify/ | v16_verify/ | v15_verify/
#   verify/deploy_v18_2026-09-04/RESULTS.md       (storage-served first touch)
#   verify/snapshot_storage_bench_2026-09-04/RESULTS.md
#   verify/snapshot_storage_flip_2026-09-04/RESULTS.md
#
# Writes:
#   results/data/storage_bench.json
#   results/slides/data/bench_now.json
#
# Compute-speed numbers from v18 are DRAFT (levers still landing). Storage-
# served first-touch / warm (4.7 s / 26 ms) are FINAL.

.detect_root = function() {
  r = Sys.getenv("MOVESAI_REPO_ROOT", unset = "")
  if (nzchar(r) && file.exists(file.path(r, "03_paper", "scripts", "00_setup.R"))) return(r)
  if (file.exists(file.path(getwd(), "03_paper", "scripts", "00_setup.R"))) return(getwd())
  if (basename(getwd()) == "scripts" && file.exists("00_setup.R")) {
    return(normalizePath("../.."))
  }
  stop("cannot find movesai repo root; set MOVESAI_REPO_ROOT")
}
Sys.setenv(MOVESAI_REPO_ROOT = .detect_root())
source(file.path(Sys.getenv("MOVESAI_REPO_ROOT"), "03_paper", "scripts", "00_setup.R"))

log_step("14_speed_from_verify.R -- consume measured files only")

v15 = file.path(REPO_ROOT, "perf", "speed_frontier", "v15_verify")
v16 = file.path(REPO_ROOT, "perf", "speed_frontier", "v16_verify")
v17 = file.path(REPO_ROOT, "perf", "speed_frontier", "v17_verify")
v18 = file.path(REPO_ROOT, "perf", "speed_frontier", "v18_verify")
chosen = if (dir.exists(v18)) v18 else if (dir.exists(v17)) v17 else if (dir.exists(v16)) v16 else v15
tag = basename(chosen)
log_ok(sprintf("speed frontier dir: %s", tag))

read_timing = function(path) {
  if (!file.exists(path)) return(NA_real_)
  obj = jsonlite::fromJSON(path, simplifyVector = FALSE)
  t = obj$server_total_ms
  if (is.null(t)) t = obj$`_timing`$total_ms
  if (is.null(t)) t = obj$timing$total_ms
  as.numeric(t)
}

median_or_na = function(x) {
  x = x[is.finite(x)]
  if (!length(x)) NA_real_ else as.numeric(stats::median(x))
}

# v18 01_RESULTS.md already excludes detail-cache hits. Prefer that table
# over raw probe JSON so a cache-hit probe cannot leak into the draft median.
parse_v18_medians = function(md_path) {
  if (!file.exists(md_path)) return(NULL)
  lines = readLines(md_path, warn = FALSE)
    grab = function(code, label) {
    # Section 2 medians only ("| 98 CO2e | 2 | **15,684** |"), never the
    # per-probe table ("| 98 @ 2038 |" includes the excluded cache hit).
    pat = sprintf("^\\|\\s*%s\\s+%s\\b", code, label)
    hit = lines[grepl(pat, lines)]
    if (!length(hit)) return(NA_real_)
    nums = gregexpr("\\*\\*([0-9,]+)\\*\\*|\\|\\s*([0-9,]+)\\s*\\|", hit[[1]])
    # Third numeric cell is median server_ms (n usable | median | tier).
    cells = strsplit(hit[[1]], "\\|")[[1]]
    cells = trimws(cells)
    cells = cells[nzchar(cells)]
    if (length(cells) < 3) return(NA_real_)
    raw = gsub("[^0-9.]", "", cells[[3]])
    if (!nzchar(raw)) return(NA_real_)
    as.numeric(raw)
  }
  list(`98` = grab("98", "CO2e"), `3` = grab("3", "NOx"), `110` = grab("110", "PM2.5"))
}

parse_storage_served = function(md_path) {
  out = list(first_touch_ms = NA_real_, warm_ms = NA_real_,
             source = md_path, measured_at = "2026-09-04")
  if (!file.exists(md_path)) return(out)
  lines = readLines(md_path, warn = FALSE)
  cold = lines[grepl("CO2e 2025 country, COLD", lines, fixed = TRUE)]
  warm = lines[grepl("CO2e 2025 country, WARM", lines, fixed = TRUE)]
  pull_ms = function(ln) {
    if (!length(ln)) return(NA_real_)
    m = regmatches(ln[[1]], regexpr("\\*\\*([0-9,]+)\\s*ms\\*\\*", ln[[1]]))
    if (!length(m) || !nzchar(m)) {
      m = regmatches(ln[[1]], regexpr("([0-9,]+)\\s*ms", ln[[1]]))
    }
    as.numeric(gsub("[^0-9.]", "", m))
  }
  out$first_touch_ms = pull_ms(cold)
  out$warm_ms = pull_ms(warm)
  out
}

country_ms = list(`98` = NA_real_, `3` = NA_real_, `110` = NA_real_)
compute_draft = identical(tag, "v18_verify")
v18_md = file.path(chosen, "01_RESULTS.md")
if (identical(tag, "v18_verify") && file.exists(v18_md)) {
  parsed = parse_v18_medians(v18_md)
  if (!is.null(parsed)) country_ms = parsed
  log_ok(sprintf("v18 draft medians ms (cache-hits already excluded): 98=%.0f 3=%.0f 110=%.0f",
                 country_ms[["98"]], country_ms[["3"]], country_ms[["110"]]))
} else {
  probe_dir = file.path(chosen, "results")
  co2e = c(
    read_timing(file.path(probe_dir, "probe_98_2038.json")),
    read_timing(file.path(probe_dir, "probe_98_2039.json")),
    read_timing(file.path(probe_dir, "probe_98_2041.json"))
  )
  nox = c(
    read_timing(file.path(probe_dir, "probe_3_2038.json")),
    read_timing(file.path(probe_dir, "probe_3_2039.json"))
  )
  pm = c(
    read_timing(file.path(probe_dir, "probe_110_2038.json")),
    read_timing(file.path(probe_dir, "probe_110_2039.json"))
  )
  country_ms = list(
    `98` = median_or_na(co2e),
    `3` = median_or_na(nox),
    `110` = median_or_na(pm)
  )
  log_ok(sprintf("%s medians ms: 98=%.0f 3=%.0f 110=%.0f",
                 tag, country_ms[["98"]], country_ms[["3"]], country_ms[["110"]]))
}

served_md = file.path(REPO_ROOT, "verify", "deploy_v18_2026-09-04", "RESULTS.md")
served = parse_storage_served(served_md)
log_ok(sprintf("storage-served first-touch=%.0f ms warm=%.0f ms (FINAL)",
               served$first_touch_ms, served$warm_ms))

# Website-object benches (2026-09-04 RESULTS.md). Distinct from API
# storage-served country first-touch.
storage = list(
  source = c(
    "verify/snapshot_storage_bench_2026-09-04/RESULTS.md",
    "verify/snapshot_storage_flip_2026-09-04/RESULTS.md",
    "verify/deploy_v18_2026-09-04/RESULTS.md"
  ),
  measured_at = "2026-09-04",
  connect_cold_ms = 259.1,
  storage_cold_ms = 331.5,
  storage_warm_ms = 133.8,
  wire_mb = 0.43,
  decoded_mb = 1.71,
  incremental_usd = 0,
  first_view_map_s_min = 1.46,
  first_view_map_s_max = 1.85,
  p35_status = "UNMET",
  fingerprint_at_bench = NA_character_,  # historic bench; id not kept in code
  served_first_touch_ms = served$first_touch_ms,
  served_warm_ms = served$warm_ms,
  served_first_touch_s = if (is.finite(served$first_touch_ms)) {
    served$first_touch_ms / 1000
  } else NA_real_,
  served_final = TRUE,
  served_source = "verify/deploy_v18_2026-09-04/RESULTS.md"
)
save_json(storage, "storage_bench")

# --- :v25 verification run (verify/v25_verify) -- the paper's speed source ---
# Country medians: rerun10/01_RESULTS.md (10 genuine probes per pollutant).
# County / state medians: county_state/probe_*.json (probe_county_state.py,
# 10 genuine probes each, same protocol). Date: SPEED.md title.
v25_dir = file.path(REPO_ROOT, "verify", "v25_verify")
v25_md  = file.path(v25_dir, "rerun10", "01_RESULTS.md")
parse_v25_medians = function(md_path) {
  # "| CO2e | 98 | 10 | 13558.5 | ..." : cells = name, code, n, median total_ms
  lines = readLines(md_path, warn = FALSE, encoding = "bytes")
  grab = function(code) {
    for (ln in lines) {
      cells = trimws(strsplit(ln, "|", fixed = TRUE)[[1]]); cells = cells[nzchar(cells)]
      if (length(cells) >= 4 && identical(cells[[2]], code) && grepl("^[0-9.]+$", cells[[4]])) {
        return(as.numeric(cells[[4]]))
      }
    }
    NA_real_
  }
  list(`98` = grab("98"), `3` = grab("3"), `110` = grab("110"))
}
v25_country = parse_v25_medians(v25_md)
probe_ms = function(tier) {
  f = list.files(file.path(v25_dir, "county_state"),
                 pattern = sprintf("^probe_%s_.*[.]json$", tier), full.names = TRUE)
  ps = lapply(f, jsonlite::fromJSON, simplifyVector = TRUE)
  ok = vapply(ps, function(p) identical(as.integer(p$http_status), 200L), logical(1))
  list(ms = vapply(ps[ok], function(p) as.numeric(p$server_total_ms), numeric(1)),
       n_geoid = if (length(ps)) ps[[1]]$geoid_count else NA_integer_)
}
v25_cty = probe_ms("county"); v25_st = probe_ms("state")
v25_date = sub(".*[(]([0-9]{4}-[0-9]{2}-[0-9]{2})[)].*", "\\1",
               readLines(file.path(v25_dir, "SPEED.md"), n = 1, warn = FALSE))
speed_v25 = list(
  source = c("verify/v25_verify/rerun10/01_RESULTS.md",
             "verify/v25_verify/county_state/probe_*.json",
             "verify/v25_verify/SPEED.md"),
  measured_at = v25_date,
  country_ms_by_pollutant = v25_country,
  county_ms = median_or_na(v25_cty$ms), county_n = length(v25_cty$ms),
  state_ms = median_or_na(v25_st$ms), state_n = length(v25_st$ms),
  state_counties = v25_st$n_geoid,
  country_counties = 3228L,
  instance = list(vcpu = 4, gb = 8))
save_json(speed_v25, "speed_v25")
log_ok(sprintf("v25 medians ms: county=%.0f state=%.0f co2e=%.0f nox=%.0f pm25=%.0f",
               speed_v25$county_ms, speed_v25$state_ms, v25_country[["98"]],
               v25_country[["3"]], v25_country[["110"]]))
country_ms = v25_country
compute_draft = FALSE

slides_dir = file.path(RESULTS_DIR, "slides", "data")
dir.create(slides_dir, recursive = TRUE, showWarnings = FALSE)
bench_now = list(
  measured_at = v25_date,
  source = "verify/v25_verify",
  image_tag = ":v25",
  country_server_s = country_ms[["98"]] / 1000,
  country_ms_by_pollutant = country_ms,
  compute_final = TRUE,
  compute_draft = compute_draft,
  draft_reason = if (compute_draft) {
    "v18 genuine-compute medians are a draft. Speed levers (threads, cache byte bounds) were still being applied. Do not finalise StatBenchCountry* today."
  } else {
    "Older verify dir; still treat country compute as not-final until a post-lever re-measure lands."
  },
  n_probes = list(co2e = NA, nox = NA, pm25 = NA),
  instance = list(vcpu = 4, gb = 8),
  price_monthly = NA,
  price_monthly_idle_floor = NA,
  price_monthly_realistic = NA,
  price_monthly_always_active_max = NA,
  base_url = NA_character_,  # service address removed from the public copy
  note = "Country-tier genuine no-snapshot compute from the named verify dir. DRAFT. Cost fields left null -- P7 is Tim's AWS bill read, not this file."
)
writeLines(jsonlite::toJSON(bench_now, auto_unbox = TRUE, pretty = TRUE, na = "null",
                            digits = 10),
           file.path(slides_dir, "bench_now.json"))
log_ok(sprintf("wrote %s", file.path(slides_dir, "bench_now.json")))

# Stage B signal: the public pointer (brief: curl on /snapshots/current).
# This is not a paper accuracy path -- fingerprint + published_at only.
pointer_url = Sys.getenv("MOVESAI_SNAPSHOT_POINTER_URL", unset = "")  # public pointer address removed from this copy; set it to rerun
if (!nzchar(pointer_url)) stop("Record script: set MOVESAI_SNAPSHOT_POINTER_URL to the stored-results pointer to rerun it.")
ptr = tryCatch({
  obj = jsonlite::fromJSON(pointer_url, simplifyVector = TRUE)
  list(
    source = pointer_url,
    fingerprint = obj$fingerprint,
    published_at = obj$published_at %||% NA_character_,
    n_objects = obj$objects %||% NA_integer_,
    stage_b_ready = !identical(as.character(obj$fingerprint), STAGE_A_FINGERPRINT)
  )
}, error = function(e) {
  log_warn(sprintf("public pointer unread: %s", conditionMessage(e)))
  NULL
})
if (!is.null(ptr)) {
  save_json(ptr, "published_pointer")
  log_ok(sprintf("published pointer fingerprint=%s stage_b=%s",
                 ptr$fingerprint, ptr$stage_b_ready))
}

# --- Bands activity model speed (verify/activity_v3/speed_v3.csv -> speed_v3.json) ---
# Schema and rules: results/speed_v3_lib.R header. Rscript 14_speed_from_verify.R [--fixture [path]]
# --fixture reads the FAKE DATA test fixture and writes speed_v3_fixture.json, never speed_v3.json.
source(file.path(REPO_ROOT, "03_paper", "scripts", "speed_v3_lib.R"))
cli = commandArgs(trailingOnly = TRUE)
use_fixture = "--fixture" %in% cli
v3_csv = file.path(REPO_ROOT, "verify", "activity_v3", "speed_v3.csv")
if (use_fixture) v3_csv = file.path(REPO_ROOT, "results", "tests", "fixtures", "speed_v3_fixture.csv")
if (file.exists(v3_csv)) {
  prev_path = file.path(DATA_DIR, "speed_v26.json")
  prev = if (file.exists(prev_path)) jsonlite::fromJSON(prev_path, simplifyVector = TRUE) else NULL
  carried = if (!is.null(prev)) list(
    state_ms = prev$state_ms, state_n = prev$state_n, state_counties = prev$state_counties,
    country_counties = prev$country_counties, source_label = "speed_v26.json (state not re-measured)")
  speed_v3 = build_speed_v3(v3_csv, fixture = use_fixture, carried = carried)
  # County and state times are EMISSIONS requests (POST /emissions/baseline, one county-year; all New York counties),
  # measured by verify/activity_v3/server_speed_county_state.R the way October's probe_county_state.py did. The
  # "county" row of speed_v3.csv is one /activity/predict request, a different quantity, kept as activity_county_ms.
  # Whole-country wall time (client_ms) of the genuine CO2e probes, from the meta file written with speed_v3.csv.
  meta_csv = file.path(dirname(v3_csv), "speed_v3_meta.csv")
  if (!use_fixture && file.exists(meta_csv)) {
    mt = utils::read.csv(meta_csv, colClasses = c(pollutant = "character", request = "character"))
    w = mt$client_ms[mt$request == "country" & mt$pollutant == "98" & mt$ok %in% TRUE]
    if (length(w)) { speed_v3$country_wall_ms_co2e = .speed_med(w); speed_v3$country_wall_n = length(w) }
  }
  cs_csv = file.path(dirname(v3_csv), "speed_county_state.csv")
  cs_cnt = file.path(dirname(v3_csv), "speed_county_state_counts.csv")
  if (!use_fixture && file.exists(cs_csv)) {
    cs = read_speed_v3_csv(cs_csv)
    cty = cs$server_ms[cs$request == "county"]; st = cs$server_ms[cs$request == "state"]
    stopifnot(length(cty) >= 5, length(st) >= 5)
    speed_v3$activity_county_ms = speed_v3$county_ms; speed_v3$activity_county_n = speed_v3$county_n
    speed_v3$county_ms = .speed_med(cty); speed_v3$county_n = length(cty)
    speed_v3$county_min_ms = min(cty); speed_v3$county_max_ms = max(cty)
    speed_v3$state_ms = .speed_med(st); speed_v3$state_n = length(st)
    speed_v3$state_min_ms = min(st); speed_v3$state_max_ms = max(st)
    speed_v3$state_carried_from = NULL
    speed_v3$county_state_measured_at = format(as.Date(substr(max(cs$measured_utc), 1, 10)))
    speed_v3$measured_at = max(speed_v3$measured_at, speed_v3$county_state_measured_at)
    speed_v3$source = c(speed_v3$source, "speed_county_state.csv (county and state, emissions requests)")
    if (file.exists(cs_cnt)) {
      cn = utils::read.csv(cs_cnt)
      speed_v3$state_counties = cn$state_counties[1]; speed_v3$country_counties = cn$country_counties[1]
    }
  }
  save_json(speed_v3, if (use_fixture) "speed_v3_fixture" else "speed_v3")
  log_ok(sprintf("speed_v3%s written from %s", if (use_fixture) "_fixture" else "", basename(v3_csv)))
} else {
  log_warn("verify/activity_v3/speed_v3.csv not present yet (D4); speed_v3.json not written")
}

log_ok("14_speed_from_verify.R done")
