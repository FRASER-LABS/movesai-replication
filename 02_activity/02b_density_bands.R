# 02b_density_bands.R -- county density-band table (plan docs/PLAN_TRACT_ADD_UP_STRATEGIES_2026-12-14.md, task 1).
# For every county: the people living in each of 4 NATIONAL tract-density bands, and the population-weighted mean tract
# density inside each band. Bands are cut at the national population-weighted quartiles of tract density (2023 ACS tracts,
# pop > 0 and land area > 0), so each band holds a quarter of all US tract residents.
# Other years: band shares are fixed at 2023; band people = share x county population(year); band density =
# 2023 band density x pop(year) / pop(2023) -- the same scaling county_features() applies to density_pw.
# Identity: sum over bands of share x band density = the county's density_pw (2023) exactly.
# Run: Rscript 02_activity/runme.R 02b_density_bands
# Inputs: activity/tract_prototype/out/tracts_2023.csv (read_tracts()), projections2.rds (read_refs(), read only).
# Output: data/county_density_bands.csv (gitignored; regenerable). Lines starting with "#" hold the cut points; read with
#         read_density_bands() in R/functions.R. One row per county x band (bands with no residents are kept, share 0).
cfg = read_config()
tr = read_tracts()[!is.na(pop) & !is.na(area_km2) & pop > 0 & area_km2 > 0]
tr[, d := pop / area_km2]
wq = function(x, w, p) { o = order(x); x = x[o]; cw = cumsum(w[o]) / sum(w); sapply(p, function(pp) x[which(cw >= pp)[1]]) }
cuts = wq(tr$d, tr$pop, c(0.25, 0.5, 0.75))
tr[, band := findInterval(d, cuts, left.open = TRUE) + 1L]   # band 1: d <= cut1; band 4: d > cut3
bands = CJ(geoid = sort(unique(tr$parent_geoid)), band = 1:4)
b = tr[, .(pop_acs = sum(pop), dens_ref = sum(pop * d) / sum(pop), dens_geo = exp(sum(pop * log(d)) / sum(pop)), n_tracts = .N), by = .(geoid = parent_geoid, band)]
b = merge(bands, b, by = c("geoid", "band"), all.x = TRUE)
# Connecticut 2020 counties (09001-09015). The 2023 tracts carry the 2022 planning-region codes (09110-09190); the live
# features use the 2020 counties before 2022 (app/scripts/functions.R activity_county_boundary_ref_year), and the grid
# serves both. Each CT tract is re-keyed to its 2020 county through data/reference/2022tractcrosswalk.csv (1:1; only the
# 5-digit county prefix changed; the old counties split over planning regions, so this is done per tract). Same tracts,
# same band of each tract and same national cut points (cuts above use each tract once): rows ADDED for 09001-09015, the
# planning-region rows are unchanged.
xw = fread(file.path(repo_root(), "data", "reference", "2022tractcrosswalk.csv"), colClasses = "character", encoding = "UTF-8")
setnames(xw, 1, "tract_fips_2020")
xw = unique(xw[, .(tract_geoid = Tract_fips_2022, tract_2020 = tract_fips_2020, county_2020 = county_fips_2020)])
if (anyDuplicated(xw$tract_geoid)) stop("2022tractcrosswalk.csv: a 2022 tract maps to more than one 2020 tract")
if (any(substr(xw$tract_geoid, 6, 11) != substr(xw$tract_2020, 6, 11) | substr(xw$tract_2020, 1, 5) != xw$county_2020))
  stop("2022tractcrosswalk.csv: expected only the 5-digit county prefix to change")
ct = merge(tr[substr(parent_geoid, 1, 2) == "09"], xw, by = "tract_geoid", all.x = TRUE)
if (!nrow(ct) || anyNA(ct$county_2020)) stop("CT tracts with no 2020 county in 2022tractcrosswalk.csv: ", paste(head(ct[is.na(county_2020), tract_geoid]), collapse = " "))
ct_b = ct[, .(pop_acs = sum(pop), dens_ref = sum(pop * d) / sum(pop), dens_geo = exp(sum(pop * log(d)) / sum(pop)), n_tracts = .N), by = .(geoid = county_2020, band)]
ct_b = merge(CJ(geoid = sort(unique(ct$county_2020)), band = 1:4), ct_b, by = c("geoid", "band"), all.x = TRUE)
if (any(ct_b$geoid %in% b$geoid)) stop("CT 2020 county codes already in the band table")
b = rbind(b, ct_b)
b[is.na(pop_acs), `:=`(pop_acs = 0, n_tracts = 0L)]
b[, share := pop_acs / sum(pop_acs), by = geoid]
pop23 = as.data.table(read_refs()$pop)[as.integer(year) == 2023L, .(geoid = as.character(geoid), pop_ref = as.double(pop))]
b = merge(b, pop23, by = "geoid", all.x = TRUE)
b[, pop_2023 := share * pop_ref]
setorder(b, geoid, band)
# checks
pw = density_pw_from_tracts(read_tracts())
ct_t = merge(read_tracts()[substr(parent_geoid, 1, 2) == "09"], xw, by = "tract_geoid")[, parent_geoid := county_2020]
pw = rbind(pw, density_pw_from_tracts(ct_t))
chk =merge(b[share > 0, .(dpw_bands = sum(share * dens_ref)), by = geoid], pw[, .(geoid = parent_geoid, density_pw_ref)], by = "geoid")
stopifnot(max(abs(chk$dpw_bands / chk$density_pw_ref - 1)) < 1e-9)
acs_vs_proj = b[, .(acs = sum(pop_acs), proj = pop_ref[1]), by = geoid][!is.na(proj)][, r := acs / proj]
nat = tr[, .(pop = sum(pop), tracts = .N), by = band][order(band)][, share := pop / sum(pop)]
f = act_path(cfg$paths$data_dir, "county_density_bands.csv")
hdr = c(sprintf("# county_density_bands: 4 national tract-density bands, population-weighted quartiles of 2023 ACS tract density (people per km2), %d tracts, %s people",
                nrow(tr), format(sum(tr$pop), big.mark = ",")),
        sprintf("# cut points (people per km2): band 1 <= %.4f < band 2 <= %.4f < band 3 <= %.4f < band 4", cuts[1], cuts[2], cuts[3]),
        sprintf("# band shares of national tract residents: %s", paste(sprintf("%.4f", nat$share), collapse = ", ")),
        "# columns: geoid, band, pop_acs (ACS 2023 tract residents in the band), dens_ref (population-weighted mean tract density in the band, 2023),",
        "#   dens_geo (population-weighted GEOMETRIC mean tract density in the band, 2023; S1 candidates with band_density: geometric),",
        "#   n_tracts, share (pop_acs / county ACS total), pop_ref (projected county population 2023, projections2), pop_2023 (share x pop_ref)",
        "# other years: people = share x pop(year); density = dens_ref x pop(year) / pop_ref (as density_pw); built by 02b_density_bands.R",
        sprintf("# Connecticut 2020 counties 09001-09015: the same %d CT tracts re-keyed by data/reference/2022tractcrosswalk.csv (rows added; planning regions kept)", nrow(ct)))
writeLines(hdr, f)
fwrite(b[, .(geoid, band, pop_acs, dens_ref = signif(dens_ref, 10), dens_geo = signif(dens_geo, 10), n_tracts, share = signif(share, 12), pop_ref, pop_2023 = signif(pop_2023, 12))], f, append = TRUE, col.names = TRUE)
cat(hdr, sep = "\n")
cat("counties:", uniqueN(b$geoid), "; with projected 2023 population:", nrow(acs_vs_proj), "\n")
cat("band people (share x projected pop) sum to county population: exact by construction; ACS tract sum / projected 2023 pop: p01",
    round(quantile(acs_vs_proj$r, .01), 4), "median", round(median(acs_vs_proj$r), 4), "p99", round(quantile(acs_vs_proj$r, .99), 4),
    "; counties outside 0.99-1.01:", acs_vs_proj[abs(r - 1) > 0.01, .N], "\n")
cat("counties with residents in 1/2/3/4 bands:", paste(tabulate(b[share > 0, .N, by = geoid]$N, 4), collapse = "/"), "\n")
print(nat)
