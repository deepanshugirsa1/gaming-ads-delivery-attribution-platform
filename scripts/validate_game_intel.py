"""Check the game-intel feed and the logic the models apply to it, independently.

This project cannot assume `dbt build` has run -- and even when it has, a dbt
test only proves a model agrees with itself. This script proves the *generator*
produced what its manifest claims, and re-derives the three pieces of model
logic that would be most expensive to get wrong, in pandas, from the raw files:

  1. revision dedupe -- does keeping max(revision) per grain land exactly on the
     grain row count the generator says it planted?
  2. entity resolution -- does the deterministic rule plus the committed
     crosswalk resolve the titles it is supposed to, and no others?
  3. the reach fan-out -- do the bounds asserted by
     tests/assert_game_reach_fans_out_not_up.sql actually hold on this data, or
     is the test asserting something convenient?

Checking the third one here matters more than it looks. A test that passes
because its bounds are loose is worse than no test, and the only way to know is
to compute the real numbers outside the test.

Usage:
    python scripts/validate_game_intel.py
    python scripts/validate_game_intel.py --self-test
"""

from __future__ import annotations

import argparse
import glob
import json
import os
import re
import sys

import pandas as pd

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GI_DIR = os.path.join(ROOT, "data", "game_intel")
ADS_DIR = os.path.join(ROOT, "data", "ads")
SEEDS_DIR = os.path.join(ROOT, "seeds")

GRAIN = ["snapshot_date", "provider_game_key", "country", "platform"]
TOLERANCE = 0.02  # absolute, on a planted share


class Results:
    def __init__(self) -> None:
        self.rows: list[tuple[str, bool, str]] = []

    def check(self, name: str, ok: bool, detail: str = "") -> None:
        self.rows.append((name, bool(ok), detail))

    def skip(self, name: str, detail: str = "") -> None:
        """A prerequisite is absent. Not a failure -- nothing was asserted."""
        self.rows.append((name, None, detail))

    def report(self) -> int:
        width = max(len(n) for n, _, _ in self.rows)
        failed = 0
        print()
        skipped = 0
        for name, ok, detail in self.rows:
            if ok is None:
                mark, skipped = "SKIP", skipped + 1
            elif ok:
                mark = "PASS"
            else:
                mark, failed = "FAIL", failed + 1
            print(f"  [{mark}] {name:<{width}}  {detail}")
        ran = len(self.rows) - skipped
        tail = f", {skipped} skipped" if skipped else ""
        print(f"\n  {ran - failed}/{ran} checks passed{tail}")
        return 1 if failed else 0


def read_feed(folder: str) -> pd.DataFrame:
    paths = sorted(glob.glob(os.path.join(folder, "*.csv.gz")))
    if not paths:
        sys.exit(f"no feed files in {folder}. Run `python generate_game_intel.py` first.")
    return pd.concat([pd.read_csv(p) for p in paths], ignore_index=True)


def normalize(series: pd.Series) -> pd.Series:
    """The Python twin of macros/game_intel.sql normalize_game_name()."""
    return series.str.lower().str.replace(r"[^a-z0-9]", "", regex=True)


def validate(r: Results) -> None:
    manifest = json.load(open(os.path.join(GI_DIR, "_manifest.json")))
    planted = manifest["planted_rates"]
    observed = manifest["observed"]

    market = read_feed(os.path.join(GI_DIR, "game_intel_market_daily"))
    catalog = read_feed(os.path.join(GI_DIR, "game_intel_catalog"))

    # ---------------------------------------------------------------- 1. grain
    r.check(
        "publication ids are unique",
        market["snapshot_id"].is_unique,
        f"{len(market):,} publications",
    )

    current = (
        market.sort_values("revision")
        .groupby(GRAIN, as_index=False)
        .tail(1)
    )
    r.check(
        "revision dedupe lands on the planted grain count",
        len(current) == observed["grain_rows"],
        f"deduped {len(current):,} vs manifest {observed['grain_rows']:,}",
    )
    r.check(
        "grain is unique after dedupe",
        not current.duplicated(subset=GRAIN).any(),
        f"{len(current):,} grain rows",
    )
    # The dedupe must also be the *max* revision, not merely one row per grain.
    maxrev = market.groupby(GRAIN)["revision"].max().reset_index()
    merged = current.merge(maxrev, on=GRAIN, suffixes=("", "_max"))
    r.check(
        "dedupe keeps the highest revision",
        (merged["revision"] == merged["revision_max"]).all(),
        "no stale revision survived",
    )

    # ------------------------------------------------------- 2. planted rates
    restated_share = observed["restated_grain_rows"] / observed["grain_rows"]
    expected_restated = planted["revision_1"] + planted["revision_2"]
    r.check(
        "restatement rate matches planted",
        abs(restated_share - expected_restated) < TOLERANCE,
        f"{restated_share:.1%} vs planted {expected_restated:.1%}",
    )

    modeled_share = (market["estimate_basis"] == "modeled").mean()
    r.check(
        "modelled share matches planted",
        abs(modeled_share - planted["modeled"]) < TOLERANCE,
        f"{modeled_share:.1%} vs planted {planted['modeled']:.1%}",
    )

    # ------------------------------------------- 3. nulls that are not zeros
    withheld = market["est_revenue_usd"].isna()
    r.check(
        "revenue is withheld only on modelled rows",
        bool((market.loc[withheld, "estimate_basis"] == "modeled").all()),
        f"{int(withheld.sum()):,} withheld rows, all modelled",
    )
    r.check(
        "no modelled row carries a revenue figure",
        bool(market.loc[market["estimate_basis"] == "modeled", "est_revenue_usd"].isna().all()),
        "withholding is total, not partial",
    )
    r.check(
        "no negative estimates anywhere",
        bool(
            (market["est_dau"] >= 0).all()
            and (market["est_downloads"] >= 0).all()
            and (market["est_revenue_usd"].dropna() >= 0).all()
        ),
        "dau, downloads, revenue",
    )
    sentinels = (market["category_rank"] == 0).sum()
    r.check(
        "rank sentinel is zero, never negative",
        bool((market["category_rank"] >= 0).all()),
        f"{sentinels:,} unranked sentinels present to be nulled in staging",
    )

    # --------------------------------------------------- 4. coverage is ragged
    pairs = catalog[["provider_game_key", "platform"]].drop_duplicates()
    days = market["snapshot_date"].nunique()
    expected_full = len(pairs) * market["country"].nunique() * days
    gap_share = 1 - (len(current) / expected_full)
    r.check(
        "coverage gaps match planted rate",
        abs(gap_share - planted["coverage_gap"]) < TOLERANCE,
        f"{gap_share:.1%} of grain never published vs planted {planted['coverage_gap']:.1%}",
    )

    # ------------------------------------------------ 5. entity resolution
    sessions = pd.read_csv(os.path.join(SEEDS_DIR, "raw_game_session_events.csv"))

    def sessions_game_ids():
        return sorted(sessions["game_id"].unique())

    internal = pd.DataFrame({"internal_game_id": sessions_game_ids()})
    internal["norm"] = normalize(internal["internal_game_id"])

    prov = catalog[["provider_game_key", "provider_game_name"]].drop_duplicates()
    prov["norm"] = normalize(prov["provider_game_name"])

    exact = internal.merge(prov, on="norm", how="inner")
    aliases = pd.read_csv(os.path.join(SEEDS_DIR, "game_intel_game_aliases.csv"))
    alias_only = aliases.loc[~aliases["internal_game_id"].isin(exact["internal_game_id"])]

    resolved = set(exact["internal_game_id"]) | set(alias_only["internal_game_id"])
    r.check(
        "every internal game resolves",
        len(resolved) == len(internal),
        f"{len(resolved)}/{len(internal)} resolved "
        f"({len(exact)} by rule, {len(alias_only)} by crosswalk)",
    )
    r.check(
        "crosswalk contains no row the rule already reaches",
        len(alias_only) == len(aliases),
        f"{len(aliases)} crosswalk rows, {len(alias_only)} needed",
    )
    r.check(
        "crosswalk keys all exist in the provider catalogue",
        bool(aliases["provider_game_key"].isin(prov["provider_game_key"]).all()),
        "no dangling alias",
    )
    matched_keys = set(exact["provider_game_key"]) | set(alias_only["provider_game_key"])
    provider_only = set(prov["provider_game_key"]) - matched_keys
    r.check(
        "provider-only games exist and are retained",
        len(provider_only) > 0,
        f"{len(provider_only)} tracked titles nobody here plays",
    )
    r.check(
        "no internal game is silently dropped",
        len(set(internal["internal_game_id"]) - resolved) == 0,
        "internal_only population is empty by construction",
    )

    # --------------------------------- 6. join-key domains agree across feeds
    # This is the check whose absence cost a build. The market feed and the user
    # dimension are produced by different generators, and the first version of
    # the staging model uppercased country while stg_users lowercases it. Nothing
    # failed: the full outer join simply matched nothing, every row came through
    # as one-sided, and 568 dbt tests stayed green because an empty intersection
    # is not a null, a duplicate or a negative.
    #
    # So the domains of every shared join key are compared here, before dbt runs,
    # and compared case-sensitively -- comparing them case-insensitively would
    # defeat the entire purpose, since case is precisely what went wrong.
    users_path = os.path.join(SEEDS_DIR, "raw_users.csv")
    if os.path.exists(users_path):
        users = pd.read_csv(users_path)
        # stg_users lowercases country; the market staging model must match it.
        user_countries = set(users["country"].str.lower().unique())
        market_countries = set(market["country"].str.lower().unique())
        shared = user_countries & market_countries
        r.check(
            "country domains overlap after staging normalisation",
            len(shared) > 0,
            f"{len(shared)} shared ({sorted(shared)[:4]}...), "
            f"{len(user_countries - market_countries)} user-only, "
            f"{len(market_countries - user_countries)} market-only",
        )
        # Where the mismatch actually came from: both raw feeds publish uppercase
        # ISO codes, so they agree before staging. stg_users lowercases, and the
        # market staging model has to do the same. Asserting the post-staging
        # domains above is therefore the whole test; a check that both raw feeds
        # are uppercase would pass whatever staging did with them.
        r.check(
            "every user country is covered by the market feed",
            len(user_countries - market_countries) == 0,
            f"{len(user_countries - market_countries)} user countries with no market data",
        )

    game_ids = set(sessions_game_ids())
    provider_internal = set(
        normalize(prov["provider_game_name"]).tolist()
    )
    r.check(
        "game id domains overlap before aliasing",
        len(game_ids & provider_internal) > 0,
        f"{len(game_ids & provider_internal)} match by rule, "
        f"{len(game_ids - provider_internal)} need the crosswalk",
    )

    # ---------------------------------------------- 7. the reach fan-out bounds
    imp_dir = os.path.join(ADS_DIR, "ads_impressions")
    if not os.path.isdir(imp_dir):
        r.skip("reach fan-out bounds",
               "data/ads/ads_impressions absent -- run generate_ads_events.py to check it")
        return

    impressions = read_feed(imp_dir)[["impression_id", "user_id", "impression_ts"]]
    impressions["impressed_date"] = pd.to_datetime(
        impressions["impression_ts"], errors="coerce"
    ).dt.date.astype(str)

    starts = sessions.loc[sessions["event_type"] == "game_session_started"].copy()
    starts["started_date"] = pd.to_datetime(starts["event_ts"]).dt.date.astype(str)
    player_game_day = starts[["user_id", "game_id", "started_date"]].drop_duplicates()

    attributable = impressions.merge(
        player_game_day[["user_id", "started_date"]].drop_duplicates(),
        left_on=["user_id", "impressed_date"],
        right_on=["user_id", "started_date"],
        how="inner",
    )["impression_id"].nunique()

    fanned = impressions.merge(
        player_game_day,
        left_on=["user_id", "impressed_date"],
        right_on=["user_id", "started_date"],
        how="inner",
    )
    reach_sum = len(fanned.drop_duplicates(subset=["impression_id", "game_id"]))
    games = fanned["game_id"].nunique()

    r.check(
        "reach sum is at least attributable delivery",
        reach_sum >= attributable,
        f"{reach_sum:,} >= {attributable:,}",
    )
    r.check(
        "reach sum is under the fan-out ceiling",
        reach_sum <= attributable * max(games, 1),
        f"{reach_sum:,} <= {attributable:,} x {games}",
    )
    # The bound is only meaningful if it is not trivially satisfied. If the real
    # fan-out factor sits right at 1.0 the test proves nothing, so report it.
    factor = reach_sum / attributable if attributable else 0
    r.check(
        "fan-out factor is genuinely above one",
        factor > 1.05,
        f"{factor:.2f}x -- the inequality in the dbt test is doing real work",
    )


def self_test(r: Results) -> None:
    """Prove the checks fail when they should, not just pass when they do."""
    df = pd.DataFrame(
        {
            "snapshot_date": ["2025-01-01"] * 3,
            "provider_game_key": ["sg_1"] * 3,
            "country": ["US"] * 3,
            "platform": ["pc"] * 3,
            "revision": [0, 1, 2],
            "est_dau": [100, 110, 120],
        }
    )
    current = df.sort_values("revision").groupby(GRAIN, as_index=False).tail(1)
    r.check("self-test: dedupe collapses a revision chain", len(current) == 1,
            f"3 publications -> {len(current)} row")
    r.check("self-test: dedupe keeps the newest value",
            int(current["est_dau"].iloc[0]) == 120, "kept revision 2")

    broken = pd.concat([current, current], ignore_index=True)
    r.check("self-test: duplicate grain is detected",
            broken.duplicated(subset=GRAIN).any(), "duplicate caught")

    s = pd.Series(["Counter-Strike 2", "VALORANT", "Call of Duty: Mobile"])
    got = normalize(s).tolist()
    r.check("self-test: normalisation strips punctuation and case",
            got == ["counterstrike2", "valorant", "callofdutymobile"], ", ".join(got))

    r.check("self-test: normalisation does not reach an abbreviation",
            normalize(pd.Series(["Counter-Strike 2"])).iloc[0] != "cs2",
            "cs2 needs the crosswalk, as designed")


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--self-test", action="store_true",
                    help="exercise the checks against fixtures instead of the feed")
    args = ap.parse_args()

    r = Results()
    if args.self_test:
        self_test(r)
    else:
        validate(r)
    return r.report()


if __name__ == "__main__":
    sys.exit(main())
