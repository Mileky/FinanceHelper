-- name: Cash :many
SELECT a.id,b.normal_balance,b.version FROM financial_accounts a
JOIN ledger_balances b ON b.owner_id=a.owner_id AND b.ledger_account_id=a.ledger_account_id
WHERE a.owner_id=$1 AND a.archived_at IS NULL ORDER BY a.id;

-- name: LedgerSequence :one
SELECT coalesce(max(t.sequence),0)::bigint FROM ledger_transactions t WHERE t.owner_id=$1;

-- name: Scheduled :many
SELECT o.id,o.revision,o.due_date,o.kind,o.direction,o.amount_mode,o.debt_id,o.debt_installment_id,
    (o.planned_amount-o.paid_amount)::numeric AS remaining,o.user_category_id,
    coalesce(o.system_code,c.system_category_code,'')::text AS system_code,
    coalesce(c.default_necessity,s.default_necessity,true)::boolean AS necessity
FROM scheduled_occurrences o
LEFT JOIN user_categories c ON c.owner_id=o.owner_id AND c.id=o.user_category_id
LEFT JOIN system_categories s ON s.code=o.system_code
WHERE o.owner_id=sqlc.arg(owner_id) AND o.superseded_at IS NULL AND o.status_override IS NULL
    AND o.kind IN ('RECURRING','DEBT') AND o.paid_amount<o.planned_amount
    AND o.due_date<sqlc.arg(until_date)::date
ORDER BY o.due_date,o.id;

-- name: CashFlows :many
WITH flows AS (
    SELECT o.business_date,o.kind,a.system_code,a.user_category_id,a.necessity,
           (CASE WHEN o.kind='REFUND' THEN -a.amount ELSE a.amount END) AS amount
    FROM financial_operations o JOIN operation_allocations a
        ON a.owner_id=o.owner_id AND a.operation_id=o.id AND a.revision=o.revision
    WHERE o.owner_id=sqlc.arg(owner_id) AND o.deleted_at IS NULL AND o.kind IN ('EXPENSE','REFUND')
    UNION ALL
    SELECT d.business_date,CASE WHEN f.kind='PAYMENT' THEN 'CHARGES' ELSE d.kind END,
           d.system_code,d.user_category_id,d.necessity,CASE WHEN d.kind='REFUND' THEN -d.amount ELSE d.amount END
    FROM debt_consumption d JOIN debt_facts f ON f.owner_id=d.owner_id AND f.id=d.id
    WHERE d.owner_id=sqlc.arg(owner_id)
    UNION ALL
    SELECT op.business_date,op.kind,''::text,NULL::uuid,false,op.amount
    FROM financial_operations op WHERE op.owner_id=sqlc.arg(owner_id) AND op.deleted_at IS NULL AND op.kind='INCOME'
    UNION ALL
    SELECT p.business_date,'PAYMENT',''::text,NULL::uuid,false,p.amount
    FROM active_debt_facts p WHERE p.owner_id=sqlc.arg(owner_id) AND p.kind='PAYMENT'
)
SELECT to_char(v.business_date,'YYYY-MM')::text AS year_month,v.kind::text AS kind,
    v.system_code::text AS system_code,v.user_category_id,v.necessity::boolean AS necessity,
    sum(v.amount)::numeric AS amount
FROM flows v WHERE v.business_date BETWEEN sqlc.arg(from_date)::date AND sqlc.arg(to_date)::date
GROUP BY 1,2,3,4,5 ORDER BY 1,2,3,4,5;

-- name: SavingFlows :many
SELECT to_char(r.changed_at AT TIME ZONE sqlc.arg(zone)::text,'YYYY-MM')::text AS year_month,
       f.goal_id, sum(r.after_amount-r.before_amount)::numeric AS amount
FROM fund_allocation_revisions r JOIN fund_allocations f ON f.owner_id=r.owner_id AND f.id=r.allocation_id
WHERE r.owner_id=sqlc.arg(owner_id) AND r.changed_at>=sqlc.arg(since_time)::timestamptz
GROUP BY 1,2 ORDER BY 1,2;
