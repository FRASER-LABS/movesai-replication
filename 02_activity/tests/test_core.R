# test_core.R -- core checks for the skeleton. Run: Rscript 02_activity/runme.R test
# Uses testthat expectations; each block prints PASS or FAIL, and the script stops if any fails.
library(testthat)

real_root = getOption("activity.root", ".")
if (!exists("read_config")) source(file.path(real_root, "R", "functions.R"))

results = list()
check = function(name, code) {
  ok = tryCatch({ force(code); TRUE }, error = function(e) { message("  ", conditionMessage(e)); FALSE })
  cat(if (ok) "PASS" else "FAIL", "-", name, "\n")
  results[[name]] <<- ok
}

# A throwaway copy of the folder (config, R, empty board) so tests never touch the real board.
tmp_root = tempfile("activity_test_")
dir.create(file.path(tmp_root, "config", "candidates"), recursive = TRUE)
dir.create(file.path(tmp_root, "R"))
file.copy(file.path(real_root, "config", "base.yml"), file.path(tmp_root, "config"))
file.copy(list.files(file.path(real_root, "config", "candidates"), full.names = TRUE),
          file.path(tmp_root, "config", "candidates"))
file.copy(file.path(real_root, "R", "functions.R"), file.path(tmp_root, "R"))
writeLines(paste(BOARD_COLS, collapse = ","), file.path(tmp_root, "LEADERBOARD.csv"))
old = options(activity.root = tmp_root)

cfg = read_config("C1")
dummy = function(target = "vmt", fold = "1", ...) {
  r = list(candidate = "C1", label = cfg$label, target = target, split = "county_5fold", fold = fold,
           config_hash = config_hash(cfg), corpus_sha = "corpus_dummy", split_fp = "fp_dummy",
           code_hash = code_hash(), objective_version = cfg$objective_version,
           sel_metric = 0.1, command = "test")
  r$run_id = make_run_id(r$config_hash, r$corpus_sha, r$split_fp, r$code_hash)
  modifyList(r, list(...))
}

check("candidate override merges onto base", {
  expect_equal(read_config("C1w_sqrt")$weight$kind, "sqrt_pop")
  expect_equal(read_config("C1w_sqrt")$weight$normalize, "mean_1")
  expect_equal(read_config("C1")$model$tweedie_variance_power, 1.1)
})
check("run id deterministic", {
  a = make_run_id(config_hash(cfg), "c", "s", code_hash())
  b = make_run_id(config_hash(read_config("C1")), "c", "s", code_hash())
  expect_identical(a, b); expect_equal(nchar(a), 12)
  expect_false(identical(a, make_run_id(config_hash(cfg), "c2", "s", code_hash())))
})
check("board refuses rows without hashes or with another objective_version", {
  expect_error(board_append(dummy(corpus_sha = NA)), "corpus_sha")
  expect_error(board_append(dummy(code_hash = "")), "code_hash")
  expect_error(board_append(dummy(split_fp = NA)), "split_fp")
  expect_error(board_append(dummy(objective_version = 2), cfg), "objective_version")
  expect_error(board_append(dummy(not_a_column = 1)), "Unknown")
  expect_equal(nrow(board_read()), 0)
})
check("dummy run appends; duplicate key skipped", {
  expect_true(board_append(dummy(), cfg))
  expect_true(board_append(dummy(target = "vehicles"), cfg))
  expect_message(expect_false(board_append(dummy(), cfg)), "duplicate")
  expect_equal(nrow(board_read()), 2)
})
check("board: same key with different split_fp STOPS; new code_hash appends a new row", {
  expect_error(board_append(dummy(split_fp = "fp_other"), cfg), "collision")
  expect_true(board_append(dummy(code_hash = "code_v2", timestamp_utc = "2099-01-01T00:00:00Z"), cfg))
  expect_true(board_append(dummy(corpus_sha = "corpus_v2", timestamp_utc = "2099-01-02T00:00:00Z"), cfg))
  n = board_newest(board_read()[, notes := "sample=selection"])
  expect_equal(n[target == "vmt", corpus_sha], "corpus_v2")
  expect_equal(nrow(n[target == "vmt"]), 1)
  b = board_read(); b = b[!(code_hash == "code_v2" | corpus_sha == "corpus_v2")]; fwrite(b, board_file(), na = "")
  unlink(Sys.glob(file.path(tmp_root, "runs", "*")), recursive = TRUE)
  for (i in seq_len(nrow(b))) run_metrics_add(b[i])
})
check("knob_diff: C1 gives {}, C1w_sqrt gives weight.kind, features.never and prose are ignored", {
  expect_identical(knob_diff(read_config("C1")), "{}")
  expect_identical(knob_diff(read_config("C1w_sqrt")), "{\"weight.kind\":\"sqrt_pop\"}")
  expect_identical(knob_diff(read_config("C1la")), "{\"features.density\":\"land_area\"}")
  x = read_config("C1"); x$hypothesis = "other"; x$notes = "n"; x$features$never = c("county")
  expect_identical(knob_diff(x), "{}")
  expect_identical(knob_diff(read_config("C3")), "{\"features.extra\":[\"log_pop\",\"log_area_land\"]}")
})
check("board_backfill fills only empty hypothesis/knob_diff, is idempotent, leaves other columns alone", {
  b0 = board_read(); expect_true(all(is.na(b0$hypothesis)) && all(is.na(b0$knob_diff)))
  id = b0$run_id[1]
  dir.create(act_path("runs", id), showWarnings = FALSE, recursive = TRUE)
  jsonlite::write_json(c(read_config("C1w_sqrt"), list(features_used = c("year", "state"))), act_path("runs", id, "config.json"),
                       auto_unbox = TRUE, digits = NA)
  suppressMessages(board_backfill())
  b1 = board_read()
  expect_equal(b1$knob_diff[1], "{\"weight.kind\":\"sqrt_pop\"}")
  expect_true(all(b1$knob_diff == b1$knob_diff[1]))          # the dummy rows share one run id and one config.json
  expect_true(all(b1$hypothesis == read_config("C1")$hypothesis))
  other = setdiff(BOARD_COLS, c("hypothesis", "knob_diff"))
  expect_identical(b1[, ..other], b0[, ..other])
  m = jsonlite::read_json(act_path("runs", id, "metrics.json"))
  expect_equal(m$board_rows[[1]]$knob_diff, b1$knob_diff[1])
  txt = readLines(board_file()); mt = readLines(act_path("runs", id, "metrics.json"))
  suppressMessages(board_backfill())
  expect_identical(readLines(board_file()), txt); expect_identical(readLines(act_path("runs", id, "metrics.json")), mt)
  expect_true(suppressMessages(board_rebuild_check()))
  b = board_read(); b[, c("hypothesis", "knob_diff") := NA_character_]; fwrite(b, board_file(), na = "")
  unlink(act_path("runs", id, "config.json"))
  for (i in seq_len(nrow(b))) { f = act_path("runs", b$run_id[i], "metrics.json"); m = jsonlite::read_json(f)
    for (k in seq_along(m$board_rows)) m$board_rows[[k]][c("hypothesis", "knob_diff")] = list(NULL)
    jsonlite::write_json(m, f, auto_unbox = TRUE, pretty = TRUE, na = "null", null = "null", digits = NA) }
})
check("read_config refuses a candidate that sets gates/selection/splits/seeds/size_groups/objective_version/corpus", {
  for (k in CANDIDATE_FORBIDDEN) {
    f = file.path(tmp_root, "config", "candidates", "Zbad.yml")
    yaml::write_yaml(setNames(list(list(x = 1)), k), f)
    expect_error(read_config("Zbad"), k)
  }
  unlink(file.path(tmp_root, "config", "candidates", "Zbad.yml"))
})
check("tract_test_counties stops unless exactly 20", {
  d = file.path(tmp_root, "repo", "02_activity", "inputs", "tract_prototype"); dir.create(d, recursive = TRUE)
  jsonlite::write_json(list(counties = lapply(1:19, function(i) list(geoid = sprintf("%05d", i)))), file.path(d, "results.json"), auto_unbox = TRUE)
  old_r = Sys.getenv("MOVESAI_REPO_ROOT"); Sys.setenv(MOVESAI_REPO_ROOT = file.path(tmp_root, "repo"))
  on.exit(Sys.setenv(MOVESAI_REPO_ROOT = old_r))
  expect_error(tract_test_counties(), "exactly 20")
  jsonlite::write_json(list(counties = lapply(1:20, function(i) list(geoid = sprintf("%05d", i)))), file.path(d, "results.json"), auto_unbox = TRUE)
  expect_length(tract_test_counties(), 20)
})
check("run_candidate requires data/year_support.csv on the real path", {
  expect_error(run_candidate(list(candidate = "C1", sample = "selection", split = "county5", fold = 1L, target = "vmt")), "year_support")
})
check("sel_metric: zero predicted county total floored (no Inf) and counted", {
  toy = data.frame(county = c("a", "b"), size_group = 1, pred = c(0, 100), true = c(100, 100))
  v = sel_metric(toy)
  expect_true(is.finite(v)); expect_equal(attr(v, "n_zero_pred"), 1)
})
check("lightgbm params: deterministic and force_col_wise", {
  pr = lgb_params(cfg, 2)
  expect_true(isTRUE(pr$deterministic)); expect_true(isTRUE(pr$force_col_wise)); expect_equal(pr$num_threads, 2L)
})
check("inputs manifest: sha256 + size per input, digest changes with content, written under runs/inputs", {
  a = file.path(tmp_root, "in_a.txt"); writeLines("x", a)
  m1 = inputs_manifest(c(a = a, gone = file.path(tmp_root, "nope.rds")))
  expect_true(file.exists(file.path(tmp_root, "runs", "inputs", "INPUTS.json")))
  expect_equal(m1$files[[2]]$sha256, "MISSING")
  Sys.sleep(1.1); writeLines("y", a)
  expect_false(identical(m1$digest, inputs_manifest(c(a = a, gone = file.path(tmp_root, "nope.rds")))$digest))
  expect_false(identical(make_run_id("c", "s", "f", "k", "d1"), make_run_id("c", "s", "f", "k", "d2")))
})
check("split fingerprint by geoid|year keys: row order free; inner holdout counts", {
  g = data.table(geoid = rep(c("a", "b", "c"), each = 2), year = 2020L, sourcetype = 1:2)
  m = list(test = g$geoid == "a", inner = g$geoid == "b")
  o = 6:1; g2 = g[o]; m2 = list(test = m$test[o], inner = m$inner[o])
  expect_identical(split_fp_keys(g, m, "county5"), split_fp_keys(g2, m2, "county5"))
  expect_false(identical(split_fp_keys(g, m, "county5"), split_fp_keys(g, list(test = m$test, inner = g$geoid == "c"), "county5")))
})
check("VMT grid drops road type 1 rows (toy corpus WITH rt1 rows)", {
  corp = data.frame(geoid = "a", year = 2020, sourcetype = 21, fueltype = 1, regclass = 30,
                    roadtype = c(1, 2, 3), vmt = c(999, 10, 5), vehicles = c(4, 4, 4))
  g = build_grid(corp, year_support(corp), "vmt")
  expect_false(any(g$roadtype == 1)); expect_equal(sum(g$vmt), 15)
  expect_equal(build_grid(corp, year_support(corp), "vehicles")$vehicles, 4)
})
check("B1 medians come from training rows only", {
  g = data.table(geoid = c("a", "b", "c", "d"), year = 2020L, sourcetype = 21L, rate = c(1, 3, 1000, 50))
  m = list(train = c(TRUE, TRUE, FALSE, FALSE), test = c(FALSE, FALSE, FALSE, TRUE), inner = c(FALSE, FALSE, TRUE, FALSE))
  expect_equal(b1_predict(g, m, "sourcetype"), 2)
  g[, sourcetype := c(21L, 21L, 21L, 99L)]
  expect_equal(b1_predict(g, m, "sourcetype"), 0)   # unseen cell
})
check("categorical codes stable across training subsets", {
  d1 = data.table(state = c("06", "36"), sourcetype = c(21L, 31L)); d2 = data.table(state = c("36"), sourcetype = 31L)
  expect_equal(feature_matrix(d1, c("state", "sourcetype"))[2, ], feature_matrix(d2, c("state", "sourcetype"))[1, ])
  expect_equal(unname(feature_matrix(d2, "state")[1, 1]), 36)
})
check("exclusion counts per single reason", {
  ex = data.table(geoid = c("a", "a", "b", "c"), year = 1:4, excluded = c(TRUE, TRUE, TRUE, FALSE),
                  reason = c("no_density_pw;", "no_population;no_density_pw;", "flagged_v3;", ""))
  ec = exclusion_counts(ex)
  expect_equal(ec[reason == "no_density_pw", county_years], 2); expect_equal(ec[reason == "no_density_pw", counties], 1)
  expect_equal(sum(ec$reason == "flagged_v3"), 1)
})
check("exclusion_table: replaced_partial source_policy -> partial_run_in_objects; flagged_v3 kept apart", {
  cy = data.table(geoid = c("23005", "23005", "01001"), year = c(2010L, 2011L, 2010L))
  cf = data.table(geoid = cy$geoid, year = cy$year, pop = 100, area_land = 5, density_pw = 1)
  man = data.table(geoid = cy$geoid, year = cy$year, exclude_from_training = c("0", "0", "1"), status = "ok",
                   source_policy = c("replaced_partial", "same_order", "kept_v2"))
  ex = exclusion_table(cy, man, cf)
  expect_equal(ex[geoid == "23005" & year == 2010L, reason], "partial_run_in_objects;")
  expect_true(!ex[geoid == "23005" & year == 2011L, excluded])
  expect_equal(ex[geoid == "01001", reason], "flagged_v3;")
})
check("select_winner averages over folds then the two targets; pooled K1 FAIL -> out; no tracts.json -> pending; K5 lists", {
  rc = read_config()
  mk = function(cand, tg, fold, sm, k1ratio = 1, tracts = TRUE, rmse = 10) {
    id = paste(cand, tg, fold, sep = "_"); rdir = file.path(tmp_root, rc$paths$runs_dir, id)
    dir.create(rdir, recursive = TRUE, showWarnings = FALSE)
    fwrite(data.table(geoid = paste0("0100", fold), year = 2020L, pred = 100 * k1ratio, true = 100, pop = 1, state = "01", size_group = 1L),
           file.path(rdir, "county_totals.csv"))
    fwrite(data.table(sourcetype = 21L, n = 20000L, RMSE = rmse, level = "sourcetype"), file.path(rdir, "strata.csv"))
    if (tracts) jsonlite::write_json(list(K2_pass = TRUE, K3_pass = TRUE), file.path(rdir, "tracts.json"), auto_unbox = TRUE)
    board_row(list(run_id = id, timestamp_utc = "2026-01-01T00:00:00Z",
      candidate = cand, target = tg, split = "county5", fold = fold, sel_metric = sm, notes = "sample=selection",
      K1 = "FAIL", K2 = "UNTESTED", K3 = "UNTESTED", K4 = "PASS", K5 = "UNTESTED", K6 = "PASS"))
  }
  b = rbindlist(list(mk("C1", "vmt", 1, 0.1, rmse = 13), mk("C1", "vmt", 2, 0.3), mk("C1", "vehicles", 1, 0.4),
                     mk("C2", "vmt", 1, 0.05, tracts = FALSE), mk("C2", "vehicles", 1, 0.05, tracts = FALSE),
                     mk("C3", "vmt", 1, 0.01, k1ratio = 0.5), mk("C3", "vehicles", 1, 0.01),
                     mk("B0", "vmt", 1, 0.9), mk("B0", "vehicles", 1, 0.9)))
  s = select_winner(b, rc)
  expect_equal(s[candidate == "C1", sel_metric], (0.2 + 0.4) / 2)
  expect_equal(s[candidate == "C1", K1], "PASS")   # per-fold board cells say FAIL; pooled files decide
  expect_equal(s[candidate == "C2", status], "pending"); expect_equal(s[candidate == "C3", status], "out")
  expect_equal(s[winner == TRUE, candidate], "C1")
  expect_equal(sort(s[finalist == TRUE, candidate]), c("C1", "C2"))
  expect_match(s[candidate == "C1", K5], "LISTED (1 strata worse); 1 fold-targets without B0", fixed = TRUE)
  expect_match(s[candidate == "C2", K5], "PASS (0 strata worse)", fixed = TRUE)
  write_selection(s, file.path(tmp_root, "sel"))
  expect_true(file.exists(file.path(tmp_root, "sel", "SELECTION.md")))
  expect_equal(nrow(fread(file.path(tmp_root, "sel", "K5_C1.csv"))), 1L)
  expect_true(any(grepl("K1 is judged on all held-out counties pooled over folds", readLines(file.path(tmp_root, "sel", "SELECTION.md")))))
  unlink(file.path(tmp_root, rc$paths$runs_dir, unique(b$run_id)), recursive = TRUE)
})
check("rebuild check passes after a dummy run", expect_true(suppressMessages(board_rebuild_check())))
check("rebuild check fails after a hand edit", {
  b = board_read(); b[1, sel_metric := "0.0001"]; fwrite(b, board_file(), na = "")
  expect_false(suppressMessages(board_rebuild_check()))
})
check("board md and STATE.md generate", {
  writeLines("done: [S0a skeleton]\nin_progress: []\nblocked: []\ndecisions: []", file.path(tmp_root, "state.yml"))
  write_board_md(); checkin()
  expect_true(file.exists(file.path(tmp_root, "STATE.md")))
})
check("reconstruct_total: zero people gives exactly zero; negative rate floors at 0", {
  expect_identical(reconstruct_total(c(5, -3, NaN), c(0, 1000, 0)), c(0, 0, 0))
  expect_equal(reconstruct_total(250, 2000), 500)
})
check("sel_metric on a toy table", {
  toy = data.frame(county = c("a", "a", "b", "c", "d"), size_group = c(1, 1, 1, 2, 2),
                   pred = c(50, 50, 200, 100, 100), true = c(50, 50, 100, 100, 100))
  # group 1: |log(100/100)| = 0, |log(200/100)| = log 2 -> median log(2)/2; group 2: 0 -> mean log(2)/4
  expect_equal(as.numeric(sel_metric(toy)), log(2) / 4)
})
check("strata_metrics flags small strata, never drops", {
  toy = data.frame(g = c("x", "x", "y"), pred = c(1, 2, 3), true = c(1, 2, 4))
  s = strata_metrics(toy, by = "g", n_floor = 2)
  expect_equal(nrow(s), 2); expect_equal(s[g == "y", below_floor], TRUE)
})
check("split_fingerprint stable and order-free", {
  expect_identical(split_fingerprint(c(3, 1, 2)), split_fingerprint(1:3))
  expect_identical(split_fingerprint(0:9), split_fingerprint(0:9))
  expect_equal(nchar(split_fingerprint(0:9)), 16)
  expect_false(identical(split_fingerprint(0:9), split_fingerprint(1:10)))
  expect_identical(split_fingerprint(c(5, 0, 3, 2^33 + 7)), "4bca78a6eeb0d903")  # same indices in harness.py
})

check("build_grid zero-fills inside year support only", {
  corp = data.frame(geoid = c("a", "a", "b"), year = c(2020, 2020, 2020), sourcetype = c(21, 31, 21),
                    fueltype = 1, regclass = 30, roadtype = c(2, 2, 3), vmt = c(10, 5, 7), vehicles = c(4, 2, 3))
  sup = year_support(corp)                       # 3 combinations present in 2020
  g = build_grid(corp, sup, "vmt")
  expect_equal(nrow(g), 6)                       # 2 counties x 3 combinations
  expect_equal(g[geoid == "b" & sourcetype == 31, vmt], 0)
  expect_equal(sum(g$vmt), 22)
  expect_equal(nrow(build_grid(corp, sup[roadtype == 2], "vmt")), 4)   # outside support never appears
  v = build_grid(corp, sup, "vehicles")
  expect_equal(nrow(v), 4); expect_equal(v[geoid == "b" & sourcetype == 31, vehicles], 0)
})
check("density_pw: population-weighted tract density; zero pop or area excluded", {
  tr = data.frame(parent_geoid = c("x", "x", "x", "x"), pop = c(100, 300, 0, 50), area_km2 = c(10, 1, 5, 0))
  d = density_pw_from_tracts(tr)
  # densities 10 and 300, weights 100 and 300 -> (100*10 + 300*300) / 400 = 227.5
  expect_equal(d$density_pw_ref, 227.5); expect_equal(d$n_tracts, 2)
})


# ---- Splits and training (03, 05) ---------------------------------------------------
toy_counties = function(n = 300) {
  set.seed(7)
  data.table(geoid = sprintf("%02d%03d", rep(1:6, length.out = n), seq_len(n)),
             pop_median = round(exp(runif(n, log(500), log(3e6)))))[, state := substr(geoid, 1, 2)][]
}
check("county splits: no county on both sides of any fold or of its inner holdout", {
  sp = make_county_splits(toy_counties(), cfg, tract_test = c("01001", "02002"))
  expect_true(all(sp[tract_test == TRUE, fold] == 0))
  for (f in 1:5) {
    test = sp[fold == f, geoid]; inner = sp[get(paste0("inner_f", f)) == TRUE, geoid]
    train = sp[fold != f & fold != 0 & !geoid %in% inner, geoid]
    expect_length(intersect(test, train), 0); expect_length(intersect(test, inner), 0)
    expect_length(intersect(inner, train), 0); expect_gt(length(inner), 0)
  }
  expect_setequal(unique(sp[fold > 0, fold]), 1:5)
  expect_true(abs(sp[tract_test == FALSE, mean(in_selection)] - 0.25) < 0.08)
  # row-level masks: no county in both train and test for the county split
  g = data.table(geoid = rep(sp$geoid, each = 3), year = 2020L)
  m = split_masks(g, sp, "county5", 2, cfg)
  expect_length(intersect(g$geoid[m$test], g$geoid[m$train | m$inner]), 0)
})
check("selection sample and folds are deterministic", {
  a = make_county_splits(toy_counties(), cfg); b = make_county_splits(toy_counties()[sample(.N)], cfg)
  expect_identical(a, b)
  expect_identical(splits_fingerprints(a), splits_fingerprints(b))
})
check("weights normalize to mean 1", {
  for (k in c("pop", "sqrt_pop", "log_pop")) expect_equal(mean(make_weight(c(10, 1000, 1e5), k)), 1)
})

# ---- NEI rate (T2) and the P1-P3 predictors (T3) ---------------------------------------------------------
Sys.setenv(MOVESAI_REPO_ROOT = normalizePath(file.path(real_root, ".."), winslash = "/"))
nei_raw = function() { w = as.data.table(readRDS(file.path(repo_root(), "data", "reference", "VMT_wide.rds")))
  w[, geoid := as.character(geoid)]; for (k in c("sourcetype", "fueltype", "regclass", "roadtype")) set(w, j = k, value = as.integer(w[[k]])); w }

check("Tompkins 36109, 2023: every NEI cell of the county is joined (class is not in the key)", {
  w = nei_raw()[geoid == "36109"]
  cells = unique(w[, .(sourcetype, fueltype, roadtype)])
  expect_equal(nrow(cells), 105)
  sf = file.path(real_root, "data", "year_support.csv")
  if (file.exists(sf)) {
    s = fread(sf); yy = unique(s$year); s = unique(s[year == yy[which.min(abs(yy - 2023))] & roadtype %in% 2:5])
    d = data.table(geoid = "36109", year = 2023L)[, c(.SD, s[, .(sourcetype, fueltype, regclass, roadtype)]) , by = .I][, I := NULL]
    d = add_nei(d, "vmt")
    expect_equal(nrow(d), nrow(s))
    got = unique(d[nei_status %in% c("ok", "nei_zero"), .(sourcetype, fueltype, roadtype)])
    expect_equal(nrow(merge(cells, got, by = c("sourcetype", "fueltype", "roadtype"))), 105)
  } else {
    d = add_nei(cbind(cells, geoid = "36109", year = 2023L, regclass = 30L), "vmt")
    expect_equal(sum(d$nei_status %in% c("ok", "nei_zero")), 105)
  }
})
check("class codes: a corpus row (31, fuel 1, regclass 30, road 3) finds the NEI figure stored under class 40", {
  w = nei_raw()[geoid == "36109" & sourcetype == 31L & fueltype == 1L & roadtype == 3L]
  expect_true(40L %in% w$regclass); expect_false(30L %in% w$regclass)
  d = add_nei(data.table(geoid = "36109", year = 2023L, sourcetype = 31L, fueltype = 1L, regclass = 30L, roadtype = 3L), "vmt")
  pop20 = as.data.table(read_refs()$pop)[geoid == "36109" & as.integer(year) == 2020L, as.double(pop)]
  expect_equal(d$nei_status, "ok"); expect_equal(d$nei_rate, sum(w$vmt_mean) / pop20 * 1000)
})
check("tract row carries the parent county's nei_rate exactly; population never changes it", {
  d = data.table(geoid = c("36109000100", "36109000200"), parent_geoid = "36109", year = 2023L, pop = c(100, 5000),
                 sourcetype = 21L, fueltype = 1L, regclass = 20L, roadtype = 3L)
  a = add_nei(d, "vmt", key = "parent_geoid")
  cty = add_nei(data.table(geoid = "36109", year = 2023L, sourcetype = 21L, fueltype = 1L, regclass = 20L, roadtype = 3L), "vmt")
  expect_equal(a$nei_rate, rep(cty$nei_rate, 2)); expect_equal(a$log_nei_rate, rep(log(cty$nei_rate), 2))
  expect_identical(add_nei(copy(d)[, pop := pop * 7], "vmt", key = "parent_geoid")$nei_rate, a$nei_rate)
  expect_false("nei_total" %in% names(a))
  g = add_nei(copy(d)[, rate := 1], "vmt", key = "parent_geoid"); expect_equal(g$nei_rate, a$nei_rate)   # a grid column named rate must not leak in
  expect_true(all(is.na(add_nei(copy(d)[, `:=`(rate = 1, sourcetype = 98L)], "vmt", key = "parent_geoid")$nei_rate)))
})
check("absent cell -> NA + no_cell; zero cell -> NA + nei_zero; unknown county -> no_county; never 0; rows unchanged", {
  nr = nei_rate("vmt"); z = nr[nei_status == "nei_zero"][1]
  d = data.table(geoid = c("36109", "36109", z$geoid, "99999"), year = 2023L, sourcetype = c(21L, 98L, z$sourcetype, 21L),
                 fueltype = c(1L, 1L, z$fueltype, 1L), regclass = 20L, roadtype = c(3L, 3L, z$roadtype, 3L))
  a = add_nei(d, "vmt")
  expect_equal(a$nei_status, c("ok", "no_cell", "nei_zero", "no_county"))
  expect_true(all(is.na(a$nei_rate[2:4]))); expect_false(any(a$nei_rate == 0, na.rm = TRUE))
  expect_equal(nrow(a), nrow(d)); expect_equal(a$geoid, d$geoid)
  expect_equal(nei_year_block(c(2011, 2014, 2017, 2020, 2021, 2005)), c(rep("nei_year", 4), "other_year", "other_year"))
})
check("no feature name is an absolute NEI total; nei_total is never a design_grid column", {
  for (cd in c("C1", "P1", "P2", "P3")) for (tg in c("vmt", "vehicles")) {
    c2 = read_config(cd); c2$run = list(target = tg)
    f = feature_names(c2); expect_false(any(grepl("nei_total|nei_absolute|nei_prior|vmt_mean", f)))
    expect_true(all(f %in% c("year", "state", "urban_c", "urban_u", "urban", "sourcetype", "fueltype", "regclass", "roadtype", "log_density", "log_nei_rate", "z")))
  }
  expect_true("log_nei_rate" %in% feature_names(modifyList(read_config("P1"), list(run = list(target = "vmt")))))
  expect_false("log_nei_rate" %in% feature_names(modifyList(read_config("P2"), list(run = list(target = "vmt")))))
  expect_equal(feature_names(modifyList(read_config("P3"), list(run = list(target = "vmt")))), c("z", "year", "sourcetype", "fueltype", "regclass", "roadtype"))
  cf = county_features(2023L)[geoid == "36109"]
  corp = data.table(geoid = "36109", year = 2023L, sourcetype = 21L, fueltype = 1L, regclass = 20L, roadtype = 2:5, vehicles = 1, vmt = 1)
  g = design_grid(corp, year_support(corp), cf, "vmt", read_config("C1"))
  expect_false("nei_total" %in% names(g)); expect_true(all(c("nei_rate", "log_nei_rate", "nei_status") %in% names(g)))
  expect_equal(nrow(g), 4)
})

# Toy predictors: tiny LightGBM models on random data, run objects built by make_run()
toy_model = function(X, y, n = 8) {
  m = lightgbm::lgb.train(params = list(objective = "tweedie", num_leaves = 4L, min_data_in_leaf = 2L, verbosity = -1L, num_threads = 1L, seed = 1L),
                          data = lightgbm::lgb.Dataset(X, label = y), nrounds = n, verbose = -1L)
  list(model = m, trees_used = n)
}
toy_run = function(cd, feats, X, y, ...) { cfg = read_config(cd); cfg$run = list(target = "vmt"); make_run(cfg, toy_model(X, y), feats, ...) }
check("toy P2: exposure = pop/1000 * nei_rate, total = exposure * max(0, output), NA rows go to the fallback and are counted", {
  set.seed(3); n = 40
  d = data.table(geoid = "36109", year = 2023L, pop = runif(n, 100, 1000), log_density = rnorm(n), nei_rate = runif(n, 1, 9))
  d[, `:=`(log_nei_rate = log(nei_rate), nei_status = "ok")]
  d[c(5, 9, 30), `:=`(nei_rate = NA_real_, log_nei_rate = NA_real_, nei_status = "no_cell")]
  f1 = c("year", "log_density"); f2 = c("year", "log_density", "log_nei_rate")
  X = cbind(year = d$year, log_density = d$log_density); y = runif(n, 0.5, 3)
  fb = toy_run("P1", f2, cbind(X, log_nei_rate = d$log_nei_rate), y * 100)
  p2 = toy_run("P2", f1, X, y, fallback = fb)
  tot = predict_total(p2, copy(d))
  ex = d$pop / 1000 * d$nei_rate; ok = !is.na(ex)
  expect_equal(tot[ok], ex[ok] * pmax(0, predict_rate(p2$fit, d[ok], f1)))
  expect_equal(tot[!ok], predict_total(fb, copy(d[!ok])))
  expect_equal(attr(tot, "fallback_rows"), 3L); expect_false(anyNA(tot))
  d0 = copy(d)[, pop := 0]; expect_equal(sum(predict_total(p2, d0)), 0)
})
check("NEI without road type: the county cell equals the sum over road types, and z uses it only when asked", {
  a = nei_rate("vmt"); b = nei_rate("vmt", road = FALSE)
  x = a[, .(t = sum(nei_total)), by = .(geoid, sourcetype, fueltype)]
  m = merge(x, b, by = c("geoid", "sourcetype", "fueltype")); expect_equal(nrow(m), nrow(b)); expect_equal(m$t, m$nei_total)
  expect_false("roadtype" %in% names(b)); expect_null(read_config("P3")$nei_match); expect_identical(read_config("P4")$nei_match, "no_road")
})
check("toy P3: z is constant across the tracts of a county; the tract ratio equals stage 1's ratio", {
  set.seed(5); n = 60
  s1 = toy_run("C1", c("year", "sourcetype", "log_density"), cbind(year = 2023, sourcetype = sample(c(21, 31), n, TRUE), log_density = rnorm(n)), runif(n, 1, 5))
  s1$rc$run$target = "vmt"
  zz = data.table(z = rnorm(n), year = 2023, sourcetype = sample(c(21, 31), n, TRUE), fueltype = 1, regclass = 20, roadtype = 3)
  p3 = toy_run("P3", c("z", "year", "sourcetype", "fueltype", "regclass", "roadtype"), as.matrix(zz), runif(n, 0.5, 2), stage1 = s1)
  cfe = county_features(2023L)[geoid == "36109"]
  tr = data.table(geoid = c("36109000100", "36109000200"), parent_geoid = "36109", year = 2023L, pop = c(1500, 4000), area_land = c(2, 40),
                  state = "36", urban_c = 1L, urban_u = 0L, urban = 1L)[, `:=`(density_la = pop / area_land, density_pw = pop / area_land)]
  sup = data.table(year = 2023L, sourcetype = c(21L, 31L), fueltype = 1L, regclass = 20L, roadtype = 3L)
  a = predict_areas(p3, tr, 2023L, sup = sup, county_feats = cfe)
  expect_equal(nrow(a), 4); expect_false(anyNA(a$z))
  expect_equal(a[, uniqueN(z), by = sourcetype]$V1, c(1L, 1L))
  r = a[, .(rate = pred[geoid == "36109000100"] / pop[1], rate2 = pred[geoid == "36109000200"] / pop[2]), by = sourcetype]   # per person, tract 1 vs 2
  f = a[, .(f = predict_rate(s1$fit, .SD, s1$feats)), by = .(geoid, sourcetype)]
  fr = f[geoid == "36109000100", f] / f[geoid == "36109000200", f]
  expect_equal(r$rate / r$rate2, fr[order(f[geoid == "36109000100", sourcetype])] , tolerance = 1e-8)
})

check("B0 join: swapped fuel/class rows are put back, so a template covering the grid scores 100%", {
  tmpl = CJ(sourcetype = 21L, fueltype = c(1L, 2L), regclass = 20L, roadtype = 2:5)   # toy served template
  ok = cbind(tmpl, geoid = "99001", year = 2030L, vehicles = 10, vmt = 100)
  sw = copy(ok)[, `:=`(geoid = "99003", fueltype = 20L, regclass = fueltype)]       # one county-year stored swapped
  corp = rbind(ok, sw)
  g = build_grid(corp, year_support(corp), "vmt")[, value := vmt]
  expect_equal(nrow(g), 2 * 2 * nrow(tmpl))                      # the swap doubles the grid (the 38% bug)
  u = unswap_fuel_regclass(g)
  hit = merge(u, tmpl, by = c("sourcetype", "fueltype", "regclass", "roadtype"))
  expect_equal(nrow(hit), nrow(u)); expect_equal(nrow(u), 2 * nrow(tmpl))   # 100% covered, one row per key
  expect_equal(sum(u$value), sum(g$value)); expect_true(all(u$value == 100))
})

check("corpus rule unswap_where_fueltype_gt_9 leaves no fueltype > 9 (toy, the SQL 01_corpus.R uses)", {
  e = new.env(); sys.source(file.path(real_root, "01_corpus.R"), envir = e)   # main block is guarded; nothing runs
  con = DBI::dbConnect(duckdb::duckdb()); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
  DBI::dbWriteTable(con, "toy", data.frame(fueltype = c(1L, 20L, 47L, 9L), regclass = c(10L, 2L, 5L, 49L), vmt = c(1, 2, 3, 4)))
  u = e$unswap_sql()
  r = DBI::dbGetQuery(con, sprintf("SELECT %s AS fueltype, %s AS regclass, vmt FROM toy ORDER BY vmt", u[1], u[2]))
  expect_equal(sum(r$fueltype > 9), 0)
  expect_equal(r$fueltype, c(1L, 2L, 5L, 9L)); expect_equal(r$regclass, c(10L, 20L, 47L, 49L))
  expect_true(grepl("fueltype > 9 AND regclass <= 9", e$county_sql("x.parquet", "00001", 2020L), fixed = TRUE))
})

# Fixed subset for the end-to-end test: the first 8 counties of the finalized corpus, copied out of
# data/activity_corpus.parquet (read-only) into the temp folder as <geoid>.parquet.
corp_dir = file.path(tmp_root, "corpus_fixed")
have_corpus = file.exists(file.path(real_root, "data", "activity_corpus.parquet"))
if (have_corpus && requireNamespace("lightgbm", quietly = TRUE) && requireNamespace("duckdb", quietly = TRUE)) {
  dir.create(corp_dir)
  local({
    con = DBI::dbConnect(duckdb::duckdb()); on.exit(DBI::dbDisconnect(con, shutdown = TRUE))
    DBI::dbExecute(con, "SET threads = 2")
    src = normalizePath(file.path(real_root, "data", "activity_corpus.parquet"), winslash = "/")
    gs = DBI::dbGetQuery(con, sprintf("SELECT DISTINCT geoid FROM read_parquet('%s') ORDER BY geoid LIMIT 8", src))$geoid
    for (g in gs) DBI::dbExecute(con, sprintf("COPY (SELECT * FROM read_parquet('%s') WHERE geoid = '%s') TO '%s' (FORMAT parquet)",
      src, g, file.path(normalizePath(corp_dir, winslash = "/"), paste0(g, ".parquet"))))
  })
  cfiles = Sys.glob(file.path(corp_dir, "*.parquet"))
  check("tiny end-to-end 05_train on 8 real counties appends to a TEMP board; rebuild passes", {
    Sys.setenv(MOVESAI_REPO_ROOT = normalizePath(file.path(real_root, ".."), winslash = "/"))
    b = yaml::read_yaml(file.path(tmp_root, "config", "base.yml"))
    b$model$max_trees = 30; b$model$early_stopping_rounds = 5; b$machine$threads = 2
    yaml::write_yaml(b, file.path(tmp_root, "config", "base.yml"))
    sub_dir = file.path(tmp_root, "corpus_sub"); dir.create(sub_dir)
    file.copy(sort(cfiles), sub_dir)
    tcfg = read_config()
    files = corpus_files(tcfg, sub_dir)
    cy = read_corpus(files, tcfg, cols = "DISTINCT geoid, year")
    ex = exclusion_table(cy, NULL, county_features(sort(unique(cy$year))))
    cn = ex[excluded == FALSE, .(pop_median = median(pop)), by = geoid][, state := substr(geoid, 1, 2)]
    sp = make_county_splits(cn, tcfg)
    sp[, inner_yearout := geoid %in% head(geoid, 2)]   # 8 counties are too few for the 20% draw
    sdir = file.path(tmp_root, "splits"); dir.create(sdir)
    fwrite(sp, file.path(sdir, "splits.csv")); fwrite(ex[, .(geoid, year, excluded, reason)], file.path(sdir, "excluded.csv"))
    writeLines(paste(BOARD_COLS, collapse = ","), board_file()); unlink(file.path(tmp_root, "runs"), recursive = TRUE)
    n0 = 0
    for (tg in c("vmt", "vehicles")) {
      id = run_candidate(list(candidate = "C1", sample = "full", split = "yearout", fold = 0L, target = tg,
                              threads = 2L, corpus_dir = sub_dir, splits_dir = sdir, command = "test"))
      met = jsonlite::read_json(file.path(tmp_root, "runs", id, "metrics.json"))
      expect_true(isTRUE(met$response_scale_ok)); expect_true(met$K4$zero_pop_total == 0)
      for (f in c("config.json", "strata.csv", "county_totals.csv", "card.md")) expect_true(file.exists(file.path(tmp_root, "runs", id, f)))
      expect_true(any(grepl("structural check", readLines(file.path(tmp_root, "runs", id, "card.md")))))
      rc = jsonlite::read_json(file.path(tmp_root, "runs", id, "config.json"))
      expect_true(isTRUE(rc$run$test_support)); expect_equal(rc$run$threads, 2); expect_true(nzchar(rc$run$inputs_digest))
    }
    expect_equal(nrow(board_read()) - n0, 2)
    expect_true(suppressMessages(board_rebuild_check()))
    id = run_candidate(list(candidate = "B1", sample = "full", split = "yearout", fold = 0L, target = "vmt",
                            corpus_dir = sub_dir, splits_dir = sdir, command = "test"))
    expect_true(suppressMessages(board_rebuild_check()))
  })
  check("tiny end-to-end on the county5 split: all saved; C1 and P1 first, then P2 (fallback P1) and P3 (stage 1 C1) into the TEMP board", {
    sp = fread(file.path(sdir, "splits.csv"), colClasses = c(geoid = "character", state = "character"))
    sp[, inner_f1 := FALSE][fold != 1L, inner_f1 := geoid %in% head(geoid[fold != 1L], 3)]   # 8 counties are too few for the 20% draw
    fwrite(sp, file.path(sdir, "splits.csv"))
    ids = list()
    for (tg in c("vmt", "vehicles")) for (cd in c("C1", "P1", "P2", "P3")) {
      ids[[paste(cd, tg)]] = run_candidate(list(candidate = cd, sample = "full", split = "county5", fold = 1L, target = tg, threads = 2L,
                              corpus_dir = sub_dir, splits_dir = sdir, save_model = TRUE, command = "test"))
    }
    for (tg in c("vmt", "vehicles")) {
      rc = jsonlite::read_json(file.path(tmp_root, "runs", ids[[paste("P2", tg)]], "config.json"))
      expect_equal(rc$run$fallback_run_id, ids[[paste("P1", tg)]]); expect_equal(nchar(rc$run$fallback_model_sha256), 64)
      rc3 = jsonlite::read_json(file.path(tmp_root, "runs", ids[[paste("P3", tg)]], "config.json"))
      expect_equal(rc3$run$stage1_run_id, ids[[paste("C1", tg)]]); expect_equal(rc3$target_kind, "nei_correction")
      m2 = jsonlite::read_json(file.path(tmp_root, "runs", ids[[paste("P2", tg)]], "metrics.json"))
      expect_true(!is.null(m2$nei_status_test)); expect_true(isTRUE(m2$K4$zero_pop_total == 0))
      nfb = sum(vapply(m2$nei_status_test, function(x) x$fallback_rows, 0)); nno = sum(vapply(names(m2$nei_status_test), function(k) if (k == "ok") 0 else m2$nei_status_test[[k]]$n_rows, 0))
      expect_equal(nfb, nno)   # every test row without an NEI figure went to the fallback
      m3 = jsonlite::read_json(file.path(tmp_root, "runs", ids[[paste("P3", tg)]], "metrics.json"))
      expect_true(isTRUE(m3$K4$zero_pop_total == 0)); expect_true(isTRUE(m3$response_scale_ok))
    }
    expect_equal(load_run(ids[["P3 vmt"]])$stage1$run_id, ids[["C1 vmt"]])
    l2 = load_run(ids[["P2 vmt"]]); expect_equal(l2$fallback$run_id, ids[["P1 vmt"]]); expect_equal(l2$kind, "ratio_to_nei")
    gm = run_grid(modifyList(read_config("C1"), list(run = list(sample = "full", split = "county5", fold = 1L, target = "vmt"))), sub_dir, sdir)
    expect_true(all(is.finite(predict_total(l2, gm$g[gm$m$test]))))   # the shared predictor on design_grid rows, fallback included
    expect_true(suppressMessages(board_rebuild_check()))
  })
  if (identical(Sys.getenv("RUN_SLOW_TESTS"), "1")) {
    check("B0 served March models on the 8 toy counties: in-sample label, coverage counted, TEMP board", {
      for (tg in c("vmt", "vehicles")) {
        t1 = Sys.time()
        id = run_candidate(list(candidate = "B0", sample = "full", split = "yearout", fold = 0L, target = tg,
                                corpus_dir = sub_dir, splits_dir = sdir, command = "test"))
        met = jsonlite::read_json(file.path(tmp_root, "runs", id, "metrics.json"))
        cat(sprintf("  B0 %s: totals_ratio %.4f sel_metric %.4f scored %d of %d rows; not covered: %s; scoring %.0f s\n", tg,
                    met$scores$totals_ratio, met$sel_metric, met$coverage$by_reason$scored, met$coverage$n_grid_rows,
                    paste(names(met$coverage$by_reason)[-1], unlist(met$coverage$by_reason)[-1], collapse = ", "),
                    as.numeric(difftime(Sys.time(), t1, units = "secs"))))
        expect_gt(met$coverage$by_reason$scored, 0)
        expect_equal(met$coverage$n_grid_rows, sum(unlist(met$coverage$by_reason)))
        expect_true(grepl("in-sample", read_config("B0")$label))
        for (f in c("config.json", "strata.csv", "county_totals.csv", "card.md")) expect_true(file.exists(file.path(tmp_root, "runs", id, f)))
      }
      b = board_read(); expect_equal(sum(b$candidate == "B0"), 2)
      expect_true(all(is.na(b[candidate == "B0", trees_used])))
      expect_true(suppressMessages(board_rebuild_check()))
    })
  } else cat("SKIP - B0 served-model test (set RUN_SLOW_TESTS=1; loading the served models takes ~2 minutes)\n")
} else cat("SKIP - tiny end-to-end (needs data/activity_corpus.parquet, lightgbm, duckdb)\n")
options(old)
unlink(tmp_root, recursive = TRUE)

check("K1 pooled over folds: per-fold fails in size group 5, pooled passes", {
  g = read_config()
  f1 = data.table(geoid = c("01001", "01003"), pred = c(100, 80), true = c(100, 100), size_group = c(1L, 5L))
  f2 = data.table(geoid = c("02001", "02003"), pred = c(100, 120), true = c(100, 100), size_group = c(1L, 5L))
  expect_false(gate_K1(f1, g)$pass); expect_false(gate_K1(f2, g)$pass)
  p = gate_K1_pooled(list(f1, f2), g)
  expect_true(p$pass)
  expect_equal(p$table[size_group == 5L, ratio], 1)
  expect_equal(p$table[size_group == 5L, n_counties], 2L)
})

check("K5 listing: strata over n_floor and >15% worse than B0 are listed, small strata are not", {
  g = read_config()
  b0 = data.table(sourcetype = c(11L, 21L, 31L), n = c(20000L, 20000L, 50L), RMSE = c(10, 10, 10), level = "sourcetype")
  cd = data.table(sourcetype = c(11L, 21L, 31L), n = c(20000L, 20000L, 50L), RMSE = c(12, 11, 30), level = "sourcetype")
  w = k5_compare(cd, b0, g)
  expect_equal(nrow(w), 1L); expect_equal(w$sourcetype, "11")
  expect_equal(nrow(k5_compare(b0, b0, g)), 0L)
})

check("no absolute paths in 02_activity", {
  pat = paste0("C", ":/|/", "Users/")
  files = list.files(real_root, recursive = TRUE, full.names = TRUE, all.files = TRUE)
  files = files[!grepl("/(data|scratch)/", files)]
  hits = files[vapply(files, function(f) any(grepl(pat, readLines(f, warn = FALSE), fixed = FALSE)), logical(1))]
  expect_equal(length(hits), 0, info = paste(hits, collapse = ", "))
})

check("dependency check: another corpus or split stops; N0 yardstick scales with population", {
  b = data.table(run_id = "r1", corpus_sha = "c", split_fp = "s")
  expect_true(check_dependency("r1", "c", "s", b)); expect_true(check_dependency(NULL, "c", "s", b))
  expect_error(check_dependency("r1", "c2", "s", b), "another corpus"); expect_error(check_dependency("r1", "c", "s2", b), "another corpus")
  ct = data.table(geoid = "36109", year = c(2020L, 2021L), pop = c(100000, 110000), pred = 1, true = 1)
  y = nei_yardstick(ct, "vmt"); expect_equal(y$pred[2] / y$pred[1], 1.1)
})

check("class grain (road_split: default): grid sums road types; default split keeps totals; no roadtype feature", {
  corp = data.frame(geoid = "a", year = 2020, sourcetype = 21, fueltype = 1, regclass = 30,
                    roadtype = c(1, 2, 3), vmt = c(999, 10, 5), vehicles = 4)
  g = build_grid(corp, year_support(corp), "vmt", road = FALSE)
  expect_equal(nrow(g), 1); expect_false("roadtype" %in% names(g)); expect_equal(g$vmt, 15)
  r = default_road_split(); expect_equal(r[, sum(share), by = sourcetype]$V1, rep(1, uniqueN(r$sourcetype)), tolerance = 1e-12)
  x = split_roads(data.table(sourcetype = c(21L, 52L), pred = c(100, 7)))
  expect_equal(nrow(x), 8); expect_equal(sum(x$pred), 107, tolerance = 1e-9)
  cfg = modifyList(read_config("C1n"), list(run = list(target = "vmt"))); expect_false("roadtype" %in% feature_names(cfg))
  expect_true("roadtype" %in% feature_names(modifyList(read_config("C1"), list(run = list(target = "vmt")))))
  d = add_nei(data.table(geoid = "36109", year = 2023L, sourcetype = 21L, fueltype = 1L, regclass = 20L), "vmt")
  expect_equal(d$nei_rate, nei_rate("vmt", road = FALSE)[geoid == "36109" & sourcetype == 21L & fueltype == 1L, nei_rate])
})

check("fit_areas_to_county: sums equal the county to 1e-9; county unchanged; pop 0 gives 0; all-zero cells fall back to population", {
  t = data.table(geoid = c("t1", "t2", "t3", "t4", "t5"), parent_geoid = c("A", "A", "A", "B", "B"), year = 2023L, pop = c(100, 300, 0, 50, 150),
                 sourcetype = 21L, fueltype = 1L, regclass = 20L, pred = c(10, 50, 0, 0, 0))
  q = data.table(parent_geoid = c("A", "B"), sourcetype = 21L, fueltype = 1L, regclass = 20L, cty = c(120, 40)); q0 = copy(q)
  cell = c("sourcetype", "fueltype", "regclass"); x = fit_areas_to_county(t, q, cell)
  s = x[, .(s = sum(fit)), by = parent_geoid]; expect_equal(s$s, c(120, 40), tolerance = 1e-9); expect_identical(q, q0)
  expect_equal(x[geoid == "t3", fit], 0); expect_equal(x[geoid == "t1", fit], 20); expect_true(all(x[parent_geoid == "B", fallback]))
  expect_equal(x[geoid == "t5", fit], 30)
})

check("K3 floor from the training table: margin x lowest county value with pop >= min_pop; small counties ignored; real floor below Kings County NY", {
  x = data.table(geoid = c("a", "b", "c", "d"), year = 2020L, ldv = c(60, 1820, 5000, 9e5), pop = c(1000, 1e4, 1e4, 1e6))
  f = k3_floor_from(x, min_pop = 1e4, margin = 0.9)
  expect_equal(f$min_value, 0.182); expect_equal(f$low, 0.9 * 0.182); expect_equal(f$min_geoid, "b"); expect_equal(f$n, 3L)
  expect_error(k3_floor_from(x, min_pop = 1e7, margin = 0.9))
  cfg = read_config(); expect_true(!is.null(cfg$gates$K3_plausible$low_rule))
  if (file.exists(act_path(cfg$paths$data_dir, "activity_corpus.parquet"))) { r = k3_floor(cfg); expect_true(r$low < 0.182 && r$low > 0); expect_true(r$min_value >= r$low) }
})

check("finalist_folds, year_block, truncate_run", {
  expect_equal(finalist_folds(list(vmt = list(new = "x1")), "vmt"), c(`1` = "x1"))
  expect_equal(finalist_folds(list(folds = list(vmt = list(`2` = "b", `1` = "a"))), "vmt"), c(`1` = "a", `2` = "b"))
  expect_equal(year_block(c(2011, 2012, 2020, 2021, 2050)), c("nei_years", "other_past", "nei_years", "2021+", "2021+"))
  r = list(run_id = "r", fit = list(trees_used = 141L), stage1 = list(fit = list(trees_used = 241L)))
  t = truncate_run(r, 100); expect_equal(t$fit$trees_used, 100L); expect_equal(t$stage1$fit$trees_used, 100L)
  t = truncate_run(r, 200); expect_equal(t$fit$trees_used, 141L); expect_equal(t$stage1$fit$trees_used, 200L)
  expect_error(truncate_run(r, 300))
})

n_fail = sum(!unlist(results))
cat(sprintf("%d passed, %d failed\n", sum(unlist(results)), n_fail))
if (n_fail > 0) stop("tests failed")
