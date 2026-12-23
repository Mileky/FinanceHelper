-- name: Balances :one
SELECT count(*)::bigint AS known,
       coalesce(sum(b.normal_balance) FILTER (WHERE l.account_type='ASSET'),0)::numeric AS assets,
       coalesce(sum(b.normal_balance) FILTER (WHERE l.account_type='LIABILITY'),0)::numeric AS liabilities,
       coalesce(sum(b.normal_balance) FILTER (WHERE a.id IS NOT NULL),0)::numeric AS available,
       coalesce(bool_or(b.normal_balance<0 AND l.account_type='ASSET'),false)::boolean AS negative,
       (SELECT coalesce(max(t.sequence),0) FROM ledger_transactions t WHERE t.owner_id=sqlc.arg(owner_id))::bigint AS ledger_sequence
FROM ledger_accounts l JOIN ledger_balances b ON b.owner_id=l.owner_id AND b.ledger_account_id=l.id
LEFT JOIN financial_accounts a ON a.owner_id=l.owner_id AND a.ledger_account_id=l.id AND a.archived_at IS NULL
WHERE l.owner_id=sqlc.arg(owner_id) AND l.account_type IN ('ASSET','LIABILITY');

-- name: ObservedMonths :one
SELECT count(DISTINCT date_trunc('month',f.business_date::timestamp))::bigint
FROM (
    SELECT o.business_date FROM financial_operations o WHERE o.owner_id=sqlc.arg(owner_id)
        AND o.deleted_at IS NULL AND o.kind IN ('EXPENSE','REFUND')
    UNION ALL
    SELECT d.business_date FROM active_debt_facts d WHERE d.owner_id=sqlc.arg(owner_id)
        AND d.kind IN ('PAYMENT','PURCHASE','REFUND')
) f WHERE f.business_date>=sqlc.arg(month_start)::date-interval '3 months'
      AND f.business_date<sqlc.arg(month_start)::date;

-- name: Calendar :one
SELECT coalesce(sum(planned_amount-paid_amount) FILTER (WHERE direction='INCOME'
           AND due_date>=sqlc.arg(today)::date),0)::numeric AS inflow,
       coalesce(sum(planned_amount-paid_amount) FILTER (WHERE direction='EXPENSE'),0)::numeric AS outflow,
       coalesce(sum(planned_amount-paid_amount) FILTER (WHERE kind='DEBT'),0)::numeric AS debt_remaining,
       coalesce(sum(planned_amount) FILTER (WHERE kind='DEBT'),0)::numeric AS obligatory,
       coalesce(bool_or(amount_mode='ESTIMATED'),false)::boolean AS estimated,
       coalesce(bool_or(paid_amount<planned_amount AND direction='INCOME'
           AND due_date<sqlc.arg(today)::date),false)::boolean AS past_income
FROM scheduled_occurrences WHERE owner_id=sqlc.arg(owner_id)
    AND superseded_at IS NULL AND status_override IS NULL AND kind IN ('RECURRING','DEBT')
    AND due_date>=sqlc.arg(month_start)::date AND due_date<sqlc.arg(month_start)::date+interval '1 month';

-- name: Unscheduled :many
SELECT (SELECT (v.snapshot->'terms'->>'minimum_payment')::numeric FROM debt_terms_versions v
        WHERE v.owner_id=d.owner_id AND v.debt_id=d.id AND v.effective_from<sqlc.arg(until_date)::date
        ORDER BY v.revision DESC LIMIT 1)::numeric AS minimum,
    coalesce((SELECT sum(CASE WHEN e.side='CREDIT' THEN e.amount ELSE -e.amount END)
        FROM ledger_entries e JOIN ledger_transactions t ON t.owner_id=e.owner_id AND t.id=e.ledger_transaction_id
        WHERE e.owner_id=d.owner_id AND e.ledger_account_id=d.liability_ledger_account_id
            AND t.business_date<sqlc.arg(until_date)::date),0)::numeric AS balance,
    coalesce((SELECT sum(p.amount-p.early_amount) FROM active_debt_facts p WHERE p.owner_id=d.owner_id AND p.debt_id=d.id
        AND p.kind='PAYMENT' AND p.installment_id IS NULL
        AND NOT EXISTS (SELECT FROM debt_facts s WHERE s.owner_id=p.owner_id AND s.debt_id=p.debt_id
            AND s.kind='STATEMENT' AND jsonb_exists(s.details->'matched_payment_ids',p.id::text))
        AND p.business_date>=sqlc.arg(month_start)::date AND p.business_date<sqlc.arg(until_date)::date),0)::numeric AS paid
FROM debts d
WHERE d.owner_id=sqlc.arg(owner_id) AND d.opening_date<sqlc.arg(until_date)::date
    AND NOT EXISTS (SELECT FROM scheduled_occurrences c WHERE c.owner_id=d.owner_id AND c.debt_id=d.id
       AND c.kind='DEBT' AND c.superseded_at IS NULL AND c.status_override IS NULL AND c.due_date>=sqlc.arg(month_start)::date)
    AND NOT EXISTS (SELECT FROM debt_facts f WHERE f.owner_id=d.owner_id AND f.debt_id=d.id
       AND f.kind='STATEMENT' AND f.details->'statement'->>'minimum_payment'='0.00'
       AND (f.details->'statement'->>'due_date')::date>=sqlc.arg(month_start)::date
       AND (f.details->'statement'->>'due_date')::date<sqlc.arg(until_date)::date);
