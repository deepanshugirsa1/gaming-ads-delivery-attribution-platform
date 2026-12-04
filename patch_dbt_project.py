"""Idempotently add the game-intel configuration to dbt_project.yml.

Written as a patch script rather than a replacement file because dbt_project.yml
is the one file the game-intel layer has to share with everything already in the
project. Replacing it wholesale would silently revert any var that changed in the
meantime; editing it in place by anchor keeps that impossible. Running this twice
is a no-op.
"""

from __future__ import annotations

import sys

PATH = "dbt_project.yml"

VARS_ANCHOR = "  ads_raw_dataset: ads_raw"
VARS_BLOCK = """  # ---------------------------------------------------------------------
  # Third-party game market intelligence (SensorTower-shaped feed).
  # See docs/10_game_intel_spec.md.
  # ---------------------------------------------------------------------

  # Where the generated market feed lives, mirroring the ad feeds above.
  game_intel_raw_dataset: game_intel_raw
  game_intel_raw_path: "data/game_intel"

  # Freshness, measured against the latest publication the pipeline has seen
  # rather than against wall-clock time -- the dataset is historical, so a
  # clock-based check would report every row as permanently stale. The provider
  # publishes a revision up to 21 days after the snapshot date, so a snapshot
  # day sitting more than that far behind the newest publication in the feed is
  # genuinely behind rather than merely old.
  game_intel_freshness_sla_hours: 552

  # Reportability thresholds for a market snapshot day. Both are judgements, and
  # they live here so the judgement is reviewable rather than resident in the
  # head of whoever is reading the dashboard.
  #
  # A day where more than a third of rows are the provider's model output, or
  # where more than a third withhold revenue, is published with a caveat rather
  # than used to settle an argument about spend.
  game_intel_max_modeled_pct: 33
  game_intel_max_withheld_revenue_pct: 33

"""

SESSION_VARS_ANCHOR = "  click_window_days: 7"
SESSION_VARS_BLOCK = """
  # Game-session length buckets, in minutes. These were the open question in the
  # TODO that sat on fct_game_sessions: the thresholds are a product judgement,
  # not a statistical one, so they belong in version control where the judgement
  # is reviewable rather than inside a case statement.
  #
  # Set from the observed distribution: a session under 5 minutes is usually a
  # launch-and-quit, and the 60-minute line is roughly the p90 of completed
  # sessions in this dataset.
  session_short_max_minutes: 5
  session_long_min_minutes: 60
"""

JOIN_FLOOR_ANCHOR = "  game_intel_max_withheld_revenue_pct: 33"
JOIN_FLOOR_BLOCK = """
  # Floor for the engagement-to-market join, as a percentage of game-country-days
  # that have our own activity in a country the provider covers.
  #
  # The feed plants a ~6% coverage gap, so a correct join lands near 94%. Set to 80
  # to leave room for that gap and for genuine publication lag without tolerating a
  # drifted key: a case or type mismatch on any join column drops this to 0, which is
  # exactly the failure the floor exists to catch, and the one that shipped green.
  game_intel_min_join_match_pct: 80
"""

MODELS_ANCHOR = """      ads_identity:
        +schema: ads_identity
"""
MODELS_BLOCK = """      # game-intel marts
      game_intel:
        +schema: game_intel
"""

STAGING_ANCHOR = """      ads:
        +schema: staging
"""
STAGING_BLOCK = """      # game-intel staging
      game_intel:
        +schema: staging
"""

INTERMEDIATE_ANCHOR = """      identity:
        +schema: intermediate
"""
INTERMEDIATE_BLOCK = """      # game-intel intermediate
      game_intel:
        +schema: intermediate
"""

SEEDS_ANCHOR = """seeds:
  gaming_ads_platform:
    +schema: raw
"""
SEEDS_BLOCK = """    game_intel_game_aliases:
      +schema: raw
      +column_types:
        internal_game_id: string
        provider_game_key: string
"""


def insert_after(text: str, anchor: str, block: str, label: str, sentinel: str) -> str:
    # The sentinel has to be unique to this block within the whole file. Checking
    # the block's first line is not enough: a comment separator or a bare
    # `game_intel:` key appears in several places, and an earlier insert in the
    # same run can create the very string a later check is looking for.
    if sentinel in text:
        print(f"  = {label}: already present")
        return text
    if anchor not in text:
        raise SystemExit(
            f"anchor for {label} not found in {PATH}.\n"
            f"Expected to find:\n{anchor}\n"
            "The file has changed since this patch was written -- add the block by hand."
        )
    idx = text.index(anchor) + len(anchor)
    if not anchor.endswith("\n"):
        idx = text.index("\n", idx) + 1
    print(f"  + {label}: added")
    return text[:idx] + block + text[idx:]


def main() -> None:
    try:
        text = open(PATH).read()
    except FileNotFoundError:
        raise SystemExit(f"{PATH} not found -- run this from the repo root.")

    original = text
    text = insert_after(text, VARS_ANCHOR, "\n" + VARS_BLOCK, "game_intel vars",
                        "game_intel_raw_dataset")
    text = insert_after(text, JOIN_FLOOR_ANCHOR, JOIN_FLOOR_BLOCK,
                        "join match floor", "game_intel_min_join_match_pct")
    text = insert_after(text, SESSION_VARS_ANCHOR, SESSION_VARS_BLOCK,
                        "session bucket thresholds", "session_short_max_minutes")
    text = insert_after(text, MODELS_ANCHOR, MODELS_BLOCK, "marts.game_intel schema",
                        "# game-intel marts")
    text = insert_after(text, STAGING_ANCHOR, STAGING_BLOCK, "staging.game_intel schema",
                        "# game-intel staging")
    text = insert_after(text, INTERMEDIATE_ANCHOR, INTERMEDIATE_BLOCK,
                        "intermediate.game_intel schema", "# game-intel intermediate")
    text = insert_after(text, SEEDS_ANCHOR, SEEDS_BLOCK, "alias seed column types",
                        "game_intel_game_aliases")

    if text == original:
        print("\ndbt_project.yml already configured; nothing to do.")
        return
    open(PATH, "w").write(text)
    print(f"\n{PATH} updated.")


if __name__ == "__main__":
    main()
