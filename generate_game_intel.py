"""Generate a third-party game market-intelligence feed (SensorTower-shaped).

Why this feed exists
--------------------
Every number in the ads half of this project is first-party: our auctions, our
impressions, our conversions. A gaming data layer that only knows what happened
on our own surface cannot answer the question an ads or partnerships team
actually asks -- "is this game growing, and is our delivery keeping up with it?"
That answer needs an outside estimate of the game's market, and outside
estimates behave differently from our own events in four ways that each create
real engineering work:

  1. **They get restated.** A provider publishes an estimate for a day, then
     revises it as more panel data arrives. The same (snapshot_date, game,
     country, platform) therefore appears more than once with an increasing
     revision number. Picking the latest revision is the whole grain problem,
     and a pipeline that forgets it silently double-counts every restated day.

  2. **They are partly modelled.** Some values are observed, some are the
     provider's model output, and for modelled rows the provider withholds
     revenue entirely. A null there means "not published", not zero, and
     coalescing it to zero understates every revenue roll-up.

  3. **They do not use our identifiers.** The provider knows
     "Counter-Strike 2"; we know ``cs2``. Resolving the two needs a reviewable
     crosswalk, not a fuzzy match buried in SQL, and it needs to keep the rows
     it could not resolve rather than dropping them.

  4. **Their coverage is not our coverage.** The provider tracks games nobody on
     our platform plays, and misses game-country-days where we have plenty of
     activity. Both directions have to survive the join.

Planted defects, so the tests and quality marts have something to find:
revision chains, withheld revenue on modelled rows, a small share of
``category_rank = 0`` (the provider's own null sentinel), and missing
game-country-days.

Output matches the ads feeds: one gzipped CSV folder per table under
``data/game_intel/``, an explicit BigQuery JSON schema per table in
``schemas/``, and a manifest recording every planted rate so a validator can
check the generator did what it claims.

Usage:
    python generate_game_intel.py --seed 42
"""

from __future__ import annotations

import argparse
import gzip
import json
import os

import numpy as np
import pandas as pd

TS_FMT = "%Y-%m-%d %H:%M:%S"
OUT_DIR = os.path.join("data", "game_intel")
SCHEMA_DIR = "schemas"
SEEDS_DIR = "seeds"

# --------------------------------------------------------------------------
# The provider's own catalogue. Seven of these correspond to games our users
# actually play; six do not, and those six are the rows that must survive the
# join unmatched rather than being quietly filtered away.
#
# provider_game_name is spelled the way a provider spells it -- punctuation,
# capitalisation and all -- because that spelling is exactly what makes the
# crosswalk necessary.
# --------------------------------------------------------------------------
PROVIDER_CATALOG = [
    # provider_game_key, provider_game_name, publisher, genre, platforms
    ("sg_1001", "Fortnite",                "Epic Games",        "battle_royale", ["pc", "ios", "android"]),
    ("sg_1002", "Minecraft",               "Mojang Studios",    "sandbox",       ["pc", "ios", "android"]),
    ("sg_1003", "VALORANT",                "Riot Games",        "tactical_fps",  ["pc"]),
    ("sg_1004", "Counter-Strike 2",        "Valve",             "tactical_fps",  ["pc"]),
    ("sg_1005", "League of Legends",       "Riot Games",        "moba",          ["pc"]),
    ("sg_1006", "Teamfight Tactics",       "Riot Games",        "auto_battler",  ["pc", "ios", "android"]),
    ("sg_1007", "Apex Legends",            "Electronic Arts",   "battle_royale", ["pc", "ios"]),
    # Tracked by the provider, not played on our platform.
    ("sg_2001", "Roblox",                  "Roblox Corp",       "sandbox",       ["pc", "ios", "android"]),
    ("sg_2002", "Genshin Impact",          "HoYoverse",         "action_rpg",    ["pc", "ios", "android"]),
    ("sg_2003", "Call of Duty: Mobile",    "Activision",        "shooter",       ["ios", "android"]),
    ("sg_2004", "PUBG Mobile",             "Krafton",           "battle_royale", ["ios", "android"]),
    ("sg_2005", "Honkai: Star Rail",       "HoYoverse",         "turn_based_rpg",["pc", "ios", "android"]),
    ("sg_2006", "Clash of Clans",          "Supercell",         "strategy",      ["ios", "android"]),
]

# Provider coverage is wider than our user base in some countries and narrower
# in others. Four countries here have no users on our platform at all.
PROVIDER_COUNTRIES = ["US", "CA", "GB", "DE", "FR", "BR", "MX", "IN", "JP", "KR", "ID", "TR", "PL", "ES"]

# Planted rates -- all recorded in the manifest.
REVISION_1_RATE = 0.18      # share of grain rows that get one restatement
REVISION_2_RATE = 0.04      # share that get a second
MODELLED_RATE = 0.22        # share of rows whose values are model output
RANK_SENTINEL_RATE = 0.003  # share where the provider emits rank 0 for "unranked"
COVERAGE_GAP_RATE = 0.06    # share of game-country-platform-days never published

SCHEMAS = {
    "game_intel_catalog": [
        ("provider_game_key", "STRING"),
        ("provider_game_name", "STRING"),
        ("publisher_name", "STRING"),
        ("genre", "STRING"),
        ("platform", "STRING"),
        ("first_tracked_date", "DATE"),
        ("provider_ingest_ts", "TIMESTAMP"),
    ],
    "game_intel_market_daily": [
        ("snapshot_id", "STRING"),
        ("snapshot_date", "DATE"),
        ("provider_game_key", "STRING"),
        ("country", "STRING"),
        ("platform", "STRING"),
        ("est_downloads", "INT64"),
        ("est_dau", "INT64"),
        ("est_revenue_usd", "NUMERIC"),
        ("category_rank", "INT64"),
        ("estimate_basis", "STRING"),
        ("revision", "INT64"),
        ("provider_ingest_ts", "TIMESTAMP"),
    ],
}


class TableWriter:
    """Streams chunks to one gzipped CSV per table, matching the ads feeds."""

    def __init__(self, name: str) -> None:
        self.name = name
        self.columns = [c for c, _ in SCHEMAS[name]]
        folder = os.path.join(OUT_DIR, name)
        os.makedirs(folder, exist_ok=True)
        for stale in os.listdir(folder):
            os.remove(os.path.join(folder, stale))
        self.path = os.path.join(folder, "part-00000.csv.gz")
        self.handle = gzip.open(self.path, "wt", newline="")
        self.rows = 0
        self._wrote_header = False

    def write(self, df: pd.DataFrame) -> None:
        if df.empty:
            return
        missing = [c for c in self.columns if c not in df.columns]
        if missing:
            raise ValueError(f"{self.name}: generated frame is missing {missing}")
        df[self.columns].to_csv(self.handle, header=not self._wrote_header, index=False)
        self._wrote_header = True
        self.rows += len(df)

    def close(self) -> None:
        self.handle.close()


def load_window() -> tuple[pd.Timestamp, pd.Timestamp]:
    """Take the reporting window from the engagement seeds, not from taste.

    The market feed has to cover the same days our own game sessions cover, or
    every join is a window mismatch rather than a real coverage gap.
    """
    path = os.path.join(SEEDS_DIR, "raw_game_session_events.csv")
    if not os.path.exists(path):
        raise SystemExit(
            f"missing {path}. Run `python generate_events.py` first -- the market feed is "
            "generated over the same window as the engagement events, not independently."
        )
    ts = pd.to_datetime(pd.read_csv(path, usecols=["event_ts"])["event_ts"])
    return ts.min().normalize(), ts.max().normalize()


def build_catalog(rng, window_start) -> pd.DataFrame:
    rows = []
    for key, name, publisher, genre, platforms in PROVIDER_CATALOG:
        for platform in platforms:
            rows.append(
                {
                    "provider_game_key": key,
                    "provider_game_name": name,
                    "publisher_name": publisher,
                    "genre": genre,
                    "platform": platform,
                    # Tracking starts before our window; a game first tracked
                    # mid-window would be indistinguishable from a coverage gap.
                    "first_tracked_date": (
                        window_start - pd.Timedelta(days=int(rng.integers(180, 900)))
                    ).date(),
                    "provider_ingest_ts": (window_start - pd.Timedelta(days=1)).strftime(TS_FMT),
                }
            )
    return pd.DataFrame(rows)


def build_market_daily(rng, catalog, window_start, window_end) -> tuple[pd.DataFrame, dict]:
    days = pd.date_range(window_start, window_end, freq="D")

    # Per game-platform popularity scale, and a per-country share, so the
    # numbers have a believable shape rather than being uniform noise.
    pairs = catalog[["provider_game_key", "platform"]].drop_duplicates().reset_index(drop=True)
    scale = pd.Series(
        rng.lognormal(mean=11.0, sigma=1.1, size=len(pairs)),
        index=pd.MultiIndex.from_frame(pairs),
    )
    country_share = pd.Series(
        rng.dirichlet(np.full(len(PROVIDER_COUNTRIES), 2.0)),
        index=PROVIDER_COUNTRIES,
    )

    grid = (
        pairs.merge(pd.DataFrame({"country": PROVIDER_COUNTRIES}), how="cross")
        .merge(pd.DataFrame({"snapshot_date": days}), how="cross")
    )

    # Coverage gaps: whole game-country-platform-days the provider never
    # publishes. Drawn per grain row, so the gap pattern is ragged rather than
    # a clean date range -- a clean range would be too easy to spot.
    keep = rng.random(len(grid)) >= COVERAGE_GAP_RATE
    grid = grid.loc[keep].reset_index(drop=True)

    idx = pd.MultiIndex.from_frame(grid[["provider_game_key", "platform"]])
    base = scale.reindex(idx).to_numpy() * country_share.reindex(grid["country"]).to_numpy()

    # Weekly seasonality plus a slow per-game trend, then multiplicative noise.
    dow = grid["snapshot_date"].dt.dayofweek.to_numpy()
    weekend = np.where(dow >= 5, 1.28, 1.0)
    day_index = (grid["snapshot_date"] - window_start).dt.days.to_numpy()
    trend_rate = pd.Series(
        rng.normal(0.0015, 0.004, size=len(pairs)), index=pd.MultiIndex.from_frame(pairs)
    )
    trend = np.exp(trend_rate.reindex(idx).to_numpy() * day_index)
    noise = rng.lognormal(0.0, 0.11, size=len(grid))

    est_dau = np.maximum(1, (base * weekend * trend * noise)).astype("int64")
    # Downloads are a small, noisier fraction of DAU; mobile acquires faster.
    dl_rate = np.where(grid["platform"].to_numpy() == "pc", 0.012, 0.031)
    est_downloads = np.maximum(
        0, (est_dau * dl_rate * rng.lognormal(0.0, 0.35, size=len(grid)))
    ).astype("int64")
    # Revenue per DAU, in dollars, with six decimals preserved downstream.
    arpdau = np.where(grid["platform"].to_numpy() == "pc", 0.021, 0.048)
    est_revenue = (est_dau * arpdau * rng.lognormal(0.0, 0.3, size=len(grid))).round(6)

    # Rank within genre-country-platform-day: derived from DAU so it is
    # internally consistent with the other estimates.
    frame = grid.assign(
        est_dau=est_dau,
        est_downloads=est_downloads,
        est_revenue_usd=est_revenue,
    )
    frame = frame.merge(
        catalog[["provider_game_key", "platform", "genre"]].drop_duplicates(),
        on=["provider_game_key", "platform"],
        how="left",
    )
    frame["category_rank"] = (
        frame.groupby(["snapshot_date", "country", "platform", "genre"])["est_dau"]
        .rank(ascending=False, method="first")
        .astype("int64")
    )
    frame = frame.drop(columns=["genre"])

    # Modelled rows: the provider publishes engagement but withholds revenue.
    modelled = rng.random(len(frame)) < MODELLED_RATE
    frame["estimate_basis"] = np.where(modelled, "modeled", "observed")
    frame.loc[modelled, "est_revenue_usd"] = np.nan

    # The provider's "unranked" sentinel. Staging turns this into a real null;
    # a quality mart counts how often it happens.
    sentinel = rng.random(len(frame)) < RANK_SENTINEL_RATE
    frame.loc[sentinel, "category_rank"] = 0

    frame["revision"] = 0
    # Revision 0 lands the morning after the snapshot date.
    frame["provider_ingest_ts"] = frame["snapshot_date"] + pd.Timedelta(hours=30)

    # ---------------------------------------------------------------
    # Restatements. A revision carries the same grain and a higher revision
    # number, lands later, and moves the values -- upward on average, because
    # early panel estimates tend to undercount.
    # ---------------------------------------------------------------
    revisions = []
    for rev, rate, lag_days, drift in ((1, REVISION_1_RATE, 6, 1.06), (2, REVISION_2_RATE, 21, 1.02)):
        picked = frame.loc[rng.random(len(frame)) < rate].copy()
        if picked.empty:
            continue
        mult = drift * rng.lognormal(0.0, 0.07, size=len(picked))
        picked["est_dau"] = np.maximum(1, picked["est_dau"] * mult).astype("int64")
        picked["est_downloads"] = np.maximum(0, picked["est_downloads"] * mult).astype("int64")
        picked["est_revenue_usd"] = (picked["est_revenue_usd"] * mult).round(6)
        picked["revision"] = rev
        picked["provider_ingest_ts"] = picked["snapshot_date"] + pd.Timedelta(days=lag_days)
        revisions.append(picked)

    out = pd.concat([frame] + revisions, ignore_index=True) if revisions else frame
    out = out.sort_values(
        ["snapshot_date", "provider_game_key", "country", "platform", "revision"]
    ).reset_index(drop=True)

    out["snapshot_id"] = [f"snap_{i:09d}" for i in range(len(out))]
    out["snapshot_date"] = out["snapshot_date"].dt.date
    out["provider_ingest_ts"] = out["provider_ingest_ts"].dt.strftime(TS_FMT)

    stats = {
        "grain_rows": int(len(frame)),
        "total_rows": int(len(out)),
        "restated_grain_rows": int(len(out) - len(frame)),
        "modeled_share": float(modelled.mean()),
        "rank_sentinel_rows": int(sentinel.sum()),
        "withheld_revenue_rows": int(out["est_revenue_usd"].isna().sum()),
    }
    return out, stats


def write_schema(name: str) -> None:
    os.makedirs(SCHEMA_DIR, exist_ok=True)
    payload = [{"name": c, "type": t, "mode": "NULLABLE"} for c, t in SCHEMAS[name]]
    with open(os.path.join(SCHEMA_DIR, f"{name}.json"), "w") as fh:
        json.dump(payload, fh, indent=2)


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--seed", type=int, default=42)
    args = ap.parse_args()
    rng = np.random.default_rng(args.seed)

    os.makedirs(OUT_DIR, exist_ok=True)
    window_start, window_end = load_window()

    catalog = build_catalog(rng, window_start)
    market, stats = build_market_daily(rng, catalog, window_start, window_end)

    counts = {}
    for name, frame in (("game_intel_catalog", catalog), ("game_intel_market_daily", market)):
        writer = TableWriter(name)
        writer.write(frame)
        writer.close()
        write_schema(name)
        counts[name] = writer.rows

    manifest = {
        "seed": args.seed,
        "window_start": str(window_start.date()),
        "window_end": str(window_end.date()),
        "provider_games": len(PROVIDER_CATALOG),
        "provider_games_matchable": 7,
        "provider_countries": len(PROVIDER_COUNTRIES),
        "row_counts": counts,
        "planted_rates": {
            "revision_1": REVISION_1_RATE,
            "revision_2": REVISION_2_RATE,
            "modeled": MODELLED_RATE,
            "rank_sentinel": RANK_SENTINEL_RATE,
            "coverage_gap": COVERAGE_GAP_RATE,
        },
        "observed": stats,
    }
    with open(os.path.join(OUT_DIR, "_manifest.json"), "w") as fh:
        json.dump(manifest, fh, indent=2)

    print()
    for name, c in counts.items():
        print(f"  {name:<26} {c:>10,} rows")
    print(f"\n  grain rows {stats['grain_rows']:,} + {stats['restated_grain_rows']:,} restatements")
    print(f"  withheld revenue rows {stats['withheld_revenue_rows']:,}  "
          f"rank sentinels {stats['rank_sentinel_rows']:,}")
    print(f"  -> {OUT_DIR}   manifest: {OUT_DIR}/_manifest.json")


if __name__ == "__main__":
    main()
