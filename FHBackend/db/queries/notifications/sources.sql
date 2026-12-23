-- name: NotificationOwners :many
SELECT u.id FROM users u
WHERE u.status='active' AND (sqlc.narg(owner_id)::uuid IS NULL OR u.id=sqlc.narg(owner_id))
  AND (sqlc.narg(after_id)::uuid IS NULL OR u.id>sqlc.narg(after_id))
  AND (EXISTS (SELECT 1 FROM scheduled_occurrences o WHERE o.owner_id=u.id
        AND o.superseded_at IS NULL AND o.status_override IS NULL AND o.paid_amount<o.planned_amount
        AND o.direction='EXPENSE' AND o.kind<>'FORECAST')
    OR EXISTS (SELECT 1 FROM financial_goals g WHERE g.owner_id=u.id AND g.status IN ('ACTIVE','ACHIEVED'))
    OR EXISTS (SELECT 1 FROM plan_versions p WHERE p.owner_id=u.id AND p.status='APPROVED')
    OR EXISTS (SELECT 1 FROM in_app_notifications n WHERE n.owner_id=u.id AND n.closed_at IS NULL
        AND n.category IN ('PAYMENTS','GOALS','DEFICIT') AND n.entity_type<>'ALLOCATION'))
ORDER BY u.id LIMIT 200;

-- name: AdvanceDeadlineClock :one
INSERT INTO notification_deadline_clocks (owner_id,evaluated_at)
VALUES (sqlc.arg(owner_id),coalesce(sqlc.narg(at_time)::timestamptz,clock_timestamp()))
ON CONFLICT (owner_id) DO UPDATE SET evaluated_at=greatest(
    notification_deadline_clocks.evaluated_at,EXCLUDED.evaluated_at)
RETURNING evaluated_at;

-- name: NotificationDeadlines :many
WITH incomplete AS (
    SELECT g.id,g.target_date,
           (g.target_date-(sqlc.arg(at_time)::timestamptz AT TIME ZONE coalesce(u.timezone,'UTC'))::date)::int AS days_left
    FROM financial_goals g JOIN users u ON u.id=g.owner_id
    WHERE g.owner_id=sqlc.arg(owner_id)::uuid AND g.status='ACTIVE'
      AND g.target_amount>(SELECT coalesce(sum(a.allocated_amount),0) FROM fund_allocations a
          WHERE a.owner_id=g.owner_id AND a.goal_id=g.id)
), unpaid AS (
    SELECT o.id,o.kind,o.name,o.due_date,o.recurrence_rule_id,
           (o.due_date-(sqlc.arg(at_time)::timestamptz AT TIME ZONE o.timezone)::date)::int AS days_left
    FROM scheduled_occurrences o
    WHERE o.owner_id=sqlc.arg(owner_id) AND o.direction='EXPENSE' AND o.kind<>'FORECAST'
      AND o.superseded_at IS NULL AND o.status_override IS NULL AND o.paid_amount<o.planned_amount
      AND (o.kind<>'GOAL' OR EXISTS (SELECT 1 FROM incomplete g WHERE g.id=o.goal_id))
), reminders AS (
    SELECT r.id,r.kind,r.name,r.due_date,r.days_left,
           max(r.due_date) FILTER (WHERE r.days_left<0) OVER (PARTITION BY r.recurrence_rule_id) AS last_overdue
    FROM unpaid r WHERE r.days_left<=sqlc.arg(lead_days)::int
)
SELECT m.id,m.kind,m.name,m.due_date,m.days_left FROM reminders m
WHERE m.kind<>'RECURRING' OR m.days_left>=0 OR m.due_date=m.last_overdue
UNION ALL
SELECT g.id,'TARGET'::text,''::text,g.target_date,g.days_left FROM incomplete g
WHERE g.days_left<=sqlc.arg(lead_days)
ORDER BY due_date,id;

-- name: NotificationPlan :one
SELECT p.id,(p.details->'result'->'months')::jsonb AS months,
       to_char(sqlc.arg(at_time)::timestamptz AT TIME ZONE coalesce(u.timezone,'UTC'),'YYYY-MM')::text AS current_month
FROM plan_versions p JOIN users u ON u.id=p.owner_id
WHERE p.owner_id=sqlc.arg(owner_id)::uuid AND p.status='APPROVED'
ORDER BY p.revision DESC LIMIT 1;
