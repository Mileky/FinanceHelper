-- name: LockScheduler :exec
SELECT pg_advisory_xact_lock(1179149395, 1);

-- name: HasSlot :one
SELECT EXISTS (
    SELECT 1 FROM scheduler_slots s
    WHERE s.job = sqlc.arg(job)::text AND s.slot_at = sqlc.arg(slot_at)::timestamptz
);

-- name: ScheduleSlot :execrows
WITH created AS (
    INSERT INTO scheduler_slots (job, slot_at)
    VALUES (sqlc.arg(job)::text, sqlc.arg(slot_at)::timestamptz)
    ON CONFLICT (job, slot_at) DO NOTHING
    RETURNING id, job, slot_at
)
INSERT INTO outbox_events (event_type, aggregate_id, correlation_id, payload)
SELECT 'scheduler.tick', c.id, gen_random_uuid(),
       jsonb_build_object('job', c.job, 'slot', to_char(c.slot_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS"Z"'))
FROM created c;

-- name: EmitDebtReminders :exec
WITH candidates AS (
    SELECT o.owner_id, o.id,
           CASE WHEN o.due_date < (sqlc.arg(at_time)::timestamptz AT TIME ZONE o.timezone)::date
                THEN 'debts.installment.overdue' ELSE 'debts.installment.upcoming' END AS event_type
    FROM scheduled_occurrences o LEFT JOIN notification_settings prefs ON prefs.owner_id=o.owner_id
    WHERE o.owner_id=sqlc.arg(owner_id)::uuid AND o.kind='DEBT' AND o.superseded_at IS NULL AND o.status_override IS NULL AND o.paid_amount<o.planned_amount
      AND o.due_date <> (sqlc.arg(at_time)::timestamptz AT TIME ZONE o.timezone)::date
      AND o.due_date <= (sqlc.arg(at_time)::timestamptz AT TIME ZONE o.timezone)::date + coalesce(prefs.lead_days,sqlc.arg(lead_days)::int)
    ORDER BY o.owner_id, o.due_date, o.id FOR UPDATE OF o
)
INSERT INTO outbox_events(event_type,aggregate_id,owner_id,correlation_id,payload)
SELECT c.event_type,c.id,c.owner_id,gen_random_uuid(),'{}'::jsonb
FROM candidates c
WHERE NOT EXISTS (SELECT 1 FROM outbox_events e WHERE e.event_type=c.event_type AND e.aggregate_id=c.id)
ON CONFLICT DO NOTHING;
