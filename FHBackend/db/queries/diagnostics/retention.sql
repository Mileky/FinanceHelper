-- name: RetireJobDetails :one
WITH hourly AS MATERIALIZED (
    SELECT j.id FROM scheduler_hourly_jobs j
    WHERE j.completed_at <= transaction_timestamp()-interval '720 hours'
        AND NOT EXISTS (SELECT FROM scheduler_hourly_jobs p
                        WHERE p.slot_id=j.slot_id AND p.completed_at IS NULL)
    ORDER BY j.completed_at,j.id LIMIT 200
), daily AS MATERIALIZED (
    SELECT m.event_id,m.owner_id,m.year_month FROM daily_reconciliation_months m
    JOIN daily_reconciliation_runs r USING (event_id)
    WHERE m.completed_at <= transaction_timestamp()-interval '720 hours'
        AND r.completed_at <= transaction_timestamp()-interval '720 hours'
    ORDER BY m.completed_at,m.event_id,m.owner_id,m.year_month LIMIT 200
), removed_hourly AS (
    DELETE FROM scheduler_hourly_jobs h USING hourly
    WHERE sqlc.arg(execute_cleanup)::boolean AND h.id=hourly.id AND h.completed_at IS NOT NULL
    RETURNING h.id
), removed_daily AS (
    DELETE FROM daily_reconciliation_months m USING daily
    WHERE sqlc.arg(execute_cleanup)::boolean AND (m.event_id,m.owner_id,m.year_month) =
        (daily.event_id,daily.owner_id,daily.year_month) AND m.completed_at IS NOT NULL
    RETURNING m.event_id
)
SELECT (SELECT count(*) FROM hourly)::bigint AS eligible_hourly,
       (SELECT count(*) FROM daily)::bigint AS eligible_daily,
       (SELECT count(*) FROM removed_hourly)::bigint AS removed_hourly,
       (SELECT count(*) FROM removed_daily)::bigint AS removed_daily;
