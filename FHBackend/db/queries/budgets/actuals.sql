-- name: Spend :many
SELECT coalesce(c.system_code,'')::text AS system_code,c.user_category_id,
       coalesce(sum(c.net_amount),0)::numeric AS amount
FROM combined_consumption c
WHERE c.owner_id=sqlc.arg(owner_id) AND c.business_date>=sqlc.arg(year_month)::date
    AND c.business_date<sqlc.arg(year_month)::date+interval '1 month'
GROUP BY GROUPING SETS ((),(c.system_code),(c.user_category_id))
HAVING grouping(c.user_category_id)=1 OR c.user_category_id IS NOT NULL;

-- name: SyncThresholds :exec
INSERT INTO budget_thresholds(owner_id,budget_id,revision,levels,checked_at)
SELECT b.owner_id,b.id,v.revision,sqlc.arg(levels)::jsonb,sqlc.arg(checked_at)::timestamptz
FROM monthly_budgets b JOIN budget_versions v ON v.owner_id=b.owner_id AND v.budget_id=b.id
WHERE b.owner_id=sqlc.arg(owner_id) AND b.year_month=sqlc.arg(year_month)
    AND v.revision=sqlc.arg(revision) AND v.status='APPROVED'
    AND NOT EXISTS (SELECT 1 FROM budget_versions n WHERE n.owner_id=b.owner_id
        AND n.budget_id=b.id AND n.status='APPROVED' AND n.revision>v.revision)
ON CONFLICT (owner_id,budget_id) DO UPDATE SET revision=EXCLUDED.revision,
    levels=EXCLUDED.levels,checked_at=EXCLUDED.checked_at
WHERE budget_thresholds.revision<=EXCLUDED.revision;
