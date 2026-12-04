"""Export the dashboard's source tables to flat CSV for Tableau.

Why a CSV export rather than a live connection
----------------------------------------------
Tableau Public -- the free tier anyone can open a published workbook on -- cannot
hold a live warehouse connection. It publishes an extract. So the honest
architecture for a portfolio dashboard is: dbt owns the modelling, this script
owns the hand-off, and Tableau owns only the presentation. Nothing is aggregated
or filtered here that is not already aggregated in a mart, which is the point --
if a number on the dashboard is wrong, it is wrong in a model with a test on it,
not in a calculated field somebody wrote in a workbook and forgot.

Each export is a `select *` from a mart, with one deliberate exception noted in
EXPORTS below. Adding business logic to this file would be the beginning of a
second, untested semantic layer living in the BI tool, which is the failure mode
this whole project exists to argue against.

Usage:
    python scripts/export_tableau_extracts.py --target duckdb
    python scripts/export_tableau_extracts.py --target bigquery --project my-project
"""

from __future__ import annotations

import argparse
import os
import sys

OUT_DIR = os.path.join("tableau", "extracts")

# (filename, relation, note)
EXPORTS = [
    (
        "game_audience_reach.csv",
        "mart_ads_game_audience_reach",
        "Primary dashboard source: delivery and quest outcomes by game, country, day.",
    ),
    (
        "game_engagement_vs_market.csv",
        "mart_game_engagement_vs_market",
        "Internal engagement beside the provider estimate, including coverage gaps.",
    ),
    (
        "game_intel_match_coverage.csv",
        "mart_game_intel_match_coverage",
        "Entity-resolution coverage by side and method. Drives the trust panel.",
    ),
    (
        "game_intel_feed_quality.csv",
        "mart_game_intel_feed_quality",
        "Per-day feed reportability. Drives the caveat banner on the dashboard.",
    ),
]


def resolve_schema(target: str) -> str:
    """The marts land in a schema named by dbt_project.yml."""
    return "marts_game_intel" if target == "duckdb" else "game_intel"


def export_duckdb(db_path: str) -> int:
    try:
        import duckdb
    except ImportError:
        sys.exit(
            "duckdb is not installed in this environment.\n"
            "  pip install duckdb\n"
            "or run with --target bigquery."
        )
    if not os.path.exists(db_path):
        sys.exit(
            f"{db_path} not found. Run `dbt build --profiles-dir .` first -- this script "
            "exports what dbt built, it does not build anything itself."
        )
    con = duckdb.connect(db_path, read_only=True)
    written = 0
    for filename, relation, _note in EXPORTS:
        target_path = os.path.join(OUT_DIR, filename)
        # Resolve the relation by name across schemas rather than hard-coding one,
        # so a changed +schema in dbt_project.yml does not silently break the export.
        match = con.execute(
            "select table_schema from information_schema.tables where table_name = ?",
            [relation],
        ).fetchall()
        if not match:
            sys.exit(
                f"{relation} not found in {db_path}. "
                "Run `dbt build --profiles-dir .` and try again."
            )
        schema = match[0][0]
        con.execute(
            f"copy (select * from \"{schema}\".\"{relation}\") "
            f"to '{target_path}' (header, delimiter ',')"
        )
        rows = con.execute(f'select count(*) from "{schema}"."{relation}"').fetchone()[0]
        print(f"  {filename:<34} {rows:>9,} rows   <- {schema}.{relation}")
        written += 1
    con.close()
    return written


def export_bigquery(project: str, dataset: str) -> int:
    try:
        from google.cloud import bigquery
    except ImportError:
        sys.exit(
            "google-cloud-bigquery is not installed in this environment.\n"
            "  pip install google-cloud-bigquery\n"
            "or run with --target duckdb."
        )
    client = bigquery.Client(project=project)
    written = 0
    for filename, relation, _note in EXPORTS:
        target_path = os.path.join(OUT_DIR, filename)
        frame = client.query(
            f"select * from `{project}.{dataset}.{relation}`"
        ).to_dataframe()
        frame.to_csv(target_path, index=False)
        print(f"  {filename:<34} {len(frame):>9,} rows   <- {dataset}.{relation}")
        written += 1
    return written


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--target", choices=["duckdb", "bigquery"], default="duckdb")
    ap.add_argument("--db", default="gaming.duckdb",
                    help="DuckDB file written by dbt (see profiles.yml)")
    ap.add_argument("--project", help="GCP project, required for --target bigquery")
    ap.add_argument("--dataset", help="BigQuery dataset holding the game_intel marts")
    args = ap.parse_args()

    os.makedirs(OUT_DIR, exist_ok=True)
    print()
    if args.target == "duckdb":
        written = export_duckdb(args.db)
    else:
        if not args.project:
            sys.exit("--project is required with --target bigquery")
        written = export_bigquery(args.project, args.dataset or resolve_schema("bigquery"))

    print(f"\n  {written} extract(s) -> {OUT_DIR}/")
    print("  Next: open tableau/dashboard_spec.md and build the four sheets on"
          " game_audience_reach.csv.")


if __name__ == "__main__":
    main()
