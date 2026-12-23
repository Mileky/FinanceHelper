-- name: EnqueueHourly :exec
WITH calendar_owners AS (
    SELECT r.owner_id FROM recurrence_rules r WHERE r.status='ACTIVE' AND NOT EXISTS (
        SELECT 1 FROM recurrence_rules n WHERE n.owner_id=r.owner_id AND n.id=r.id AND n.version>r.version
    )
    UNION
    SELECT o.owner_id FROM scheduled_occurrences o
    WHERE o.kind<>'FORECAST' AND o.superseded_at IS NULL
      AND o.status_override IS NULL AND o.paid_amount<o.planned_amount
), targets AS (
    SELECT c.owner_id, 'CALENDAR'::text AS kind, NULL::date AS year_month FROM calendar_owners c
    UNION ALL
    SELECT b.owner_id, 'BUDGET', b.year_month FROM monthly_budgets b
    WHERE EXISTS (SELECT 1 FROM budget_versions v WHERE v.owner_id=b.owner_id
        AND v.budget_id=b.id AND v.status='APPROVED')
)
INSERT INTO scheduler_hourly_jobs(slot_id,owner_id,kind,year_month,run_at)
SELECT s.id,t.owner_id,t.kind,t.year_month,sqlc.arg(run_at)::timestamptz
FROM scheduler_slots s CROSS JOIN targets t JOIN users u ON u.id=t.owner_id
WHERE s.job='hourly' AND s.slot_at=sqlc.arg(slot_at)::timestamptz
FOR KEY SHARE OF u;

-- name: PassStarted :one
SELECT clock_timestamp()::timestamptz AS cutoff;

-- name: MarkInterruptedHourly :exec
WITH abandoned AS (
    SELECT id FROM scheduler_hourly_jobs
    WHERE completed_at IS NULL AND last_error IS NULL
      AND last_attempt_at <= sqlc.arg(cutoff)::timestamptz - interval '1 minute'
    FOR UPDATE SKIP LOCKED
)
UPDATE scheduler_hourly_jobs j SET last_error='INTERRUPTED'
FROM abandoned a WHERE j.id=a.id;

-- name: ClaimHourly :one
WITH picked AS (
    SELECT j.id FROM scheduler_hourly_jobs j
    WHERE j.completed_at IS NULL AND j.created_at <= sqlc.arg(cutoff)::timestamptz
      AND (j.attempts=0 OR (j.last_attempt_at < sqlc.arg(cutoff) AND
          (sqlc.arg(manual)::boolean OR (j.attempts<5 AND
            j.last_attempt_at + make_interval(mins => 1 << least(j.attempts-1,3)) <= sqlc.arg(cutoff)))))
    ORDER BY coalesce(j.last_attempt_at,j.created_at),j.id
    LIMIT 1 FOR UPDATE SKIP LOCKED
)
UPDATE scheduler_hourly_jobs j SET attempts=j.attempts+1,
    last_attempt_at=clock_timestamp(),last_error=NULL
FROM picked p WHERE j.id=p.id
RETURNING j.id,j.attempts;

-- name: LockHourly :one
SELECT j.owner_id,j.kind,j.year_month,j.run_at
FROM scheduler_hourly_jobs j
WHERE j.id=$1 AND j.attempts=$2 AND j.completed_at IS NULL AND j.last_error IS NULL
FOR UPDATE;

-- name: CompleteHourly :exec
UPDATE scheduler_hourly_jobs SET completed_at=clock_timestamp() WHERE id=$1;

-- name: FailHourly :exec
UPDATE scheduler_hourly_jobs SET last_error=$3
WHERE id=$1 AND attempts=$2 AND completed_at IS NULL AND last_error IS NULL;
