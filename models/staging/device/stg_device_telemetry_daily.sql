with source as (
    select * from {{ device_raw('device_telemetry_daily') }}
)

-- device x day x app category. Foreground minutes only: time a window was on
-- screen and focused, not time a process was resident. The distinction matters
-- because a background updater would otherwise make every device look like a
-- heavy user of whatever it updates.
select
    cast(device_id as string)               as device_id,
    cast(activity_date as date)             as activity_date,
    lower(cast(app_category as string))     as app_category,
    cast(foreground_minutes as double)      as foreground_minutes,
    cast(session_count as int)              as session_count
from source
