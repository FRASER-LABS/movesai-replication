# Known differences

Where a rerun, or the published files, can differ from what the paper reports. Each item says what differs,
why, and what to expect.

1. **Emissions: the second-part tree count can change on other hardware.** For the pollutants that have a
   second model part (Part B), the number of trees kept is chosen by a timing gate (G5: predicting 100,000 rows
   may take at most twice as long as Part A). Timing depends on the machine, and a wall-clock deadline can
   stop a fit early. A refit on other hardware may therefore pick a different count. Fits on the same thread
   count are otherwise deterministic: to be confirmed by the one-pollutant refit check. The published models
   are the ones from the production run of 2026-10-05; scoring them (level 2) does not depend on this.
   See `01_emissions/README.md`.

2. **Activity: the served model is the fold-1 fit of "capped Strategy 1 variant B".** The refit of the same
   three candidates on all counties ran out of memory on the build machine, so the model MOVESAI serves was
   trained on the counties of fold 1 only. Its run folders are in the Zenodo record. The all-county refit
   code is in `02_activity/05_final.R` but its output is not part of any number in the paper.

3. **Twelve paper steps called the MOVESAI service on 2026-12-15 and ship as records.** Their scripts are in
   `03_paper/scripts/` with a header saying so; their outputs are frozen in `03_paper/data/`. `run_paper.sh`
   never runs them and no test does, because the replication package never calls a live service. You can
   read exactly how each number was made; you cannot regenerate those inputs offline.

4. **Three figures are screenshots of the live app.** They show the MOVESAI web application as it looked on
   the day of capture and cannot be regenerated from this repository.

5. **The paper's training-row count differs by one from the corpus.** The paper's training-row macro reads
   29,918,082. That is the line count of the original CSV, which includes its header line. The corpus
   `data1_v3.parquet` has 29,918,081 rows, and that is the number every script in this repository uses.
