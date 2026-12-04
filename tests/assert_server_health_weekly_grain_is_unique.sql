-- One row per server per week.
--
-- The grain changed from lifetime to weekly, and the cross join that puts every
-- server in every week is exactly the construct that produces duplicates if the
-- week spine ever stops being distinct. The unique test that used to sit on
-- server_id alone would no longer catch it, so it is asserted on the real grain
-- here instead.

select
    server_id,
    week_start_date,
    count(*) as rows_at_grain
from {{ ref('mart_server_health') }}
group by 1, 2
having count(*) > 1
