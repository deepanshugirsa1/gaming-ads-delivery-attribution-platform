# Audience segmentation and device monetization

What this layer answers: *which audiences does the device fleet contain, how much
of each one did we reach, and what was each worth to an advertiser.*

Everything before this layer describes the ad system. This layer describes the
inventory the ad system runs on, and then joins the two.

## The shape

```
device_profiles ─┐
                 ├─ stg_device_* ─ int_device_audience_profile ─┐
device_telemetry─┘                 int_device_category_affinity ─┤
                                                                 ├─ fct_device_segment_membership
                        audience_segment_rules (seed) ─ dim_audience_segments ─┘
                                                                 │
   fct_ad_impressions ─ int_user_primary_device ─────────────────┼─ mart_audience_reach_daily
   fct_attributed_conversions ───────────────────────────────────┼─ mart_segment_delivery_performance
                                                                 └─ mart_device_monetization_daily
```

## Consent is a gate, not a filter

A device whose owner has not consented to telemetry collection is **ad-eligible
and segmentation-ineligible**. Both halves matter:

- It still appears in `mart_device_monetization_daily`. It is real inventory and
  it earns real revenue; excluding it would under-report what the fleet is worth.
- It never appears in `fct_device_segment_membership`. Behaviour was not collected
  with permission, so it cannot be used for targeting.

The gate is applied once, in `int_device_audience_profile.is_segmentation_eligible`,
and **before** either rule family is evaluated. That ordering is deliberate. A
hardware segment ("premium laptops with 16GB or more") needs no behavioural data
to evaluate, so it is exactly the rule that would quietly pick up non-consented
devices if the consent check lived inside the behavioural branch.

`tests/assert_no_unconsented_devices_in_segments.sql` asserts this against the
published mart rather than against an intermediate model, because what matters is
the state of the table an advertiser can buy from. A refactor that moves the
filter, or a third rule family that forgets it, fails the build.

## Eligibility is consent AND evidence

Consent alone is not enough. A device needs at least `audience_min_active_days`
observed active days before it can enter any segment. Without a floor, one busy
afternoon places a device in a segment that is then sold as a durable interest:
the reach number is arithmetically honest and the audience is not.

## Why the trailing window is anchored to the data

`int_device_category_affinity` measures the trailing
`audience_affinity_window_days` against the **newest telemetry date in the feed**,
not against `current_date`. The dataset is historical. A clock-based window
reports an empty audience on every run after generation day, and the first person
to notice would be whoever shipped a campaign against zero reach.

## Segment rules live in a seed

`seeds/audience_segment_rules.csv`. Adding a segment is a data change reviewed in
a pull request, not a model change. Two families are supported:

| Family | Tests | Example |
|---|---|---|
| `behavioural` | minutes and active days in one app category | at least 180 foreground minutes of video across at least 8 active days |
| `hardware` | form factor, tier, memory floor | premium laptop with 16GB or more |

`dim_audience_segments.segment_definition` renders the rule in words. The first
question an advertiser asks about a segment is "what counts as one", and the
answer should come out of the warehouse rather than out of a slide.

## The device-to-user collapse, and what it costs

Impressions in this dataset are logged against `user_id`; telemetry is logged
against `device_id`. `int_user_primary_device` picks one device per resolved user
— most observed sessions, `device_id` as a stable tiebreaker — so that a user with
three devices does not multiply every impression by three.

**The honest limitation:** on a genuinely device-resident ad network the
impression would carry `device_id` natively and this collapse would not exist. It
is a property of this dataset, and it means segment-level delivery under-counts
multi-device households. `tests/assert_segment_reach_not_above_addressable.sql`
proves the collapse is still in place: if it were removed, reached devices would
exceed the addressable segment and every reach percentage would pass 100%.

## Addressable and reached are different populations

`mart_audience_reach_daily` reports both. Addressable is every device in the
segment, sold or not. Reached is the subset that saw at least one impression that
day. A table that reports only the second makes a sold-out segment and an unsold
one look identical, which is the one distinction a media planner needs.

## What is modelled and what is not

Modelled: hardware class, OS build, market, foreground minutes by app category,
consent, segment membership, reach, frequency, eCPM, CPA and ROAS by segment.

Not modelled, and not claimed: cross-device graphs beyond the existing identity
layer, look-alike expansion, frequency capping enforcement, real-time segment
activation to an SSP, and any form of consent *collection* — this layer reads a
consent flag, it does not manage the consent lifecycle.
