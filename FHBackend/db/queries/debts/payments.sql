-- name: FindPayments :many
SELECT f.debt_id, d.name, d.creditor, f.details,
       (r.payment_id IS NOT NULL)::boolean AS reversed
FROM debt_facts f
JOIN debts d ON d.owner_id=f.owner_id AND d.id=f.debt_id
LEFT JOIN debt_payment_reversals r ON r.owner_id=f.owner_id AND r.payment_id=f.id
WHERE f.owner_id=sqlc.arg(owner_id) AND f.kind='PAYMENT'
  AND (f.id=sqlc.narg(payment_id)::uuid OR (
       sqlc.narg(payment_id)::uuid IS NULL AND r.payment_id IS NULL
       AND f.account_id=sqlc.narg(account_id)::uuid
       AND f.business_date=sqlc.narg(business_date)::date
       AND f.amount=sqlc.narg(amount)::numeric))
  AND (sqlc.narg(cursor_id)::uuid IS NULL OR f.id>sqlc.narg(cursor_id)::uuid)
ORDER BY f.id
LIMIT sqlc.arg(max_rows);
