-- Segment x day: how large the addressable audience is, how much of it the network
-- actually reached, and how often.
--
-- Addressable and reached are counted from different populations on purpose.
-- Addressable is every device in the segment, whether or not an ad was served to
-- it. Reached is the subset that saw at least one impression that day. Reporting
-- only the second makes a sold-out segment and an unsold one look identical, which
-- is precisely the number a media planner needs to tell apart.

with membership as (
    select * from {{ ref('fct_device_segment_membership') }}
),

primary_device as (
    select * from {{ ref('int_user_primary_device') }}
),

impressions as (
    select
        i.impressed_date,
        d.primary_device_id as device_id,
        i.impression_id,
        i.total_spend_usd
    from {{ ref('fct_ad_impressions') }} i
    join primary_device d on d.user_id = i.user_id
),

addressable as (
    select
        segment_key,
        segment_name,
        segment_family,
        count(distinct device_id) as addressable_devices
    from membership
    group by 1, 2, 3
),

reached as (
    select
        m.segment_key,
        i.impressed_date                    as activity_date,
        count(distinct i.device_id)         as reached_devices,
        count(*)                            as impressions,
        sum(i.total_spend_usd)              as revenue_usd
    from impressions i
    join membership m on m.device_id = i.device_id
    group by 1, 2
)

select
    r.activity_date,
    a.segment_key,
    a.segment_name,
    a.segment_family,
    a.addressable_devices,
    r.reached_devices,
    r.impressions,
    round(r.revenue_usd, 2)                                     as revenue_usd,
    round(r.reached_devices * 100.0 / nullif(a.addressable_devices, 0), 2)
                                                                as reach_pct,
    round(r.impressions * 1.0 / nullif(r.reached_devices, 0), 2) as avg_frequency,
    round(r.revenue_usd * 1000.0 / nullif(r.impressions, 0), 4)  as ecpm_usd
from reached r
join addressable a on a.segment_key = r.segment_key
