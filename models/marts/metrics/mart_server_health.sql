-- Server health at (server_id, week_start_date): activity, active members, and
-- week-over-week engagement growth.
--
-- Three decisions, all of which were the open questions on the earlier lifetime
-- version of this model:
--
--   * **Grain is weekly, not lifetime.** A lifetime rollup cannot answer the only
--     question anyone asks of a server-health table -- is this server growing or
--     dying -- because every number in it is cumulative and therefore monotonic.
--
--   * **An active server is one with at least one qualifying event in the week.**
--     Taken from int_user_activity_daily, which is the shared activity spine, so
--     "active" means the same thing here as it does for DAU. A server-local
--     definition would be the start of two numbers that disagree.
--
--   * **The engagement score is gone.** The previous version carried an
--     `engagement_score_v0` that weighted a voice session at five messages. That
--     weight was invented, and a composite score with an invented weight is worse
--     than no score: it looks authoritative, it cannot be reproduced from
--     anything, and it quietly decides which servers look healthy. The component
--     counts are published instead, and anyone who needs a composite can define
--     it where the weights are visible.
--
-- Churn is expressed as weeks_since_last_active rather than a boolean flag, for
-- the same reason the length buckets moved to vars: the line between dormant and
-- churned is a product judgement, and the raw distance lets the consumer draw it.

with weeks as (
    select distinct
        cast({{ dbt.date_trunc('week', 'activity_date') }} as date) as week_start_date
    from {{ ref('int_user_activity_daily') }}
),

servers as (
    select * from {{ ref('dim_servers') }}
),

-- Server-attributable activity. Messages and voice sessions carry a server_id;
-- game sessions do not, so they are deliberately absent here rather than
-- attributed to a server they cannot be traced to.
messages_weekly as (
    select
        server_id,
        cast({{ dbt.date_trunc('week', 'sent_date') }} as date) as week_start_date,
        count(*)                        as messages,
        count(distinct user_id)         as messaging_users
    from {{ ref('stg_messages') }}
    group by 1, 2
),

voice_weekly as (
    select
        server_id,
        cast({{ dbt.date_trunc('week', 'started_date') }} as date) as week_start_date,
        count(*)                        as voice_sessions,
        count(distinct user_id)         as voice_users
    from {{ ref('stg_voice_sessions') }}
    group by 1, 2
),

joins_weekly as (
    select
        server_id,
        cast({{ dbt.date_trunc('week', 'joined_date') }} as date) as week_start_date,
        count(*)                        as members_joined
    from {{ ref('stg_server_joins') }}
    group by 1, 2
),

-- Every server appears in every week, including weeks with no activity at all.
-- A missing row and a zero row mean different things to a growth calculation,
-- and leaving the gap would make a dead week look like a missing week.
spine as (
    select
        s.server_id,
        s.category,
        s.member_count,
        w.week_start_date
    from servers s
    cross join weeks w
),

weekly as (
    select
        sp.server_id,
        sp.category,
        sp.member_count,
        sp.week_start_date,
        coalesce(m.messages, 0)         as messages,
        coalesce(m.messaging_users, 0)  as messaging_users,
        coalesce(v.voice_sessions, 0)   as voice_sessions,
        coalesce(v.voice_users, 0)      as voice_users,
        coalesce(j.members_joined, 0)   as members_joined
    from spine sp
    left join messages_weekly m
        on sp.server_id = m.server_id and sp.week_start_date = m.week_start_date
    left join voice_weekly v
        on sp.server_id = v.server_id and sp.week_start_date = v.week_start_date
    left join joins_weekly j
        on sp.server_id = j.server_id and sp.week_start_date = j.week_start_date
),

with_history as (
    select
        *,
        messages + voice_sessions as activity_events,
        lag(messages + voice_sessions) over (
            partition by server_id order by week_start_date
        ) as prior_week_activity_events,
        max(case when messages + voice_sessions > 0 then week_start_date end) over (
            partition by server_id
            order by week_start_date
            rows between unbounded preceding and current row
        ) as last_active_week_start_date
    from weekly
)

select
    server_id,
    category,
    member_count,
    week_start_date,

    messages,
    messaging_users,
    voice_sessions,
    voice_users,
    members_joined,
    activity_events,
    activity_events > 0 as is_active_week,

    prior_week_activity_events,
    -- Null, not zero, in a server's first observed week and whenever the prior
    -- week had no activity: growth from a zero base is undefined, and reporting
    -- it as a number invites someone to average it.
    case
        when prior_week_activity_events is null or prior_week_activity_events = 0
            then null
        else {{ safe_div(
                'cast(activity_events - prior_week_activity_events as ' ~ decimal6() ~ ')',
                'cast(prior_week_activity_events as ' ~ decimal6() ~ ')') }} * 100
    end as activity_wow_growth_pct,

    last_active_week_start_date,
    case
        when last_active_week_start_date is null then null
        else {{ dbt.datediff('last_active_week_start_date', 'week_start_date', 'week') }}
    end as weeks_since_last_active
from with_history
