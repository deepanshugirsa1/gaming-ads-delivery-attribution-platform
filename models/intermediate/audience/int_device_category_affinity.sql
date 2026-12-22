-- Trailing-window behaviour per device and app category.
--
-- The window is a var, not a literal, because "how long does a behaviour have to
-- persist before it is an interest" is a product judgement that an advertiser will
-- eventually argue about. Keeping it in dbt_project.yml makes changing it a
-- one-line diff with a visible blast radius rather than a find-and-replace.
--
-- The window is anchored to the newest telemetry date in the feed, not to
-- current_date. The dataset is historical; a clock-based window would report an
-- empty audience on every run after generation day, and the first person to notice
-- would be whoever shipped a campaign against zero reach.

{% set window_days = var('audience_affinity_window_days') %}

with telemetry as (
    select * from {{ ref('stg_device_telemetry_daily') }}
),

feed_end as (
    select max(activity_date) as last_activity_date from telemetry
),

windowed as (
    select t.*
    from telemetry t
    cross join feed_end f
    where t.activity_date > f.last_activity_date - {{ window_days }}
)

select
    device_id,
    app_category,
    sum(foreground_minutes)                     as foreground_minutes_window,
    sum(session_count)                          as sessions_window,
    count(distinct activity_date)               as active_days_window,
    max(activity_date)                          as last_active_date,
    {{ window_days }}                           as window_days
from windowed
group by 1, 2
