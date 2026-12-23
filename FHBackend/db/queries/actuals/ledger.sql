-- name: LedgerTotals :one
WITH lines AS (
    SELECT t.source_kind,e.amount,e.side,a.account_type,a.code,
           bool_and(a.account_type='ASSET') OVER journal AS internal_move,
           (t.id=coalesce(o.ledger_transaction_id,f.ledger_transaction_id)
            AND t.business_date=coalesce(o.business_date,f.business_date)
            AND o.deleted_at IS NULL
            AND sum(e.amount) FILTER (WHERE e.side='DEBIT') OVER journal=coalesce(o.amount,f.amount)
           ) AS matches
    FROM ledger_transactions t
    JOIN ledger_entries e ON e.owner_id=t.owner_id AND e.ledger_transaction_id=t.id
    JOIN ledger_accounts a ON a.owner_id=e.owner_id AND a.id=e.ledger_account_id
    LEFT JOIN financial_operations o ON o.owner_id=t.owner_id AND o.id=t.source_id AND t.source_kind='operation'
    LEFT JOIN debt_facts f ON f.owner_id=t.owner_id AND f.id=t.source_id
        AND t.source_kind IN ('debt.payment','debt.purchase','debt.refund')
    WHERE t.owner_id=sqlc.arg(owner_id)::uuid
        AND t.business_date>=sqlc.arg(month_start)::date AND t.business_date<sqlc.arg(month_end)::date
        AND t.reverses_transaction_id IS NULL AND (o.id IS NOT NULL OR f.id IS NOT NULL)
        AND NOT EXISTS (SELECT 1 FROM ledger_transactions r WHERE r.owner_id=t.owner_id AND r.reverses_transaction_id=t.id)
    WINDOW journal AS (PARTITION BY t.id)
)
SELECT coalesce(bool_and(matches),true)::boolean AS consistent,
       coalesce(sum(amount) FILTER (WHERE account_type='INCOME' AND side='CREDIT'),0)::numeric AS income,
       coalesce(sum(amount) FILTER (WHERE account_type='EXPENSE' AND side='DEBIT'),0)::numeric AS expenses,
       coalesce(sum(amount) FILTER (WHERE account_type='EXPENSE' AND side='CREDIT'),0)::numeric AS refunds,
       coalesce(sum(amount) FILTER (WHERE account_type='ASSET' AND side='DEBIT' AND NOT internal_move),0)::numeric AS cash_in,
       coalesce(sum(amount) FILTER (WHERE account_type='ASSET' AND side='CREDIT' AND NOT internal_move),0)::numeric AS cash_out,
       coalesce(sum(amount) FILTER (WHERE internal_move AND side='DEBIT'),0)::numeric AS transfer_in,
       coalesce(sum(amount) FILTER (WHERE internal_move AND side='CREDIT'),0)::numeric AS transfer_out,
       coalesce(sum(amount) FILTER (WHERE account_type='LIABILITY' AND source_kind='debt.purchase'),0)::numeric AS credit_purchases,
       coalesce(sum(amount) FILTER (WHERE account_type='LIABILITY' AND source_kind='debt.refund'),0)::numeric AS credit_refunds,
       coalesce(sum(amount) FILTER (WHERE account_type='ASSET' AND source_kind='debt.payment'),0)::numeric AS debt_payments,
       coalesce(sum(amount) FILTER (WHERE account_type='LIABILITY' AND source_kind='debt.payment'),0)::numeric AS principal,
       coalesce(sum(amount) FILTER (WHERE code='expense:interest'),0)::numeric AS interest,
       coalesce(sum(amount) FILTER (WHERE code='expense:fees'),0)::numeric AS fees,
       coalesce(sum(amount) FILTER (WHERE code='expense:penalties'),0)::numeric AS penalties
FROM lines;
