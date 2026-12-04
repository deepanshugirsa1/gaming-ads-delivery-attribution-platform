# Third-party game market intelligence — feed spec

A SensorTower-shaped daily market feed, joined to our own engagement and ad
delivery. This document is the contract: what the feed promises, what it does
not, and which model enforces each clause.

---

## 1. Why this feed exists

Every other number in this project is first-party. A gaming data layer that only
knows what happened on our own surface cannot answer the question an ads or
partnerships team actually asks — *is this game growing, and is our delivery
keeping up with it?* That needs an outside estimate of the game's market.

Outside estimates are not like our own events, and the four differences are the
engineering work:

| Property | Consequence | Enforced by |
|---|---|---|
| Estimates are **restated** | the same grain arrives more than once; a naive sum double-counts | `int_game_intel_current`, `tests/assert_game_intel_current_grain_is_unique.sql` |
| Some rows are **modelled**, and revenue is then withheld | null means "not published", not zero | `stg_game_intel_market_daily`, `tests/assert_withheld_revenue_is_never_zeroed.sql` |
| The provider uses **its own identifiers** | resolution needs a reviewable crosswalk, not a fuzzy match | `int_game_provider_match`, `macros/game_intel.sql` |
| Provider coverage **is not our coverage** | both unmatched populations must survive the join | `tests/assert_game_intel_unmatched_games_are_preserved.sql` |

---

## 2. Grain

| Table | Grain |
|---|---|
| `game_intel_catalog` | one row per provider game **and platform** |
| `game_intel_market_daily` | one row per `snapshot_id` — i.e. **one row per publication**, not per day |
| `int_game_intel_current` | one row per (`snapshot_date`, `provider_game_key`, `country`, `platform`) |
| `mart_game_market_daily` | as above, with internal game attached where resolved |
| `mart_game_engagement_vs_market` | one row per (`activity_date`, `internal_game_id`, `country`) |
| `mart_ads_game_audience_reach` | one row per (`activity_date`, `internal_game_id`, `country`) |

The distinction in row two is the one that matters. `game_intel_market_daily` is
a publication log, not a daily fact table, and treating it as the latter is how
restatements become silent double counts.

---

## 3. Revisions

The provider publishes revision 0 roughly 30 hours after the snapshot date, a
revision 1 for about 18% of grain rows around day 6, and a revision 2 for about
4% around day 21. Restatements skew upward — early panel estimates undercount.

`int_game_intel_current` keeps the highest revision per grain and carries three
columns forward that make the restatement legible rather than invisible:

- `publication_count` — how many times this grain has been published
- `first_published_est_dau` — what we would have reported on day 1
- `restatement_pct` — how far the day moved after first publication

That last column is the honest measure of how much weight a recent estimate can
bear. A dashboard reporting the last three days without it is reporting numbers
that are still moving.

**Lookback consequence.** Because a revision can land 21 days late, any
incremental model over this feed must rebuild at least 21 days, and
`game_intel_freshness_sla_hours` is set to 552 (23 days) for the same reason. A
shorter window would freeze the original estimate in place and no test on the
latest partition would notice — the corrected rows simply never arrive.

---

## 4. Entity resolution

Two stages, deliberately separate:

1. **`exact_normalized`** — a deterministic rule. Lowercase, strip to
   alphanumerics, compare. Reaches `fortnite`, `minecraft`, `valorant`. Pure,
   reproducible, no maintenance.
2. **`alias`** — `seeds/game_intel_game_aliases.csv`, a committed crosswalk with
   a written reason and an added-on date per row. Reaches `cs2`, `league`,
   `tft`, `apex`, whose slugs are abbreviations no rule can recover.

Anything neither stage reaches is kept with `match_method = 'unmatched'` and a
`match_side` of `internal_only` or `provider_only`.

**Why not fuzzy matching.** A similarity threshold would resolve `cs2` to
"Counter-Strike 2" and, on a bad day, `league` to "Legends of Runeterra", and
nobody could tell which matches were earned and which were guessed. A rule plus
a reviewed exception list means every match is explainable in code review, and
the exception list is the audit trail. The cost is that a new title needs a
human to add a row; that cost is the feature.

---

## 5. Nulls that are not zeros

Three places where the obvious `coalesce` would be a bug:

- **`est_revenue_usd`** — withheld on modelled rows. Coalescing to zero
  understates every revenue roll-up by the modelled share (~22%), and the result
  looks exactly like a slightly worse month.
- **`category_rank`** — the provider emits `0` for "in the panel but unranked".
  Left as zero, `min(category_rank)` returns 0 for any group containing one,
  which reads as the top of the chart — the exact inversion of the meaning.
  Converted to null in staging; the rate is reported in
  `mart_game_intel_feed_quality`.
- **`platform_share_of_market_pct`** — null when no estimate was published.
  Zero would read as "no penetration"; null reads as "not measured".

---

## 6. The platform-grain decision

The provider publishes per platform (`pc`, `ios`, `android`). Our session events
do **not** carry the platform a session was played on; `dim_users` has a *signup*
platform, which is a different thing and would be wrong more often than right.

So `mart_game_engagement_vs_market` joins at (date, game, country) and sums the
market side across platforms. Joining at platform grain would attach the
provider's real precision to an invented internal dimension. The platform split
stays available in `mart_game_market_daily` for anyone who needs it, and
`fct_game_sessions.signup_platform` is named for what it is so nobody mistakes
it for play platform.

This is the kind of decision that is cheap to get wrong and expensive to
discover, because the wrong version produces a more detailed-looking table.

---

## 7. The fan-out in the reach table

`mart_ads_game_audience_reach` attributes each impression to **every game its
viewer played that day**. A user who played three games appears against all
three, so one impression contributes to three rows.

- Correct for: *how many impressions reached players of game X.*
- Wrong for: *how many impressions did we serve.*

Impressions summed across games therefore exceed total impressions, by design.
`tests/assert_game_reach_fans_out_not_up.sql` asserts both ends of that: the sum
may not fall below attributable delivery (which would mean the join is dropping
rows) and may not exceed impressions × distinct games (which would mean the
fan-out has become a duplication bug). Use `agg_ad_delivery_daily` for totals.

The link itself is deterministic — both sides are keyed on our own `user_id`,
with no probabilistic step. Unlike the cross-device identity layer in
`docs/09_identity_spec.md`, there is nothing scored here.

---

## 8. Reportability

`mart_game_intel_feed_quality` publishes one row per snapshot date with
restatement rate, modelled share, withheld-revenue share, rank-sentinel count,
and freshness measured **against the latest publication the pipeline has seen**
rather than against the clock — the dataset is historical, so a clock-based
check would mark every row permanently stale and the signal would be ignored
within a week.

A day is `is_reportable` when modelled share and withheld-revenue share are both
within the thresholds in `dbt_project.yml`
(`game_intel_max_modeled_pct`, `game_intel_max_withheld_revenue_pct`, both 33).
The thresholds are a judgement and they live in version control so the judgement
is reviewable, rather than residing in the head of whoever is reading the
dashboard.

---

## 9. Generating the feed

```bash
python generate_game_intel.py --seed 42
```

Writes gzipped CSV per table to `data/game_intel/`, an explicit BigQuery JSON
schema per table to `schemas/`, and `data/game_intel/_manifest.json` recording
every planted rate alongside the rate actually observed — so a validator can
check the generator did what it claims rather than taking its word for it.

Fixed seed, identical output. The feed is generated over the same window as the
engagement seeds, read from `raw_game_session_events.csv`, so a coverage gap in
the join is a real coverage gap and not a window mismatch.
