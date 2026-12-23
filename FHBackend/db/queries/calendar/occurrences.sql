-- name: LockOccurrence :one
SELECT id FROM scheduled_occurrences WHERE owner_id=$1 AND id=$2 AND superseded_at IS NULL FOR UPDATE;

-- name: Occurrences :many
SELECT sqlc.embed(o), s.status::text AS status, coalesce((
    SELECT jsonb_agg(jsonb_build_object('operation_id',m.operation_id,'amount',m.amount::text)
                     ORDER BY m.linked_at,m.id)
    FROM occurrence_matches m
    WHERE m.owner_id=o.owner_id AND m.occurrence_id=o.id AND m.released_at IS NULL
), '[]'::jsonb)::jsonb AS matches
FROM scheduled_occurrences o CROSS JOIN LATERAL (
    SELECT CASE
        WHEN o.superseded_at IS NOT NULL THEN 'CANCELLED'
        WHEN o.status_override IS NOT NULL THEN o.status_override
        WHEN o.paid_amount=o.planned_amount THEN 'PAID'
        WHEN o.due_date < (sqlc.arg(at_time)::timestamptz AT TIME ZONE o.timezone)::date THEN 'OVERDUE'
        WHEN o.paid_amount>0 THEN 'PARTIALLY_PAID'
        ELSE 'UPCOMING'
    END AS status
) s
WHERE o.owner_id=sqlc.arg(owner_id)
    AND (o.superseded_at IS NULL OR (sqlc.arg(unmatch_receipt)::boolean AND o.id=sqlc.narg(occurrence_id)))
    AND (sqlc.narg(occurrence_id)::uuid IS NULL OR o.id=sqlc.narg(occurrence_id))
    AND (sqlc.narg(start_date)::date IS NULL OR o.due_date>=sqlc.narg(start_date))
    AND (sqlc.narg(end_date)::date IS NULL OR o.due_date<=sqlc.narg(end_date))
    AND (sqlc.narg(kind)::text IS NULL OR o.kind=sqlc.narg(kind))
    AND (sqlc.narg(direction)::text IS NULL OR o.direction=sqlc.narg(direction))
    AND (sqlc.narg(status_filter)::text IS NULL OR s.status=sqlc.narg(status_filter))
    AND (sqlc.narg(account_id)::uuid IS NULL OR o.account_id=sqlc.narg(account_id))
    AND (sqlc.narg(rule_id)::uuid IS NULL OR o.recurrence_rule_id=sqlc.narg(rule_id))
    AND (sqlc.narg(debt_id)::uuid IS NULL OR o.debt_id=sqlc.narg(debt_id))
    AND (sqlc.narg(goal_id)::uuid IS NULL OR o.goal_id=sqlc.narg(goal_id))
    AND (sqlc.narg(cursor_date)::date IS NULL OR (o.due_date,o.id)>(sqlc.narg(cursor_date),sqlc.narg(cursor_id)::uuid))
ORDER BY o.due_date,o.id LIMIT sqlc.arg(max_rows)::integer;

-- name: Attach :exec
WITH linked AS (
    INSERT INTO occurrence_matches(owner_id,occurrence_id,operation_id)
    VALUES (sqlc.arg(owner_id),sqlc.arg(occurrence_id),sqlc.arg(operation_id))
    RETURNING owner_id,occurrence_id,operation_id,operation_revision
)
INSERT INTO outbox_events(event_type,aggregate_id,owner_id,correlation_id,payload)
SELECT 'calendar.occurrence.matched', l.occurrence_id, l.owner_id, sqlc.arg(correlation_id)::uuid,
       jsonb_build_object('operation_id',l.operation_id,'revision',l.operation_revision)
FROM linked l;

-- name: Detach :execrows
UPDATE occurrence_matches SET released_at=clock_timestamp()
WHERE owner_id=$1 AND occurrence_id=$2 AND operation_id=$3 AND released_at IS NULL;

-- name: Skip :execrows
UPDATE scheduled_occurrences SET status_override='SKIPPED', revision=revision+1
WHERE owner_id=$1 AND id=$2 AND superseded_at IS NULL AND status_override IS NULL AND paid_amount=0 AND kind='RECURRING';

-- name: Adjust :execrows
UPDATE scheduled_occurrences SET planned_amount=$3
WHERE owner_id=$1 AND id=$2 AND superseded_at IS NULL AND status_override IS NULL
    AND amount_mode='ESTIMATED' AND paid_amount<=$3 AND kind='RECURRING';

-- name: LockExternalAccount :one
SELECT (archived_at IS NOT NULL)::boolean AS archived
FROM financial_accounts WHERE owner_id = $1 AND id = $2 FOR SHARE;

-- name: SaveExternal :exec
INSERT INTO scheduled_occurrences(id,owner_id,kind,direction,name,timezone,due_date,amount_mode,planned_amount,
                                  account_id,debt_id,debt_installment_id,goal_id,savings_id,system_code,user_category_id)
VALUES (coalesce(sqlc.narg(id)::uuid,gen_random_uuid()),sqlc.arg(owner_id),sqlc.arg(kind),
        sqlc.arg(direction),sqlc.arg(name),sqlc.arg(timezone),sqlc.arg(due_date),
        sqlc.arg(amount_mode),sqlc.arg(planned_amount),sqlc.narg(account_id),
        sqlc.narg(debt_id),sqlc.narg(installment_id),sqlc.narg(goal_id),sqlc.narg(savings_id),
        sqlc.narg(system_code),sqlc.narg(user_category_id))
ON CONFLICT DO NOTHING;

-- name: ExternalID :one
SELECT id FROM scheduled_occurrences WHERE owner_id=sqlc.arg(owner_id) AND kind=sqlc.arg(kind)
    AND superseded_at IS NULL AND (
        (debt_id=sqlc.narg(debt_id) AND debt_installment_id=sqlc.narg(installment_id))
        OR (due_date=sqlc.arg(due_date) AND (goal_id=sqlc.narg(goal_id) OR savings_id=sqlc.narg(savings_id)))
        OR (kind='FORECAST' AND id=sqlc.narg(id))
    );
