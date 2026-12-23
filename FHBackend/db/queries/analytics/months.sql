-- name: ReadMonth :one
SELECT *, coalesce(refresh_until > clock_timestamp(),false)::boolean AS refreshing
FROM analytics_months WHERE analytics_months.owner_id=$1 AND year_month=$2;

-- name: HasFilter :one
SELECT (
  (sqlc.narg(account_id)::uuid IS NULL OR EXISTS(
     SELECT 1 FROM financial_accounts WHERE financial_accounts.owner_id=sqlc.arg(owner_id) AND financial_accounts.id=sqlc.narg(account_id)
     UNION ALL SELECT 1 FROM debts WHERE debts.owner_id=sqlc.arg(owner_id) AND debts.id=sqlc.narg(account_id) AND kind='CARD'))
  AND (sqlc.narg(category_id)::uuid IS NULL OR EXISTS(
     SELECT 1 FROM user_categories WHERE user_categories.owner_id=sqlc.arg(owner_id) AND user_categories.id=sqlc.narg(category_id)))
  AND (sqlc.arg(system_code)::text='' OR EXISTS(
     SELECT 1 FROM system_categories WHERE code=sqlc.arg(system_code)))
)::boolean AS valid;

-- name: Pending :many
SELECT year_month FROM analytics_months
WHERE owner_id=$1 AND (source_version<>projection_version OR failed)
  AND (refresh_until IS NULL OR refresh_until<=clock_timestamp())
ORDER BY year_month;

-- name: ClaimRefresh :one
UPDATE analytics_months SET refresh_until=clock_timestamp()+interval '60 seconds'
WHERE owner_id=$1 AND year_month=$2 AND (source_version<>projection_version OR failed)
    AND (refresh_until IS NULL OR refresh_until<=clock_timestamp())
RETURNING owner_id,year_month,source_version,refresh_until;

-- name: ClaimExpiredRefresh :one
WITH expired AS (
    SELECT owner_id,year_month FROM analytics_months
    WHERE (source_version<>projection_version OR failed)
      AND refresh_until<=statement_timestamp()
    ORDER BY refresh_until,owner_id,year_month
    LIMIT 1 FOR UPDATE SKIP LOCKED
)
UPDATE analytics_months AS m SET refresh_until=clock_timestamp()+interval '60 seconds'
FROM expired e WHERE m.owner_id=e.owner_id AND m.year_month=e.year_month
RETURNING m.owner_id,m.year_month,m.source_version,m.refresh_until;

-- name: FinishRefresh :execrows
UPDATE analytics_months SET snapshot=sqlc.arg(snapshot), projection_version=source_version,
    refreshed_at=clock_timestamp(),refresh_until=NULL,failed=false
WHERE owner_id=sqlc.arg(owner_id) AND year_month=sqlc.arg(year_month)
    AND source_version=sqlc.arg(source_version) AND refresh_until=sqlc.arg(refresh_until);

-- name: FailRefresh :exec
UPDATE analytics_months SET refresh_until=NULL,failed=true
WHERE owner_id=$1 AND year_month=$2 AND source_version=$3 AND refresh_until=$4;

-- name: AllMonths :many
SELECT owner_id,year_month FROM analytics_source_months
UNION SELECT owner_id,year_month FROM analytics_months ORDER BY owner_id,year_month;

-- name: AuditMonth :exec
INSERT INTO analytics_reconciliations(owner_id,year_month,source_version,finding,repaired)
VALUES ($1,$2,$3,$4,$5);

-- name: RepairMonth :exec
INSERT INTO analytics_months(owner_id,year_month,projection_version,snapshot,refreshed_at)
VALUES ($1,$2,1,$3,clock_timestamp())
ON CONFLICT (owner_id,year_month) DO UPDATE SET snapshot=EXCLUDED.snapshot,
  projection_version=analytics_months.source_version,refreshed_at=clock_timestamp(),refresh_until=NULL,failed=false;

-- name: MarkMismatch :exec
UPDATE analytics_months SET failed=true,refresh_until=NULL WHERE owner_id=$1 AND year_month=$2;

-- name: HasOwner :one
SELECT EXISTS (SELECT 1 FROM users WHERE id=$1);

-- name: HasData :one
SELECT (EXISTS (SELECT 1 FROM analytics_months WHERE analytics_months.owner_id=$1)
   OR EXISTS (SELECT 1 FROM analytics_reconciliations WHERE analytics_reconciliations.owner_id=$1))::boolean AS present;

-- name: PageMonths :many
SELECT m.year_month,m.source_version,m.projection_version,m.refreshed_at,m.failed,
       coalesce(m.refresh_until>clock_timestamp(),false)::boolean AS refreshing,
       CASE WHEN sqlc.arg(use_cache)::boolean AND m.source_version=m.projection_version AND NOT m.failed
            THEN m.snapshot END::jsonb AS snapshot
FROM analytics_months m WHERE m.owner_id=sqlc.arg(owner_id)
    AND m.year_month BETWEEN sqlc.arg(first_month)::date AND sqlc.arg(last_month)::date
ORDER BY m.year_month;
