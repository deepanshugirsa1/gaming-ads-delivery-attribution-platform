# Dashboard spec — Game Audience Reach vs Market

**Source:** `tableau/extracts/game_audience_reach.csv`, written by
`scripts/export_tableau_extracts.py` from `mart_ads_game_audience_reach`.
Supporting sheets read `game_intel_feed_quality.csv` and
`game_intel_match_coverage.csv`.

This is a build spec, not a mockup. Every field named below exists in the
extract, and no sheet needs a calculated field that isn't listed here — if a
number belongs on the dashboard it belongs in a tested model, not in a workbook.

---

## The question the dashboard answers

**Are we reaching the players of games that are growing?**

That is one question with two halves that no single system holds. Delivery,
quest completion and conversions are ours. Whether a game's audience is growing
is the provider's. The dashboard puts them on the same axis so the answer is
readable rather than inferred, and it is honest about where the join does not
reach.

---

## Layout

A single dashboard, 1200 × 900, four sheets plus a caveat banner.

```
┌──────────────────────────────────────────────────────────────────────┐
│  BANNER: feed reportability for the selected date range             │
├────────────────────────────────┬─────────────────────────────────────┤
│  1. Reach vs market momentum   │  2. Delivery funnel by game         │
│     (scatter)                  │     (horizontal bars)               │
├────────────────────────────────┼─────────────────────────────────────┤
│  3. Market estimate vs our     │  4. Coverage and match quality      │
│     players over time (dual)   │     (stacked bar)                   │
└────────────────────────────────┴─────────────────────────────────────┘
```

Filters applied to the whole dashboard: `activity_date` (range),
`country` (multi-select), `internal_game_id` (multi-select).

---

## Sheet 1 — Reach vs market momentum (scatter)

The sheet the dashboard exists for. One mark per game-country.

| Shelf | Field | Notes |
|---|---|---|
| Columns | `SUM(market_est_dau)` | the provider's audience estimate |
| Rows | `SUM(reached_players)` | players we actually served an impression to |
| Size | `SUM(spend_usd)` | where the money went |
| Color | `internal_game_id` | |
| Detail | `country` | |
| Tooltip | `reach_vs_market_dau_pct`, `ctr_pct`, `reward_rate_pct`, `roas`, `coverage_status` | |

Add a reference line: the median of `reach_vs_market_dau_pct`. Marks below and
to the right of it are large audiences we under-reach — the actionable quadrant.

**Honest-axis note.** Both axes are counts over the filtered range, so the
scatter answers "where is the gap", not "is the gap growing". Sheet 3 answers
the second question; do not read a trend off this one.

---

## Sheet 2 — Delivery funnel by game (horizontal bars)

| Shelf | Field |
|---|---|
| Rows | `internal_game_id`, sorted descending by `SUM(impressions)` |
| Columns | `SUM(impressions)`, `SUM(clicks)`, `SUM(rewarded_quests)`, `SUM(conversions)` as four side-by-side bars |
| Tooltip | `ctr_pct`, `reward_rate_pct`, `roas` |

**Caption, verbatim — put it on the sheet, not in a comment:**

> Impressions here are counted per game the viewer played that day, so a viewer
> who played three games contributes to three bars. Summing across games exceeds
> total impressions by design. For platform totals use `agg_ad_delivery_daily`.

That caption is the single most important piece of text on the dashboard. The
fan-out is correct for this question and wrong for a total, and a dashboard that
doesn't say so will eventually be screenshotted into a deck as a total.

---

## Sheet 3 — Market estimate vs our players over time (dual axis)

| Shelf | Field |
|---|---|
| Columns | `activity_date` (continuous, day) |
| Rows | `SUM(market_est_dau)` and `SUM(internal_players)` as a dual axis, **not** synchronised |
| Color | measure names |
| Detail | `internal_game_id` when a single game is filtered |

Axes are deliberately **not** synchronised: the two series differ by orders of
magnitude, and forcing one axis would flatten ours into the baseline and make
the comparison useless. Label both axes with their units.

Mark any day where `coverage_status = 'internal_only_no_market_estimate'` with a
reference band, so a gap in the provider's publication reads as a gap rather
than as a collapse in the game's audience. This is the chart's main failure mode
and the band is the fix.

---

## Sheet 4 — Coverage and match quality (stacked bar)

Reads `game_intel_match_coverage.csv`.

| Shelf | Field |
|---|---|
| Columns | `match_side` |
| Rows | `SUM(game_entities)` |
| Color | `match_method` |
| Tooltip | `pct_of_internal_session_events`, `pct_of_provider_est_dau` |

Three bars: `matched`, `internal_only`, `provider_only`. The second and third
are the point. `internal_only` is activity we cannot benchmark; `provider_only`
is market we have no presence in. Both are work items, and a dashboard that
showed only the matched bar would imply the join was complete.

---

## Banner — feed reportability

Reads `game_intel_feed_quality.csv`.

A single text object bound to the date filter showing
`MIN(is_reportable)` across the selected range, plus `AVG(restated_pct)` and
`AVG(modeled_pct)`.

Text when `MIN(is_reportable)` is false:

> Some days in this range exceed the modelled-estimate or withheld-revenue
> threshold set in `dbt_project.yml`. Revenue and rank figures for those days
> are indicative. Engagement estimates are unaffected.

A caveat that appears only when it applies is a caveat people read. A permanent
disclaimer is wallpaper.

---

## What is deliberately *not* on the dashboard

- **A composite "opportunity score."** It would need weights, the weights would
  be invented, and an invented weight that decides which games look like
  opportunities is worse than no score. The scatter shows the two inputs and
  lets the viewer weigh them.
- **Revenue totals across all rows.** Roughly a fifth of the feed withholds
  revenue, so a total would understate by an amount that varies by day. Use
  `revenue_rows_published` beside any revenue figure, or don't show one.
- **Platform-level splits of internal activity.** We do not collect the platform
  a session was played on. The provider publishes per platform; joining at that
  grain would attach real precision to an invented dimension.
