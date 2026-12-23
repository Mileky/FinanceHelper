-- name: LockNotificationOwner :one
SELECT id FROM users WHERE id=$1 AND status='active' FOR NO KEY UPDATE;

-- name: GetNotificationSettings :one
SELECT * FROM notification_settings WHERE owner_id=$1;

-- name: SaveSettings :exec
INSERT INTO notification_settings (owner_id,revision,lead_days,channels)
VALUES ($1,$2,$3,$4)
ON CONFLICT (owner_id) DO UPDATE SET revision=EXCLUDED.revision,
    lead_days=EXCLUDED.lead_days,channels=EXCLUDED.channels;

-- name: CloseDisabled :exec
UPDATE in_app_notifications SET closed_at=clock_timestamp()
WHERE owner_id=sqlc.arg(owner_id) AND closed_at IS NULL
  AND category=ANY(sqlc.arg(categories)::text[]);

-- name: ListNotifications :many
SELECT sqlc.embed(n),
    CASE WHEN n.entity_type<>'OCCURRENCE' THEN 'AVAILABLE'
         ELSE coalesce((SELECT CASE WHEN o.superseded_at IS NULL THEN 'AVAILABLE' ELSE 'REPLACED' END
                        FROM scheduled_occurrences o WHERE o.owner_id=n.owner_id AND o.id=n.entity_id), 'UNAVAILABLE')
    END::text AS target_status FROM in_app_notifications n
WHERE n.owner_id=sqlc.arg(owner_id)
  AND (NOT sqlc.arg(unread_only)::boolean OR (n.read_at IS NULL AND n.closed_at IS NULL))
  AND (sqlc.narg(before_id)::uuid IS NULL OR (n.created_at,n.id)<(sqlc.narg(before_at)::timestamptz,sqlc.narg(before_id)::uuid))
ORDER BY n.created_at DESC,n.id DESC LIMIT sqlc.arg(max_rows)::integer;

-- name: UnreadCount :one
SELECT count(*) FROM in_app_notifications
WHERE owner_id=$1 AND read_at IS NULL AND closed_at IS NULL;

-- name: GetNotification :one
SELECT sqlc.embed(n),
    CASE WHEN n.entity_type<>'OCCURRENCE' THEN 'AVAILABLE'
         ELSE coalesce((SELECT CASE WHEN o.superseded_at IS NULL THEN 'AVAILABLE' ELSE 'REPLACED' END
                        FROM scheduled_occurrences o WHERE o.owner_id=n.owner_id AND o.id=n.entity_id), 'UNAVAILABLE')
    END::text AS target_status FROM in_app_notifications n WHERE n.owner_id=$1 AND n.id=$2;

-- name: MarkRead :one
UPDATE in_app_notifications n SET read_at=coalesce(n.read_at,clock_timestamp())
WHERE n.owner_id=$1 AND n.id=$2 RETURNING sqlc.embed(n),
    CASE WHEN n.entity_type<>'OCCURRENCE' THEN 'AVAILABLE'
         ELSE coalesce((SELECT CASE WHEN o.superseded_at IS NULL THEN 'AVAILABLE' ELSE 'REPLACED' END
                        FROM scheduled_occurrences o WHERE o.owner_id=n.owner_id AND o.id=n.entity_id), 'UNAVAILABLE')
    END::text AS target_status;

-- name: OpenSignals :many
SELECT * FROM in_app_notifications
WHERE owner_id=sqlc.arg(owner_id) AND closed_at IS NULL
  AND entity_type=ANY(sqlc.arg(entity_types)::text[])
  AND (sqlc.narg(resource)::uuid IS NULL OR entity_id=sqlc.narg(resource)::uuid);

-- name: CloseSignals :exec
UPDATE in_app_notifications SET closed_at=clock_timestamp()
WHERE owner_id=sqlc.arg(owner_id) AND id=ANY(sqlc.arg(ids)::uuid[]) AND closed_at IS NULL;

-- name: AddNotification :one
INSERT INTO in_app_notifications (owner_id,category,kind,entity_type,entity_id,detail,message,target)
VALUES ($1,$2,$3,$4,$5,$6,$7,$8)
ON CONFLICT (owner_id,category,entity_type,entity_id,detail) WHERE closed_at IS NULL
DO NOTHING RETURNING id;

-- name: CurrentThresholds :many
SELECT t.budget_id,t.levels,b.year_month,
    coalesce((SELECT jsonb_object_agg(coalesce('user:'||l.user_category_id::text,'system:'||l.system_code),l.label)
              FROM category_budget_limits l
              WHERE l.owner_id=t.owner_id AND l.budget_id=t.budget_id AND l.revision=t.revision-1),
             '{}'::jsonb)::jsonb AS labels
FROM budget_thresholds t
JOIN monthly_budgets b ON b.owner_id=t.owner_id AND b.id=t.budget_id
WHERE t.owner_id=sqlc.arg(owner_id) AND t.revision>=sqlc.arg(revision)::bigint
    AND (t.budget_id=sqlc.narg(budget_id)::uuid OR
         (sqlc.narg(budget_id)::uuid IS NULL AND t.levels<>'{}'::jsonb))
ORDER BY b.year_month;

-- name: ReductionGoal :one
SELECT f.goal_id FROM fund_audit a JOIN fund_allocations f ON f.owner_id=a.owner_id AND f.id=a.allocation_id
WHERE a.owner_id=sqlc.arg(owner_id) AND a.allocation_id=sqlc.arg(allocation_id)
    AND a.revision=sqlc.arg(revision) AND a.action='REDUCE';
