-- name: AccountMovementCursor :one
SELECT t.business_date, t.sequence
FROM ledger_entries e
JOIN ledger_transactions t ON t.owner_id = e.owner_id AND t.id = e.ledger_transaction_id
WHERE e.owner_id = sqlc.arg(owner_id) AND e.ledger_account_id = sqlc.arg(ledger_account_id)
    AND e.id = sqlc.arg(entry_id) AND t.source_kind <> 'opening';

-- name: ListAccountMovements :many
WITH page AS (
    SELECT e.id, e.owner_id, e.ledger_transaction_id,
           (CASE WHEN e.side = 'DEBIT' THEN e.amount ELSE -e.amount END)::numeric AS amount,
           t.business_date, t.posted_at, t.sequence, t.source_kind, t.source_id,
           t.reverses_transaction_id, t.replaces_transaction_id
    FROM ledger_entries e
    JOIN ledger_transactions t ON t.owner_id = e.owner_id AND t.id = e.ledger_transaction_id
    WHERE e.owner_id = sqlc.arg(owner_id) AND e.ledger_account_id = sqlc.arg(ledger_account_id)
        AND t.source_kind <> 'opening'
        AND (sqlc.narg(cursor_id)::uuid IS NULL OR (t.business_date, t.sequence, e.id) <
            (sqlc.narg(cursor_date)::date, sqlc.arg(cursor_sequence)::bigint, sqlc.narg(cursor_id)::uuid))
    ORDER BY t.business_date DESC, t.sequence DESC, e.id DESC
    LIMIT sqlc.arg(page_size)::integer
)
SELECT p.id, p.ledger_transaction_id, p.amount, p.business_date, p.posted_at,
       p.source_kind, p.source_id, p.reverses_transaction_id, p.replaces_transaction_id,
       coalesce(o.kind, f.kind, p.source_kind)::text AS kind, f.debt_id
FROM page p
LEFT JOIN financial_operations o ON o.owner_id = p.owner_id AND o.id = p.source_id
    AND p.source_kind IN ('operation', 'adjustment')
LEFT JOIN debt_facts f ON f.owner_id = p.owner_id AND f.id = p.source_id
    AND p.source_kind LIKE 'debt.%'
ORDER BY p.business_date DESC, p.sequence DESC, p.id DESC;
