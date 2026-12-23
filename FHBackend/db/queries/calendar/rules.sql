-- name: LockRule :exec
SELECT pg_advisory_xact_lock(hashtextextended(sqlc.arg(rule_key)::text, 2));

-- name: Rule :one
SELECT * FROM recurrence_rules WHERE owner_id=$1 AND id=$2 ORDER BY version DESC LIMIT 1;

-- name: ListRules :many
SELECT r.* FROM recurrence_rules r
WHERE r.owner_id=sqlc.arg(owner_id) AND NOT EXISTS (
    SELECT 1 FROM recurrence_rules n WHERE n.owner_id=r.owner_id AND n.id=r.id AND n.version>r.version
)
    AND (sqlc.narg(after_id)::uuid IS NULL OR r.id>sqlc.narg(after_id))
    AND (sqlc.narg(rule_status)::text IS NULL OR r.status=sqlc.narg(rule_status))
    AND (sqlc.narg(direction)::text IS NULL OR r.direction=sqlc.narg(direction))
    AND (sqlc.narg(account_id)::uuid IS NULL OR r.account_id=sqlc.narg(account_id))
ORDER BY r.id LIMIT sqlc.arg(max_rows)::integer;

-- name: SaveRule :exec
INSERT INTO recurrence_rules(owner_id,id,version,effective_from,status,name,direction,frequency,
    interval_count,start_date,end_date,timezone,amount_mode,amount,account_id,system_code,user_category_id)
VALUES($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,$13,$14,$15,$16,$17);

-- name: LockRuleDates :exec
SELECT id FROM scheduled_occurrences
WHERE owner_id=$1 AND recurrence_rule_id=$2 AND due_date>=$3
    AND superseded_at IS NULL AND status_override IS NULL
ORDER BY due_date,id FOR NO KEY UPDATE;

-- name: SupersedeDates :exec
UPDATE scheduled_occurrences
SET superseded_at=CASE WHEN NOT sqlc.arg(cancelled)::boolean THEN clock_timestamp() END,
    status_override=CASE WHEN sqlc.arg(cancelled)::boolean THEN 'CANCELLED' END,
    revision=revision+1
WHERE owner_id=$1 AND recurrence_rule_id=$2 AND rule_version<$3 AND due_date>=$4
    AND superseded_at IS NULL AND paid_amount=0 AND status_override IS NULL;

-- name: AddDates :exec
INSERT INTO scheduled_occurrences(owner_id, recurrence_rule_id, rule_version, kind, direction, name,
    timezone, due_date, amount_mode, planned_amount, account_id, system_code, user_category_id)
SELECT r.owner_id, r.id, r.version, 'RECURRING', r.direction, r.name, r.timezone, d.due,
       r.amount_mode, r.amount, r.account_id, r.system_code, r.user_category_id
FROM recurrence_rules r CROSS JOIN unnest(sqlc.arg(dates)::date[]) AS d(due)
WHERE r.owner_id=sqlc.arg(owner_id) AND r.id=sqlc.arg(rule_id) AND r.version=sqlc.arg(rule_version)
    AND r.status='ACTIVE' AND d.due>=r.effective_from AND d.due>=r.start_date
    AND (r.end_date IS NULL OR d.due<=r.end_date)
    AND NOT EXISTS (SELECT 1 FROM recurrence_rules n WHERE n.owner_id=r.owner_id AND n.id=r.id AND n.version>r.version)
ORDER BY d.due
ON CONFLICT DO NOTHING;

-- name: Schedules :many
SELECT sqlc.embed(r), (
    SELECT max(o.due_date) FROM scheduled_occurrences o WHERE o.owner_id=r.owner_id
        AND o.recurrence_rule_id=r.id AND o.rule_version=r.version
)::date AS generated_through
FROM recurrence_rules r
WHERE r.owner_id=$1 AND r.status='ACTIVE' AND NOT EXISTS (
    SELECT 1 FROM recurrence_rules n WHERE n.owner_id=r.owner_id AND n.id=r.id AND n.version>r.version
)
ORDER BY r.owner_id, r.id;

-- name: EmitDue :exec
WITH due AS (
    SELECT o.owner_id,o.id FROM scheduled_occurrences o
    WHERE o.owner_id=sqlc.arg(owner_id)::uuid AND o.superseded_at IS NULL AND o.status_override IS NULL AND o.paid_amount<o.planned_amount
      AND o.kind<>'FORECAST' AND o.due_date <= (sqlc.arg(at_time)::timestamptz AT TIME ZONE o.timezone)::date
      AND (o.kind<>'DEBT' OR o.due_date = (sqlc.arg(at_time)::timestamptz AT TIME ZONE o.timezone)::date)
      AND NOT EXISTS (SELECT 1 FROM outbox_events e
          WHERE e.event_type='calendar.occurrence.due' AND e.aggregate_id=o.id)
    ORDER BY o.owner_id, o.due_date, o.id FOR UPDATE OF o
)
INSERT INTO outbox_events(event_type,aggregate_id,owner_id,correlation_id,payload)
SELECT 'calendar.occurrence.due',d.id,d.owner_id,gen_random_uuid(),'{}'::jsonb FROM due d
ON CONFLICT DO NOTHING;

-- name: CalendarDataPresent :one
SELECT (EXISTS (SELECT 1 FROM recurrence_rules r WHERE r.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM scheduled_occurrences o WHERE o.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM occurrence_matches m WHERE m.owner_id=sqlc.arg(owner_id)::uuid))::boolean AS present;
