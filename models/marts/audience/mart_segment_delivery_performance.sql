-- Segment x campaign: what each audience was worth to each advertiser.
--
-- This is the join the whole extension exists for. Delivery and revenue live on
-- the ad side, behaviour and hardware live on the device side, and until they meet
-- a device-resident network cannot answer the only question an advertiser asks:
-- which audience converted, and at what cost.
--
-- Conversions are counted from attributed conversions, so the attribution window
-- and the identity rules that produced them apply here unchanged. A conversion
-- that attribution declined to credit is not quietly credited to a segment.

with membership as (
    select * from {{ ref('fct_device_segment_membership') }}
),

primary_device as (
    select * from {{ ref('int_user_primary_device') }}
),

impressions as (
    select
        i.campaign_id,
        i.advertiser_id,
        i.impressed_date,
        d.primary_device_id as device_id,
        i.impression_id,
        i.is_clicked,
        i.total_spend_usd
    from {{ ref('fct_ad_impressions') }} i
    join primary_device d on d.user_id = i.user_id
),

conversions as (
    select
        c.attributed_campaign_id as campaign_id,
        c.converted_date,
        d.primary_device_id      as device_id,
        c.conversion_id,
        c.conversion_value_usd
    from {{ ref('fct_attributed_conversions') }} c
    join primary_device d on d.user_id = c.user_id
    where c.is_attributed
),

delivery as (
    select
        i.impressed_date            as activity_date,
        i.campaign_id,
        i.advertiser_id,
        m.segment_key,
        m.segment_name,
        m.segment_family,
        count(*)                                as impressions,
        count(distinct i.device_id)             as reached_devices,
        sum(case when i.is_clicked then 1 else 0 end) as clicks,
        sum(i.total_spend_usd)                  as revenue_usd
    from impressions i
    join membership m on m.device_id = i.device_id
    group by 1, 2, 3, 4, 5, 6
),

converted as (
    select
        c.converted_date as activity_date,
        c.campaign_id,
        m.segment_key,
        count(*)                        as attributed_conversions,
        sum(c.conversion_value_usd)     as conversion_value_usd
    from conversions c
    join membership m on m.device_id = c.device_id
    group by 1, 2, 3
)

select
    d.activity_date,
    d.campaign_id,
    cm.campaign_name,
    d.advertiser_id,
    cm.vertical,
    cm.objective,
    d.segment_key,
    d.segment_name,
    d.segment_family,
    d.impressions,
    d.reached_devices,
    d.clicks,
    round(d.revenue_usd, 2)                                          as revenue_usd,
    coalesce(cv.attributed_conversions, 0)                           as attributed_conversions,
    round(coalesce(cv.conversion_value_usd, 0), 2)                   as conversion_value_usd,
    round(d.clicks * 100.0 / nullif(d.impressions, 0), 3)            as ctr_pct,
    round(d.revenue_usd * 1000.0 / nullif(d.impressions, 0), 4)      as ecpm_usd,
    round(d.revenue_usd / nullif(cv.attributed_conversions, 0), 2)   as cost_per_acquisition_usd,
    round(coalesce(cv.conversion_value_usd, 0) / nullif(d.revenue_usd, 0), 3)
                                                                     as return_on_ad_spend
from delivery d
left join converted cv
       on cv.activity_date = d.activity_date
      and cv.campaign_id   = d.campaign_id
      and cv.segment_key   = d.segment_key
left join {{ ref('dim_campaigns') }} cm on cm.campaign_id = d.campaign_id
