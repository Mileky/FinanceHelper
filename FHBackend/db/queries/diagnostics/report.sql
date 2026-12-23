-- name: RecordDelivery :exec
INSERT INTO async_delivery_stats(component,outcome,count,duration_ms)
VALUES ($1,$2,1,$3)
ON CONFLICT(component,outcome) DO UPDATE SET
    count=async_delivery_stats.count+1,
    duration_ms=async_delivery_stats.duration_ms+excluded.duration_ms,
    last_seen_at=clock_timestamp();

-- name: DeliveryCounters :many
SELECT component,outcome,count,duration_ms FROM async_delivery_stats ORDER BY component,outcome;

-- name: DeliveryStatus :one
SELECT count(*) FILTER (WHERE published_at IS NULL AND failed_at IS NULL) AS pending,
       count(*) FILTER (WHERE locked_until>clock_timestamp()) AS leased,
       count(*) FILTER (WHERE failed_at IS NOT NULL) AS failed,
       count(*) FILTER (WHERE published_at IS NOT NULL) AS published,
       count(*) FILTER (WHERE locked_until<=clock_timestamp()) AS expired_leases,
       greatest(0,extract(epoch FROM clock_timestamp()-min(occurred_at)
           FILTER (WHERE published_at IS NULL AND failed_at IS NULL)))::bigint AS oldest_seconds,
       (SELECT count(*) FROM processed_inbox_events)::bigint AS inbox,
       (SELECT count(*) FROM analytics_months WHERE source_version<>projection_version OR failed)::bigint AS stale_months,
       (SELECT count(*) FROM analytics_months WHERE failed)::bigint AS failed_months,
       (SELECT count(*) FROM analytics_months WHERE refresh_until<=clock_timestamp())::bigint AS expired_refreshes,
       (SELECT count(*) FROM scheduler_hourly_jobs WHERE completed_at IS NULL)::bigint AS hourly_pending,
       (SELECT count(*) FROM scheduler_hourly_jobs WHERE completed_at IS NULL AND last_error IS NOT NULL)::bigint AS hourly_failed,
       (SELECT count(*) FROM daily_reconciliation_runs WHERE completed_at IS NULL)::bigint AS daily_pending,
       (SELECT count(*) FROM daily_reconciliation_runs WHERE completed_at IS NULL AND last_error IS NOT NULL)::bigint AS daily_failed,
       (SELECT count(*) FROM daily_reconciliation_months WHERE completed_at IS NULL)::bigint AS daily_months_pending,
       (SELECT count(*) FROM async_replay_audit WHERE completed_at IS NULL)::bigint AS uncertain_replays
FROM outbox_events;

-- name: Unprocessed :many
SELECT pending.consumer::text AS consumer, count(*) AS waiting,
       greatest(0,extract(epoch FROM clock_timestamp()-min(pending.published_at)))::bigint AS oldest_seconds
FROM (
    SELECT event_id, published_at,
           CASE event_type
               WHEN 'scheduler.tick' THEN 'scheduler'
               WHEN 'ml.forecast.requested' THEN 'ml-jobs'
               WHEN 'imports.batch.confirmed' THEN 'imports'
               WHEN 'imports.batch.enrich' THEN 'imports'
               WHEN 'calendar.occurrence.due' THEN 'notifications'
               WHEN 'debts.installment.upcoming' THEN 'notifications'
               WHEN 'debts.installment.overdue' THEN 'notifications'
               WHEN 'calendar.occurrence.matched' THEN 'notifications'
               WHEN 'budget.threshold.changed' THEN 'notifications'
               WHEN 'planning.allocation.reduced' THEN 'notifications'
               ELSE 'analytics'
           END AS consumer
    FROM outbox_events WHERE published_at IS NOT NULL
) pending
WHERE NOT EXISTS (SELECT 1 FROM processed_inbox_events i
                  WHERE i.consumer=pending.consumer AND i.event_id=pending.event_id)
   OR EXISTS (SELECT FROM daily_reconciliation_runs d
              WHERE d.event_id=pending.event_id AND d.completed_at IS NULL)
GROUP BY pending.consumer;

-- name: CheckAsyncData :one
SELECT (EXISTS (SELECT 1 FROM outbox_events e WHERE e.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM processed_inbox_events i WHERE i.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM scheduler_hourly_jobs h WHERE h.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM daily_reconciliation_months m WHERE m.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM notification_deadline_clocks n WHERE n.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM analytics_operations a WHERE a.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM analytics_ledger_facts f WHERE f.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM analytics_plan_approvals p WHERE p.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM analytics_debt_payments d WHERE d.owner_id=sqlc.arg(owner_id)::uuid))::boolean AS present;

-- name: ResetFailed :one
WITH reset AS (
    UPDATE outbox_events SET failed_at=NULL, last_error=NULL, attempts=0,
        available_at=clock_timestamp()
    WHERE event_id=sqlc.arg(event_id)::uuid AND failed_at IS NOT NULL AND published_at IS NULL
    RETURNING event_id
)
INSERT INTO async_replay_audit (actor,reason,action,queue,event_id,completed_at)
SELECT sqlc.arg(actor)::text,sqlc.arg(reason)::text,'reset_outbox','outbox',r.event_id,clock_timestamp()
FROM reset r RETURNING id;

-- name: BeginReplay :one
INSERT INTO async_replay_audit (actor,reason,action,queue,event_id)
VALUES ($1,$2,$3,$4,$5) RETURNING id;

-- name: FinishReplay :execrows
WITH resumed AS (
    UPDATE import_deliveries d SET phase='WAITING',changed_at=clock_timestamp()
    FROM async_replay_audit a
    WHERE a.id=$1 AND a.completed_at IS NULL AND a.action='replay' AND a.queue='imports'
        AND a.event_id=d.event_id AND d.phase='DEAD_LETTERED' AND d.changed_at<=a.requested_at
)
UPDATE async_replay_audit r SET completed_at=clock_timestamp() WHERE r.id=$1 AND r.completed_at IS NULL;

-- name: JobStates :many
SELECT 'import'::text AS job, status::text AS state, count(*) AS total
FROM import_rows GROUP BY status
UNION ALL
SELECT 'local_push'::text, state::text, count(*)
FROM push_delivery_attempts GROUP BY state
UNION ALL
SELECT 'hourly'::text, CASE WHEN completed_at IS NOT NULL THEN 'COMPLETED'
    WHEN last_error IS NOT NULL THEN 'FAILED' WHEN attempts=0 THEN 'QUEUED' ELSE 'RUNNING' END::text,
    count(*) FROM scheduler_hourly_jobs GROUP BY 2
UNION ALL
SELECT 'daily'::text, CASE WHEN completed_at IS NOT NULL THEN 'COMPLETED'
    WHEN last_error IS NOT NULL THEN 'FAILED' WHEN attempts=0 THEN 'QUEUED' ELSE 'RUNNING' END::text,
    count(*) FROM daily_reconciliation_runs GROUP BY 2
UNION ALL
SELECT 'daily_month'::text, CASE WHEN completed_at IS NOT NULL THEN 'COMPLETED'
    WHEN last_error IS NOT NULL THEN 'FAILED' ELSE 'QUEUED' END::text,
    count(*) FROM daily_reconciliation_months GROUP BY 2;
