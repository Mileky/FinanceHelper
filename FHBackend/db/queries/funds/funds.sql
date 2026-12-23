-- name: LockFunds :exec
SELECT pg_advisory_xact_lock(hashtextextended(sqlc.arg(owner_id)::uuid::text,6));

-- name: ReadFunds :one
WITH period AS (
    SELECT date_trunc('month',sqlc.arg(as_of)::date::timestamp) AS until_date
), essential AS (
    SELECT CASE WHEN o.kind='REFUND' THEN -p.amount ELSE p.amount END AS amount
    FROM financial_operations o JOIN operation_allocations p
      ON p.owner_id=o.owner_id AND p.operation_id=o.id AND p.revision=o.revision
    CROSS JOIN period t WHERE o.owner_id=sqlc.arg(owner_id)::uuid AND o.deleted_at IS NULL
      AND o.kind IN ('EXPENSE','REFUND') AND p.necessity
      AND o.business_date>=t.until_date-interval '3 months' AND o.business_date<t.until_date
    UNION ALL
    SELECT CASE WHEN c.kind='REFUND' THEN -c.amount ELSE c.amount END
    FROM debt_consumption c JOIN debt_facts f ON f.owner_id=c.owner_id AND f.id=c.id CROSS JOIN period t
    WHERE c.owner_id=sqlc.arg(owner_id)::uuid AND f.kind IN ('PURCHASE','REFUND') AND c.necessity
      AND c.business_date>=t.until_date-interval '3 months' AND c.business_date<t.until_date
    UNION ALL
    SELECT CASE WHEN d.kind='CARD' THEN f.interest+f.fees+f.penalties
                ELSE f.amount-f.early_amount END
    FROM active_debt_facts f JOIN debts d ON d.owner_id=f.owner_id AND d.id=f.debt_id
    CROSS JOIN period t
    WHERE f.owner_id=sqlc.arg(owner_id)::uuid AND f.kind='PAYMENT'
      AND f.business_date>=t.until_date-interval '3 months' AND f.business_date<t.until_date
)
SELECT coalesce((SELECT jsonb_agg(jsonb_build_object('id',g.id,'name',g.name,'target_date',g.target_date,
    'target_amount',g.target_amount::text,'priority',g.priority,'status',g.status,'revision',g.revision) ORDER BY g.id)
    FROM financial_goals g WHERE g.owner_id=sqlc.arg(owner_id)),'[]'::jsonb)::jsonb AS goals,
    coalesce((SELECT jsonb_build_object('enabled',r.enabled,'months_target',r.months_target,
        'custom_target_amount',r.custom_target_amount::text,'essential_monthly',coalesce(r.essential_monthly,0)::numeric(18,2)::text,
        'priority',r.priority,'revision',r.revision)
        FROM reserve_settings r WHERE r.owner_id=sqlc.arg(owner_id)),'{}'::jsonb)::jsonb AS reserve,
    coalesce((SELECT jsonb_agg(jsonb_build_object('id',f.id,'account_id',f.financial_account_id,'goal_id',f.goal_id,
        'amount',f.allocated_amount::text,'revision',f.revision) ORDER BY f.created_at,f.id)
        FROM fund_allocations f WHERE f.owner_id=sqlc.arg(owner_id)),'[]'::jsonb)::jsonb AS allocations,
    (SELECT round(greatest(coalesce(sum(e.amount),0),0)/3,2) FROM essential e)::numeric AS monthly_basis,
    coalesce((SELECT sum(greatest(b.normal_balance,0)) FROM financial_accounts a
        JOIN ledger_balances b ON b.owner_id=a.owner_id AND b.ledger_account_id=a.ledger_account_id
        WHERE a.owner_id=sqlc.arg(owner_id) AND a.archived_at IS NULL),0)::numeric AS positive_balances;

-- name: InsertGoal :exec
INSERT INTO financial_goals(owner_id,id,name,target_amount,target_date,priority) VALUES ($1,$2,$3,$4,$5,$6);

-- name: UpdateGoal :execrows
UPDATE financial_goals SET name=$3,target_amount=$4,target_date=$5,priority=$6,status=$7,revision=revision+1
WHERE owner_id=$1 AND id=$2 AND revision=sqlc.arg(expected_revision) AND status<>'ARCHIVED';

-- name: SaveReserve :execrows
INSERT INTO reserve_settings(owner_id,enabled,months_target,custom_target_amount,essential_monthly,priority)
VALUES ($1,$2,$3,$4,$5,$6)
ON CONFLICT (owner_id) DO UPDATE SET enabled=EXCLUDED.enabled,months_target=EXCLUDED.months_target,
    custom_target_amount=EXCLUDED.custom_target_amount,essential_monthly=EXCLUDED.essential_monthly,
    priority=EXCLUDED.priority,revision=reserve_settings.revision+1
WHERE reserve_settings.revision=sqlc.arg(expected_revision);

-- name: SetAllocation :exec
INSERT INTO fund_allocations(owner_id,financial_account_id,goal_id,allocated_amount) VALUES ($1,$2,$3,$4)
ON CONFLICT (owner_id,financial_account_id,goal_id) DO UPDATE SET
    allocated_amount=EXCLUDED.allocated_amount,revision=fund_allocations.revision+1;

-- name: ReleaseDestination :exec
UPDATE fund_allocations SET allocated_amount=0,revision=revision+1 WHERE owner_id=$1
    AND goal_id IS NOT DISTINCT FROM sqlc.narg(goal_id)::uuid AND allocated_amount>0;

-- name: AllocationRevisions :many
SELECT r.revision,r.before_amount,r.after_amount,r.reason,r.changed_at
FROM fund_allocation_revisions r WHERE r.owner_id=sqlc.arg(owner_id) AND r.allocation_id=sqlc.arg(id)
    AND (sqlc.arg(start_revision)::bigint=0 OR r.revision<sqlc.arg(start_revision))
ORDER BY r.revision DESC LIMIT sqlc.arg(max_count)::integer;

-- name: AllocationExists :one
SELECT EXISTS(SELECT 1 FROM fund_allocations WHERE owner_id=$1 AND id=$2)::boolean;

-- name: FundDataPresent :one
SELECT (EXISTS (SELECT 1 FROM financial_goals g WHERE g.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM reserve_settings r WHERE r.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM fund_allocations f WHERE f.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM fund_allocation_revisions v WHERE v.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM fund_audit a WHERE a.owner_id=sqlc.arg(owner_id)::uuid))::boolean AS present;
