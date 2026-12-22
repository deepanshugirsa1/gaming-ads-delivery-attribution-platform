-- Device class x day: what the hardware fleet itself earns.
--
-- Reported by form factor and tier rather than by segment, because the inventory
-- question and the audience question are different. A premium laptop and a
-- mainstream tablet can sit in the same behavioural segment and still monetize
-- at different rates, and an inventory planner needs that split to decide where
-- new placements are worth building.
--
-- Non-consented devices are included here and only here. They are ad-eligible,
-- they generate revenue, and excluding them would under-report what the fleet
-- earns. They simply carry no behavioural segment, which the consented_devices
-- column makes visible rather than hiding.

with profiles as (
    select * from {{ ref('int_device_audience_profile') }}
),

primary_device as (
    select * from {{ ref('int_user_primary_device') }}
),

impressions as (
    select
        i.impressed_date,
        d.primary_device_id as device_id,
        i.impression_id,
        i.is_clicked,
        i.total_spend_usd
    from {{ ref('fct_ad_impressions') }} i
    join primary_device d on d.user_id = i.user_id
),

fleet as (
    select
        form_factor,
        tier,
        count(*)                                                       as fleet_devices,
        sum(case when has_telemetry_consent then 1 else 0 end)          as consented_devices
    from profiles
    group by 1, 2
),

earned as (
    select
        p.form_factor,
        p.tier,
        i.impressed_date                as activity_date,
        count(*)                        as impressions,
        count(distinct i.device_id)     as monetized_devices,
        sum(case when i.is_clicked then 1 else 0 end) as clicks,
        sum(i.total_spend_usd)          as revenue_usd
    from impressions i
    join profiles p on p.device_id = i.device_id
    group by 1, 2, 3
)

select
    e.activity_date,
    e.form_factor,
    e.tier,
    f.fleet_devices,
    f.consented_devices,
    e.monetized_devices,
    e.impressions,
    e.clicks,
    round(e.revenue_usd, 2)                                            as revenue_usd,
    round(e.revenue_usd * 1000.0 / nullif(e.impressions, 0), 4)        as ecpm_usd,
    round(e.revenue_usd / nullif(e.monetized_devices, 0), 4)           as revenue_per_device_usd,
    round(f.consented_devices * 100.0 / nullif(f.fleet_devices, 0), 2) as consent_rate_pct
from earned e
join fleet f
  on f.form_factor = e.form_factor
 and f.tier        = e.tier
