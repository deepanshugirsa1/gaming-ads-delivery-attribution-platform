-- device x segment. One row per device that qualifies for a segment.
--
-- Two rule families are evaluated here against the same eligibility gate:
--
--   behavioural  a minutes-and-days threshold on one app category
--   hardware     a form factor, tier and memory floor
--
-- The gate is int_device_audience_profile.is_segmentation_eligible, which is
-- consent AND observed activity. It is applied once, to both families, before any
-- rule is tested. That ordering is the whole control: a hardware segment needs no
-- behavioural data to evaluate, so it is exactly the rule that would quietly pick
-- up non-consented devices if consent were filtered inside the behavioural branch.
-- tests/assert_no_unconsented_devices_in_segments.sql asserts it stayed that way.

with eligible as (
    select *
    from {{ ref('int_device_audience_profile') }}
    where is_segmentation_eligible
),

affinity as (
    select * from {{ ref('int_device_category_affinity') }}
),

segments as (
    select * from {{ ref('dim_audience_segments') }}
),

behavioural as (
    select
        e.device_id,
        s.segment_key,
        s.segment_name,
        s.segment_family,
        a.foreground_minutes_window  as qualifying_minutes,
        a.active_days_window         as qualifying_active_days
    from eligible e
    join segments s
      on s.segment_family = 'behavioural'
    join affinity a
      on a.device_id = e.device_id
     and a.app_category = s.app_category
    where a.foreground_minutes_window >= s.min_minutes_window
      and a.active_days_window        >= s.min_active_days
),

hardware as (
    select
        e.device_id,
        s.segment_key,
        s.segment_name,
        s.segment_family,
        e.total_foreground_minutes_window as qualifying_minutes,
        e.active_days_window              as qualifying_active_days
    from eligible e
    join segments s
      on s.segment_family = 'hardware'
    where (s.required_form_factor is null or e.form_factor = s.required_form_factor)
      and (s.required_tier         is null or e.tier        = s.required_tier)
      and e.memory_gb        >= s.min_memory_gb
      and e.active_days_window >= s.min_active_days
),

unioned as (
    select * from behavioural
    union all
    select * from hardware
)

select
    u.device_id,
    u.segment_key,
    u.segment_name,
    u.segment_family,
    u.qualifying_minutes,
    u.qualifying_active_days,
    p.form_factor,
    p.tier,
    p.country,
    p.resolved_user_id,
    p.has_resolved_owner
from unioned u
join eligible p on p.device_id = u.device_id
