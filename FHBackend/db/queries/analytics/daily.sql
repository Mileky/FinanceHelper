-- name: RegisterDaily :execrows
INSERT INTO daily_reconciliation_runs(event_id,slot_at)
SELECT s.event_id,s.slot FROM scheduler_occurrences s WHERE s.event_id=$1 AND s.job='daily'
ON CONFLICT (event_id) DO NOTHING;

-- name: EnqueueDailyMonths :exec
INSERT INTO daily_reconciliation_months(event_id,owner_id,year_month)
SELECT sqlc.arg(event_id)::uuid,k.owner_id,k.year_month
FROM (SELECT owner_id,year_month FROM analytics_source_months
      UNION SELECT owner_id,year_month FROM analytics_months) k
ORDER BY k.owner_id,k.year_month;

-- name: StartDaily :one
UPDATE daily_reconciliation_runs SET attempts=attempts+1, last_attempt_at=clock_timestamp(),last_error=NULL
WHERE event_id=$1 AND completed_at IS NULL RETURNING attempts;

-- name: NextDailyMonth :one
SELECT owner_id,year_month FROM daily_reconciliation_months
WHERE event_id=$1 AND completed_at IS NULL
ORDER BY attempts,owner_id,year_month LIMIT 1 FOR UPDATE;

-- name: FinishDailyMonth :exec
UPDATE daily_reconciliation_months SET completed_at=clock_timestamp(),attempts=attempts+1,last_error=NULL
WHERE event_id=$1 AND owner_id=$2 AND year_month=$3;

-- name: FinishDaily :exec
UPDATE daily_reconciliation_runs SET completed_at=clock_timestamp(),last_error=NULL
WHERE event_id=$1 AND completed_at IS NULL;

-- name: FailDaily :exec
WITH failed AS (
    UPDATE daily_reconciliation_runs SET last_error=sqlc.arg(reason)::text
    WHERE daily_reconciliation_runs.event_id=sqlc.arg(event_id) AND daily_reconciliation_runs.attempts=sqlc.arg(attempts) AND daily_reconciliation_runs.completed_at IS NULL
    RETURNING daily_reconciliation_runs.event_id
)
UPDATE daily_reconciliation_months m SET last_error=sqlc.arg(reason)::text, attempts=m.attempts+1
FROM failed f WHERE m.event_id=f.event_id AND m.owner_id=sqlc.narg(owner_id)::uuid
    AND m.year_month=sqlc.narg(year_month)::date AND m.completed_at IS NULL;
