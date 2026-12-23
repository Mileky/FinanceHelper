-- name: LockOperation :one
SELECT id FROM financial_operations WHERE owner_id=$1 AND id=$2 FOR UPDATE;

-- name: DebtOperation :one
SELECT snapshot FROM debt_operation_details WHERE owner_id=$1 AND id=$2;

-- name: OperationDetails :one
SELECT r.after_json, m.occurrence_id, b.normal_balance, tb.normal_balance AS target_balance,
       coalesce((
           SELECT jsonb_object_agg(used.part,used.total::text)
           FROM (
               SELECT a.original_allocation_id AS part, sum(a.amount) AS total
               FROM financial_operations f JOIN operation_allocations a
                 ON a.owner_id=f.owner_id AND a.operation_id=f.id AND a.revision=f.revision
               WHERE f.owner_id=o.owner_id AND f.purchase_id=o.id AND f.deleted_at IS NULL
               GROUP BY a.original_allocation_id
           ) used
       ),'{}'::jsonb)::jsonb AS refunded
FROM financial_operations o JOIN operation_revisions r
  ON r.owner_id=o.owner_id AND r.operation_id=o.id AND r.revision=o.revision
JOIN financial_accounts fa ON fa.owner_id=o.owner_id AND fa.id=o.account_id
JOIN ledger_balances b ON b.owner_id=o.owner_id AND b.ledger_account_id=fa.ledger_account_id
LEFT JOIN occurrence_matches m ON m.owner_id=o.owner_id AND m.operation_id=o.id AND m.released_at IS NULL
LEFT JOIN financial_accounts ta ON ta.owner_id=o.owner_id AND ta.id=o.target_account_id
LEFT JOIN ledger_balances tb ON tb.owner_id=o.owner_id AND tb.ledger_account_id=ta.ledger_account_id
WHERE o.owner_id=$1 AND o.id=$2 AND o.deleted_at IS NULL;

-- name: OperationByID :one
SELECT r.after_json, o.ledger_transaction_id
FROM financial_operations o JOIN operation_revisions r
  ON r.owner_id=o.owner_id AND r.operation_id=o.id AND r.revision=o.revision
WHERE o.owner_id=$1 AND o.id=$2;

-- name: CreateOperation :exec
INSERT INTO financial_operations (owner_id,id,kind,account_id,target_account_id,purchase_id,
    business_date,amount,description,merchant,mcc,revision,ledger_transaction_id,source)
VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,1,$12,$13);

-- name: ReviseOperation :execrows
UPDATE financial_operations SET account_id=$3, target_account_id=$4, business_date=$5,
    amount=$6,description=$7,merchant=$8,mcc=$9,ledger_transaction_id=$10,revision=revision+1,
    deleted_at=CASE WHEN sqlc.arg(deleted)::boolean THEN clock_timestamp() END
WHERE owner_id=$1 AND id=$2 AND revision=sqlc.arg(expected_revision) AND deleted_at IS NULL;

-- name: SaveRevision :exec
INSERT INTO operation_revisions (owner_id,operation_id,revision,command_id,actor_id,action,after_json,ledger_transaction_id)
VALUES ($1,$2,$3,$4,$1,$5,$6,$7);

-- name: SaveAllocation :exec
INSERT INTO operation_allocations (owner_id,operation_id,revision,id,user_category_id,system_code,label,
    default_necessity,necessity,amount,purchase_id,original_allocation_id,purchase_revision)
VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11,$12,
    (SELECT o.revision FROM financial_operations o WHERE o.owner_id=$1 AND o.id=$11));

-- name: InvalidateDaily :exec
INSERT INTO daily_outbox (owner_id,command_id,operation_id,revision,event_type,affected_from)
VALUES ($1,$2,$3,$4,$5,$6);

-- name: RefundedParts :many
SELECT a.original_allocation_id, sum(a.amount)::numeric AS amount
FROM financial_operations o JOIN operation_allocations a
  ON a.owner_id=o.owner_id AND a.operation_id=o.id AND a.revision=o.revision
WHERE o.owner_id=$1 AND o.purchase_id=$2 AND o.deleted_at IS NULL
GROUP BY a.original_allocation_id;

-- name: OperationHistory :many
SELECT r.revision, r.changed_at, r.action, r.actor_id, r.after_json, prev.after_json AS before_json
FROM operation_revisions r
LEFT JOIN operation_revisions prev ON prev.owner_id=r.owner_id AND prev.operation_id=r.operation_id
  AND prev.revision=r.revision-1
WHERE r.owner_id=$1 AND r.operation_id=$2 AND (sqlc.narg(before_revision)::bigint IS NULL OR r.revision<sqlc.narg(before_revision))
ORDER BY r.revision DESC LIMIT sqlc.arg(page_size)::integer;

-- name: SearchOperations :many
WITH matched AS NOT MATERIALIZED (
    SELECT o.owner_id,o.id,o.revision,o.kind,o.business_date,coalesce(parts.subtotal,o.amount) AS amount
    FROM financial_operations o
    LEFT JOIN LATERAL (
        SELECT sum(a.amount) AS subtotal FROM operation_allocations a
        WHERE sqlc.arg(filter_parts)::boolean
          AND a.owner_id=o.owner_id AND a.operation_id=o.id AND a.revision=o.revision
          AND (sqlc.narg(system_code)::text IS NULL OR a.system_code=sqlc.narg(system_code))
          AND (sqlc.narg(user_category_id)::uuid IS NULL OR a.user_category_id=sqlc.narg(user_category_id))
          AND (sqlc.narg(necessity)::boolean IS NULL OR (o.kind IN ('EXPENSE','REFUND') AND a.necessity=sqlc.narg(necessity)))
    ) parts ON true
    WHERE o.owner_id=sqlc.arg(owner_id)::uuid AND o.deleted_at IS NULL
      AND (NOT sqlc.arg(filter_parts) OR parts.subtotal IS NOT NULL)
      AND (sqlc.narg(kind)::text IS NULL OR o.kind=sqlc.narg(kind))
      AND (sqlc.narg(purchase_id)::uuid IS NULL OR o.purchase_id=sqlc.narg(purchase_id))
      AND (sqlc.narg(account_id)::uuid IS NULL OR o.account_id=sqlc.narg(account_id) OR o.target_account_id=sqlc.narg(account_id))
      AND (sqlc.narg(from_date)::date IS NULL OR o.business_date>=sqlc.narg(from_date))
      AND (sqlc.narg(to_date)::date IS NULL OR o.business_date<=sqlc.narg(to_date))
      AND (sqlc.arg(search)::text='' OR strpos(lower(o.description || ' ' || o.merchant),lower(sqlc.arg(search)))>0)
    UNION ALL
    SELECT d.owner_id,d.id,d.revision,d.kind,d.business_date,sum(d.amount) AS amount
    FROM debt_consumption d JOIN debt_facts f ON f.owner_id=d.owner_id AND f.id=d.id
    WHERE d.owner_id=sqlc.arg(owner_id)::uuid
      AND (sqlc.arg(search)::text='' OR strpos(lower(coalesce(f.details->>'description','') || ' ' ||
            coalesce(f.details->>'merchant','')),lower(sqlc.arg(search)))>0)
      AND (sqlc.narg(kind)::text IS NULL OR d.kind=sqlc.narg(kind))
      AND (sqlc.narg(purchase_id)::uuid IS NULL OR d.purchase_id=sqlc.narg(purchase_id))
      AND (sqlc.narg(account_id)::uuid IS NULL OR d.account_id=sqlc.narg(account_id))
      AND (sqlc.narg(from_date)::date IS NULL OR d.business_date>=sqlc.narg(from_date))
      AND (sqlc.narg(to_date)::date IS NULL OR d.business_date<=sqlc.narg(to_date))
      AND (sqlc.narg(system_code)::text IS NULL OR d.system_code=sqlc.narg(system_code))
      AND (sqlc.narg(user_category_id)::uuid IS NULL OR d.user_category_id=sqlc.narg(user_category_id))
      AND (sqlc.narg(necessity)::boolean IS NULL OR d.necessity=sqlc.narg(necessity))
    GROUP BY d.owner_id,d.id,d.revision,d.kind,d.business_date
), picked AS (
    SELECT m.id,m.owner_id,m.revision,m.business_date FROM matched m
    WHERE NOT sqlc.arg(totals)::boolean AND (sqlc.narg(cursor_date)::date IS NULL
        OR (m.business_date,m.id)<(sqlc.narg(cursor_date)::date,sqlc.narg(cursor_id)::uuid))
    ORDER BY m.business_date DESC,m.id DESC LIMIT sqlc.arg(page_size)::integer
)
SELECT coalesce(r.after_json,d.snapshot)::jsonb AS snapshot,p.business_date,p.id,link.occurrence_id,
       0::numeric AS income,0::numeric AS expenses,0::numeric AS refunds
FROM picked p LEFT JOIN operation_revisions r
    ON r.owner_id=p.owner_id AND r.operation_id=p.id AND r.revision=p.revision
LEFT JOIN debt_operation_details d ON d.owner_id=p.owner_id AND d.id=p.id
LEFT JOIN occurrence_matches link ON link.owner_id=p.owner_id AND link.operation_id=p.id AND link.released_at IS NULL
UNION ALL
SELECT NULL::jsonb,NULL::date,NULL::uuid,NULL::uuid,
       coalesce(sum(m.amount) FILTER (WHERE m.kind='INCOME'),0)::numeric,
       coalesce(sum(m.amount) FILTER (WHERE m.kind='EXPENSE'),0)::numeric,
       coalesce(sum(m.amount) FILTER (WHERE m.kind='REFUND'),0)::numeric
FROM matched m WHERE sqlc.arg(totals)::boolean HAVING sqlc.arg(totals)::boolean
ORDER BY business_date DESC,id DESC;
