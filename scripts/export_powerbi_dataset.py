"""
Exports the audience and monetization marts as a Power BI star schema.

Why a script and not a direct connection
----------------------------------------
Power BI can query DuckDB or BigQuery directly, but a report that depends on a
live warehouse connection cannot be reviewed by anyone who does not have
credentials to that warehouse. Exporting a small, explicit star schema means the
.pbix opens and refreshes on any machine, which is what makes the model
reviewable rather than merely demonstrable.

Why it runs in CI
-----------------
The same reason export_tableau_extracts.py does: a renamed mart column breaks the
report, and the right place for that to surface is the build, not the dashboard.
This script asserts the columns it needs exist and fails loudly when they do not.

Output: powerbi/data/*.csv, one file per table, plus a manifest with row counts.
"""

import argparse
import json
import os

import duckdb

OUT_DIR = os.path.join("powerbi", "data")

# table -> (schema, relation, required columns)
# The required-column lists are the contract between the warehouse and the report.
EXPORTS = {
    "dim_audience_segments": (
        "main_audience",
        "dim_audience_segments",
        ["segment_key", "segment_name", "segment_family", "segment_definition"],
    ),
    "fct_segment_delivery": (
        "main_audience",
        "mart_segment_delivery_performance",
        [
            "activity_date", "campaign_id", "campaign_name", "advertiser_id", "vertical",
            "objective", "segment_key", "impressions", "reached_devices", "clicks",
            "revenue_usd", "attributed_conversions", "conversion_value_usd",
            "ctr_pct", "ecpm_usd", "return_on_ad_spend",
        ],
    ),
    "fct_audience_reach": (
        "main_audience",
        "mart_audience_reach_daily",
        [
            "activity_date", "segment_key", "addressable_devices", "reached_devices",
            "impressions", "revenue_usd", "reach_pct", "avg_frequency", "ecpm_usd",
        ],
    ),
    "fct_device_monetization": (
        "main_audience",
        "mart_device_monetization_daily",
        [
            "activity_date", "form_factor", "tier", "fleet_devices", "consented_devices",
            "monetized_devices", "impressions", "clicks", "revenue_usd", "ecpm_usd",
            "revenue_per_device_usd", "consent_rate_pct",
        ],
    ),
}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--database", default="gaming.duckdb")
    ap.add_argument("--target", default="duckdb", choices=["duckdb"],
                    help="BigQuery export is a bq extract job, not this script. See powerbi/README.md.")
    args = ap.parse_args()

    if not os.path.exists(args.database):
        raise SystemExit(f"{args.database} not found. Run `dbt build --profiles-dir .` first.")

    os.makedirs(OUT_DIR, exist_ok=True)
    con = duckdb.connect(args.database, read_only=True)

    manifest = {"tables": {}}
    problems = []

    for name, (schema, relation, required) in EXPORTS.items():
        fq = f"{schema}.{relation}"
        try:
            present = [d[0] for d in con.execute(f"select * from {fq} limit 0").description]
        except Exception as exc:
            problems.append(f"{name}: cannot read {fq} ({exc})")
            continue

        missing = [c for c in required if c not in present]
        if missing:
            problems.append(f"{name}: {fq} is missing {missing}")
            continue

        cols = ", ".join(required)
        path = os.path.join(OUT_DIR, f"{name}.csv")
        con.execute(f"copy (select {cols} from {fq}) to '{path}' (header, delimiter ',')")
        rows = con.execute(f"select count(*) from {fq}").fetchone()[0]
        manifest["tables"][name] = {"source": fq, "rows": rows, "columns": required}
        print(f"  {name:<26} {rows:>9,} rows -> {path}")

    # A date dimension, because Power BI time intelligence needs a real one and
    # deriving it from each fact table produces three disagreeing calendars.
    date_path = os.path.join(OUT_DIR, "dim_date.csv")
    con.execute(
        f"""
        copy (
            with d as (
                select distinct activity_date from {EXPORTS['fct_audience_reach'][0]}.{EXPORTS['fct_audience_reach'][1]}
                union
                select distinct activity_date from {EXPORTS['fct_segment_delivery'][0]}.{EXPORTS['fct_segment_delivery'][1]}
                union
                select distinct activity_date from {EXPORTS['fct_device_monetization'][0]}.{EXPORTS['fct_device_monetization'][1]}
            )
            select
                activity_date,
                extract(year  from activity_date) as year,
                extract(month from activity_date) as month,
                extract(day   from activity_date) as day,
                extract(dow   from activity_date) as day_of_week,
                date_trunc('week',  activity_date) as week_start,
                date_trunc('month', activity_date) as month_start
            from d order by activity_date
        ) to '{date_path}' (header, delimiter ',')
        """
    )
    date_rows = con.execute(
        f"select count(distinct activity_date) from {EXPORTS['fct_audience_reach'][0]}.{EXPORTS['fct_audience_reach'][1]}"
    ).fetchone()[0]
    manifest["tables"]["dim_date"] = {"source": "derived", "rows": date_rows}
    print(f"  {'dim_date':<26} {date_rows:>9,} rows -> {date_path}")

    with open(os.path.join("powerbi", "export_manifest.json"), "w") as fh:
        json.dump(manifest, fh, indent=2)

    if problems:
        print("\nPower BI export contract broken:")
        for p in problems:
            print("  -", p)
        raise SystemExit(1)

    print(f"\n  {len(manifest['tables'])} tables -> {OUT_DIR}")


if __name__ == "__main__":
    main()
