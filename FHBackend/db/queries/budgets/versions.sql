-- name: LockMonth :exec
SELECT pg_advisory_xact_lock(hashtextextended(sqlc.arg(month_key)::text,3))
FROM users WHERE id=sqlc.arg(owner_id) FOR KEY SHARE;

-- name: Current :many
SELECT DISTINCT ON (status) * FROM budget_version_details
WHERE owner_id=$1 AND year_month=$2
ORDER BY status,revision DESC;

-- name: History :many
SELECT * FROM budget_version_details
WHERE owner_id=$1 AND year_month=$2
  AND (sqlc.arg(before_revision)::bigint=0 OR revision<sqlc.arg(before_revision))
ORDER BY revision DESC LIMIT sqlc.arg(max_rows)::integer;

-- name: CreateMonth :exec
INSERT INTO monthly_budgets(owner_id,year_month) VALUES ($1,$2);

-- name: AppendVersion :one
INSERT INTO budget_versions(owner_id,budget_id,revision,status,total_limit,created_at)
SELECT b.owner_id,b.id,sqlc.arg(revision)::bigint,sqlc.arg(status)::text,sqlc.arg(total_limit)::numeric,
       sqlc.arg(created_at)::timestamptz
FROM monthly_budgets b WHERE b.owner_id=sqlc.arg(owner_id) AND b.year_month=sqlc.arg(year_month)
    AND (sqlc.arg(status)='DRAFT' OR EXISTS (
        SELECT 1 FROM budget_version_details d WHERE d.owner_id=b.owner_id AND d.year_month=b.year_month
            AND d.status='DRAFT' AND d.revision=sqlc.arg(revision)-1 AND d.limits=sqlc.arg(limits)::jsonb
    ))
RETURNING budget_id;

-- name: SaveLimits :exec
INSERT INTO category_budget_limits(owner_id,budget_id,revision,position,system_code,
                                  user_category_id,label,default_necessity,limit_amount)
SELECT sqlc.arg(owner_id)::uuid,sqlc.arg(budget_id)::uuid,sqlc.arg(revision)::bigint,
       l.ord::integer,l.item->'category'->>'system_code',(l.item->'category'->>'user_category_id')::uuid,
       l.item->'category'->>'label',(l.item->'category'->>'default_necessity')::boolean,(l.item->>'amount')::numeric
FROM jsonb_array_elements(sqlc.arg(limits)::jsonb) WITH ORDINALITY AS l(item,ord);

-- name: BudgetDataPresent :one
SELECT (EXISTS (SELECT 1 FROM monthly_budgets b WHERE b.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM budget_versions v WHERE v.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM category_budget_limits l WHERE l.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM budget_thresholds t WHERE t.owner_id=sqlc.arg(owner_id)::uuid))::boolean AS present;
