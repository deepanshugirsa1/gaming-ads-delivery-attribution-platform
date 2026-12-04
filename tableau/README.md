# Tableau layer

The modelling lives in dbt. This folder holds only the hand-off to Tableau and
the spec for the workbook built on it.

## Why the split is this way

Tableau Public cannot hold a live warehouse connection — it publishes an
extract. So the architecture is deliberate rather than a compromise:

- **dbt owns every number.** Grain, attribution windows, revision dedupe,
  null-versus-zero rules and the reportability thresholds are all in models with
  tests on them.
- **This folder owns the hand-off.** `scripts/export_tableau_extracts.py` runs
  `select *` against four marts and writes four CSVs. No aggregation, no
  filtering, no business logic.
- **Tableau owns presentation only.** Sheets, axes, colour, the caveat banner.

The rule that keeps this honest: **if a figure on the dashboard cannot be traced
to a column in a tested model, it does not belong on the dashboard.** The moment
calculated fields start carrying business logic, the workbook becomes a second
semantic layer that nobody can test, and the two layers start disagreeing. That
disagreement is the thing this project is arguing against everywhere else, and
it would be strange to reintroduce it in the last mile.

## Build it

```bash
# 1. Generate the market feed (idempotent; a fixed seed gives identical output).
python generate_game_intel.py --seed 42

# 2. Build and test everything, DuckDB, no cloud cost.
dbt deps
dbt build --profiles-dir .

# 3. Export the four extracts.
python scripts/export_tableau_extracts.py --target duckdb
```

Against BigQuery instead:

```bash
export BIGQUERY_PROJECT=your-project-id
bash scripts/load_bigquery.sh            # loads data/ads and data/game_intel
dbt build --profiles-dir . --target bigquery
python scripts/export_tableau_extracts.py --target bigquery --project "$BIGQUERY_PROJECT"
```

Then open Tableau Public Desktop, connect to
`tableau/extracts/game_audience_reach.csv`, and build the four sheets exactly as
`dashboard_spec.md` describes. Add the other three CSVs as separate data sources
for sheet 4 and the banner.

## Extracts

| File | Source mart | Drives |
|---|---|---|
| `game_audience_reach.csv` | `mart_ads_game_audience_reach` | sheets 1–3 |
| `game_engagement_vs_market.csv` | `mart_game_engagement_vs_market` | sheet 3 reference bands |
| `game_intel_match_coverage.csv` | `mart_game_intel_match_coverage` | sheet 4 |
| `game_intel_feed_quality.csv` | `mart_game_intel_feed_quality` | caveat banner |

`extracts/` is generated output. It is not committed except for `.gitkeep`;
regenerate it with step 3 above.

## The two things to read before trusting a number here

1. **The reach table fans out.** An impression is attributed to every game its
   viewer played that day, so impressions summed across games exceed total
   impressions. Correct for "reach by game", wrong for "impressions served".
   `tests/assert_game_reach_fans_out_not_up.sql` asserts the direction of that
   inequality so it stays a known property rather than becoming a bug.
2. **A missing market estimate is null, never zero.** The provider does not
   publish every game-country-day, and it withholds revenue on modelled rows.
   Zero would read as "no audience" and "no revenue"; null reads as "not
   measured". `coverage_status` and `revenue_rows_published` are how a consumer
   tells the difference, and sheet 3's reference band is how the dashboard does.
