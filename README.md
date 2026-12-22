# Gaming Platform Ads: Delivery, Attribution and ML Feature Pipeline

An advertising data platform built on top of a gaming-community product — ad auctions,
**rewarded quest** delivery and completion, conversion measurement reconciled against
third-party measurement partners, and the point-in-time feature and label tables a
ranking model trains on.

It runs on **dbt** against **BigQuery**, with **DuckDB** as a local target so the whole
project builds for free before it costs anything. Every model runs on both, unchanged.

The ad side sits on the engagement side rather than beside it. Users, servers, sessions
and messages are the context ads are targeted and ranked against, so `dim_users`,
`dim_servers` and `fct_user_engagement_daily` are upstream of the ranking features —
and a user's engagement history, as it stood before the ad request, is one of the
features the model learns from.

---

## What it models

**Rewarded quest completion.** The formats modelled here pay the user for engaging, and
what earns the reward differs: a seconds threshold for a rewarded video, full completion
for a reservation buy, accumulated minutes for a playtime quest. Milestones are stored
as events, so the warehouse answers *where people stop* rather than just how many
finished — and every rate is computed inside a format, never across them.

**Identity.** A person arrives from several devices, a client can be signed out, an
identifier can be cleared, and a conversion can land on a different device from the one
that saw the ad. A deterministic-plus-probabilistic graph resolves device to person,
leaves ambiguous networks unresolved rather than guessing, and is scored against ground
truth the models never see.

**Delivery.** An ad request is an opportunity to serve, logged whether or not anything
serves. Eligible campaigns bid, one wins, and the impression may still fail to render.
Requests, bids, impressions and clicks are each facts in their own right, so fill rate,
win rate and render failure are measurable instead of inferred from a gap between
tables.

**Conversion measurement.** First-party conversions are joined back to the touchpoints
that could have caused them, under configurable click-through and view-through windows,
with last-touch and linear multi-touch credit computed side by side. Conversions that
followed no ad at all stay uncredited, by design.

**Third-party reconciliation.** Two measurement-partner postback feeds — a mobile
install-attribution contract and a gaming engagement-measurement contract — arrive late,
sometimes twice, sometimes without a user identifier, and sometimes credit a different
campaign than we do. They are reported separately because they observe different things
and disagree at different rates. `mart_measurement_parity` reconciles the two
surfaces; `mart_mmp_surface_health` says whether a gap is a real attribution difference
or the partner's pipeline misbehaving.

**Device telemetry and audience segmentation.** The inventory is the device itself, so
the fleet is modelled as a first-class source: hardware class, OS build, market, and
foreground minutes by app category. Behavioural and hardware segments are defined in a
seed rather than in SQL, and **telemetry consent is a gate applied before any rule is
evaluated** — a non-consented device stays ad-eligible and monetized, and never enters a
sellable segment. A singular test asserts that against the published mart.
See `docs/11_audience_segmentation_spec.md`.

**ML inputs.** Features and labels at bid grain — every candidate the auction
considered, not just the winners — built strictly from information available at request
time, with labels that mature at three different speeds and a training set that refuses
to pretend otherwise. Feature null rates, distributions and drift are monitored per day.

---

## The parts worth reading

Most of this repository is ordinary dbt. These are the decisions that took thinking,
and each is documented at the top of the model that implements it.

**Candidate touchpoints are collected at the widest window, not the reported one.**
`int_ads_conversion_candidates` gathers everything inside 28 days; the reported 7-day
number is a filter over it. So "what would our numbers look like on a 14-day window" is
a query, and `mart_attribution_window_sensitivity` answers it for every window at once.
Changing the window does not require reprocessing history.

**Attributed conversions are counted on the touchpoint date, not the conversion date.**
Spend happens when the ad serves. A Monday click converting on Thursday, booked on
Thursday, leaves Monday showing cost with no return and Thursday showing return with no
cost — and CPA and ROAS are then wrong on both days. The cost of aligning them is that
recent rows are incomplete, so `agg_campaign_performance_daily` carries
`is_window_closed` to say whether a row is final.

**Nothing in the feature tables can see its own outcome.** Every trailing aggregate
joins on `b.date < a.date`, strictly. The as-of tables expose no same-day column at all,
so they are structurally incapable of leaking the present — and
`assert_no_feature_leakage_on_campaign_first_day` checks that a campaign's first auction
shows no prior history, which is the signature leakage would leave.

**The three labels mature seconds, minutes and a week apart.** A bid from yesterday has
a conversion label of `false` meaning "not yet", not "never". Training on it teaches a
model that recent inventory never converts, which is self-reinforcing. `fct_ranking_labels`
computes maturity explicitly and a singular test enforces the arithmetic.

**Features are built at bid grain, not impression grain.** Training only on impressions
that served means learning only from ads the current ranker already preferred, and never
discovering that something it keeps rejecting would have performed well.

**Spend comes from two tables.** CPM campaigns bill on delivery, CPC campaigns bill on
the click. Summing only impressions understates every CPC campaign, consistently and
plausibly — so `assert_spend_reconciles_across_layers` reconciles spend between the fact
and the aggregate rather than merely checking it is non-negative.

**Parity compares like with like, or it compares nothing.** Both sides counted on the
conversion date, scope matched to mobile install and purchase, postbacks with no user
identifier held out as a known unknown. Get any of those wrong and the result is a
permanent 60% "coverage gap" that is pure scope mismatch, and someone spends a week
investigating it. A minimum-volume floor stops two conversions against three from being
reported as a 50% breach.

**Misattributing is worse than not attributing, and the thresholds say so.** An
unattributed conversion understates one campaign; a misattributed one also overstates a
different one and poisons the labels a ranker trains on, so the error compounds into the
model instead of staying in a report. Hence a confidence floor that leaves devices
unresolved, ambiguous networks never guessed, and an identity check that fails the build
on precision rather than coverage.

**Reserved inventory takes its slot, it does not outbid.** A reservation that merely bid
very high would appear in the bid landscape and distort every clearing-price statistic,
so it is modelled as priority. `mart_auction_landscape_daily` then cuts win rate by
advertiser tier, because when an auction opens to self-serve buyers the question that
decides whether the marketplace is healthy is whether small advertisers can win
anything.

**Bad data is flagged, never joined away.** Duplicate impressions are deduplicated in a
named model so the raw duplicate rate stays measurable. Orphan clicks — clicks whose
impression was never logged — are kept and flagged, because an inner join would make a
real tracking bug disappear from every number at once.

**A third-party estimate is not an event, and the feed is modelled accordingly.** The
market feed restates about a fifth of its rows — the same game-country-day arrives again
with a higher revision number, never as an update — so `int_game_intel_current` keeps the
latest revision and carries `first_published_est_dau` and `restatement_pct` beside it,
because "how far has this day moved since we first reported it" is the only honest answer
to how much weight a recent estimate can bear. A revision can land 21 days late, which is
what sets the lookback and the freshness SLA rather than taste. Revenue is withheld on
modelled rows, so `est_revenue_usd` stays null and a test fails if anything downstream
coalesces it to zero: null means not published, zero means published and zero, and
confusing the two understates every revenue roll-up by the modelled share in a way no
range check would ever flag.

**Game identity is resolved by a rule plus a reviewed list, never a similarity score.**
The provider knows "Counter-Strike 2"; we know `cs2`. A deterministic normalisation
reaches the titles whose slug is just the name, and a committed crosswalk with a written
reason per row reaches the abbreviations. A fuzzy matcher would also resolve `league` to
"Legends of Runeterra" on a bad day, and nobody could tell which matches were earned.
Both unmatched populations are kept: titles the provider tracks that nobody here plays,
and activity we cannot benchmark. Those two are the coverage story, and an inner join
would delete both while making every coverage percentage read as 100%.

**The reach table fans out, and the test says which direction.** Each impression is
attributed to every game its viewer played that day, so impressions summed across games
exceed total impressions. Correct for "reach by game", wrong for "impressions served".
`tests/assert_game_reach_fans_out_not_up.sql` asserts both bounds — not below
attributable delivery, not above impressions times distinct games — so the fan-out stays
a known property instead of becoming a duplication bug nobody notices. The measured
factor is 1.08x, which is reported by the validator so the bound cannot pass by being
trivially loose.

**Portability is enforced, not hoped for.** `cast(x as varchar)` runs on DuckDB and
fails on BigQuery. `EXTRACT(DAYOFWEEK)` runs on both and returns *different numbers*.
`scripts/lint_project.py` scans for every construct of that kind, then compiles all 107
SQL files through Jinja against both targets. Money uses a `decimal6()` macro because
DuckDB's bare `NUMERIC` is `DECIMAL(18,3)` and would round a $0.00420 CPM impression to
$0.004 — a 5% spend error appearing only on the local target.

---

## Data quality and observability

| Layer | What it catches |
|---|---|
| `scripts/validate_generated_data.py` | 43 checks on the generated feeds before the warehouse sees them: referential integrity, auction mechanics, targeting enforcement, and that every planted failure mode is actually present at its planted rate |
| dbt schema tests | uniqueness, nullability, referential integrity, accepted values, non-negativity |
| 28 singular tests | cross-model invariants: spend reconciliation, hourly against daily, one attributed touchpoint per conversion, multi-touch credit summing to one, cross-advertiser credit, window compliance, feature leakage, label maturity, market-revision grain, engagement-to-market join overlap, unmatched-game preservation, withheld-revenue nulls, reach fan-out bounds, weekly server grain |
| `mart_ads_pipeline_health` | per-feed volume, duplicate rate and arrival lag against an SLA registry |
| `mart_ml_feature_health_daily` | per-feature null rate, distribution and drift against its own trailing baseline |
| `scripts/quality_gate.py` | ten gates over those marts plus dbt's own test results; writes a report and exits non-zero |
| `scripts/detect_anomalies.py` | robust anomaly detection on daily delivery series, weekday/weekend matched |
| `scripts/validate_attribution.py` | the derived attribution against generator ground truth, which the models cannot see |
| `scripts/validate_identity.py` | identity resolution precision against ground truth, per method; deterministic must be exact |
| `scripts/validate_game_intel.py` | the market feed against its manifest, and re-derives revision dedupe, entity resolution and the reach fan-out bounds in pandas, outside dbt |

A note on two of those, because the method matters more than the existence.

*Freshness is measured against peer feeds, not the clock.* A wall-clock check marks a
historical extract stale forever. Comparing every feed to the single newest ingest does
the same thing, because conversions are allowed to land days later. A feed is late when
it falls behind the feeds with an equal or tighter SLA.

*Anomaly detection uses the median and a floored robust spread, not mean and standard
deviation.* The outlier being hunted is in the baseline, and one spike inflates a
standard deviation enough to hide itself. MAD alone turned out to be too noisy on a
30-point baseline — it underestimated the spread and produced a 0.6% false-alarm rate —
so the scale is the largest of MAD, IQR and a winsorized standard deviation, floored at
1% of the median. That measured 0.03% false alarms while planted anomalies still scored
above 11 against a threshold of 5. `--self-test` reproduces those numbers over 20
random series without needing a warehouse.

---

## What is real and what is not

Stated plainly, because a portfolio project that overstates itself is worse than one
that does less.

**Real and runnable.** The dbt project, every model and test, on DuckDB locally and on
BigQuery. The event generator. Every script in `scripts/`. The GitHub Actions workflow,
which runs all of it end to end.

**Synthetic.** All data. The generator produces it against the committed engagement
seeds, deterministically from `--seed`.

**Modelled on, not copied from.** The rewarded quest formats are modelled on *publicly
described* rewarded ad products — a seconds-threshold video, a completion-gated
reservation buy, playtime quests. Nothing here reflects any company's internal systems,
schemas or logic.

**Shaped like, not integrated with.** The market-intelligence feed is modelled on the
*shape* of a third-party game-metrics product — daily download, audience and revenue
estimates per game, country and platform, with restatements, modelled-versus-observed
confidence, withheld revenue and ragged coverage. It is **not** an integration with
SensorTower, data.ai, Newzoo or any other provider, and no vendor data appears here. What
the project demonstrates is handling that contract's failure modes. The same applies to
the two postback feeds, which are modelled on the shape of published MMP contracts — late delivery, retransmission, identifier loss, attribution
disagreement. They are **not** an integration with AppsFlyer, Gamesight, Adjust, Singular
or any other vendor, and nothing here has ever talked to one. What the project
demonstrates is handling those contracts' failure modes.

**Scale.** Tens of millions of rows at `--scale 20`, measured. Not billions, and the
figures in this README are whatever the last run actually produced.

**Specified, not built.** `tableau/dashboard_spec.md` is a complete build spec for the
Tableau workbook — every sheet, shelf, field and caption, all referencing columns that
exist in the exported extracts. The workbook itself is not in this repo, because a
`.twbx` is a binary nobody can review in a diff. `scripts/export_tableau_extracts.py`
produces the four CSVs it reads. When a published workbook exists, its link goes here and
this paragraph changes.

**Not yet verified.** `orchestration/definitions.py` is written against the dagster-dbt
API but has not been executed. It is excluded from CI and from every claim made here
until `dagster dev` has run it.

<!-- STATS:START -->
**Last `dbt build`** — target `duckdb`, dbt 1.8.7, 2026-12-04T06:10:39.502671Z

- `PASS=655` of 655 nodes, `FAIL=0`, `WARN=0`, `SKIP=0`
- 79 models, 569 tests, 7 seeds, 220s wall clock
- lint: 79 models, 28 singular tests, DAG depth 11, 0 problems

**Generated feeds** — scale 4.0, seed 42, 10,822,555 rows total

| feed | rows |
|---|---:|
| `ads_advertisers` | 24 |
| `ads_campaigns` | 60 |
| `ads_creatives` | 187 |
| `ads_device_identities` | 3,960 |
| `ads_requests` | 1,205,908 |
| `ads_auction_bids` | 6,256,564 |
| `ads_impressions` | 1,099,992 |
| `ads_clicks` | 15,241 |
| `ads_conversions` | 3,098 |
| `ads_quest_progress` | 2,236,821 |
| `ads_mmp_postbacks` | 700 |

- generated-data checks: 43 run, 0 failed
- quality gate: **PASS** (0 errors, 3 warnings)

<sub>Block written by `scripts/update_readme_stats.py` at 2026-12-04 06:10 UTC. No number here is typed by hand.</sub>
<!-- STATS:END -->

---

## Running it

### Local, on DuckDB

```bash
pip install -r requirements.txt

python generate_events.py                      # engagement seeds (committed; optional)
python generate_ads_events.py --scale 4        # ad feeds -> data/ads/
python generate_game_intel.py --seed 42        # market feed -> data/game_intel/
python scripts/validate_generated_data.py      # check the feeds before building
python scripts/validate_game_intel.py          # check the market feed and its logic

dbt build --profiles-dir .                     # every model, seed and test

python scripts/validate_attribution.py         # derived attribution vs ground truth
python scripts/quality_gate.py                 # pipeline health gates
python scripts/detect_anomalies.py             # delivery anomalies
python scripts/export_tableau_extracts.py      # extracts -> tableau/extracts/
python scripts/update_readme_stats.py          # refresh the block above
```

`--scale 4` is a few minutes end to end. `--scale 20` gives tens of millions of rows for
a volume run; see `docs/06_bigquery_runbook.md` for what that costs on BigQuery's free
tier.

### On BigQuery

```bash
gcloud auth application-default login
export BIGQUERY_PROJECT=your-project-id

python generate_ads_events.py --scale 4
python generate_game_intel.py --seed 42
./scripts/load_bigquery.sh                     # explicit schemas from schemas/*.json
dbt build --profiles-dir . --target bigquery
```

Full walkthrough, cost estimates and the free-tier limits in
`docs/06_bigquery_runbook.md`.

---

## Layout

```
models/
  staging/            6 engagement + 9 ad + 2 market feeds, typed and renamed, no business logic
  intermediate/       sessionization, deduplication, click validation, as-of aggregates,
                      attribution candidates and ranking
  marts/
    core/             dim_users, dim_servers, fct_events, fct_game_sessions
    metrics/          fct_user_engagement_daily, mart_server_health
    ads_core/         advertiser/campaign/creative/placement dims; request, bid,
                      impression, click, quest-completion, conversion,
                      attributed-conversion and postback facts
    ads_delivery/     hourly and daily delivery, campaign performance, rewarded-quest
                      funnel, budget pacing, auction landscape by advertiser tier
    ads_measurement/  parity, partner health, window sensitivity, multi-touch, pipeline health
    ads_ml/           ranking features, labels, training set, feature health, skew
    ads_identity/     device-to-person graph, resolution coverage, attribution impact
    game_intel/       third-party market estimates, entity-resolution coverage, engagement
                      against market, ad reach by game, feed reportability
macros/               cross-warehouse helpers: ads_raw, game_intel_raw, safe_div, pctl,
                      decimal6, normalize_game_name
tests/                singular tests asserting cross-model invariants
scripts/              generation checks, lint, quality gate, anomaly detection,
                      attribution validation, BigQuery loader
schemas/              BigQuery JSON schema per feed: the data contract, committed
tableau/              extract hand-off and the dashboard build spec
orchestration/        Dagster asset graph (not yet verified)
docs/                 metric definitions, attribution spec, ML spec, quality and SLA,
                      BigQuery runbook, model walkthrough, identity spec, market feed spec
```

---

## Documentation

| Document | What is in it |
|---|---|
| `docs/01_metric_definitions.md` | Engagement metrics: grain, logic, edge cases |
| `docs/02_roadmap.md` | Status and what comes next |
| `docs/03_attribution_spec.md` | Windows, priority rules, multi-touch, parity, and what attribution cannot answer |
| `docs/04_rewarded_quest_spec.md` | Reward rules per format, milestones, auction versus reserved inventory |
| `docs/05_ml_feature_spec.md` | Every feature, its as-of rule, label maturity, splitting |
| `docs/06_data_quality_and_sla.md` | Every check and threshold, and why each number was chosen |
| `docs/07_bigquery_runbook.md` | Running on BigQuery, free-tier cost, partitioning |
| `docs/08_model_walkthrough.md` | Every model in dependency order, plus the ten questions to answer cold |
| `docs/09_identity_spec.md` | Device-to-person resolution, the confidence floor, and why precision beats coverage |
