-- name: LockApprovedImport :one
SELECT u.timezone,clock_timestamp()::timestamptz AS at
FROM users u JOIN import_batches b ON b.owner_id=u.id
WHERE u.id=sqlc.arg(owner_id) AND b.id=sqlc.arg(batch_id)
  AND u.status='active' AND u.email_verified_at IS NOT NULL
  AND b.status='PROCESSING' AND b.confirmed_at IS NOT NULL
FOR SHARE OF u FOR UPDATE OF b;

-- name: CurrentOpening :one
SELECT t.id,t.source_id FROM ledger_transactions t
JOIN ledger_entries e ON e.owner_id=t.owner_id AND e.ledger_transaction_id=t.id
WHERE t.owner_id=sqlc.arg(owner_id) AND e.ledger_account_id=sqlc.arg(ledger_account_id)
  AND t.source_kind='opening' AND t.reverses_transaction_id IS NULL
  AND NOT EXISTS (SELECT 1 FROM ledger_transactions r WHERE r.owner_id=t.owner_id AND r.reverses_transaction_id=t.id)
ORDER BY t.sequence DESC LIMIT 1;

-- name: MoveOpening :exec
INSERT INTO account_opening_revisions(command_id,owner_id,batch_id,account_id,expected_revision,
    old_date,old_balance,new_date,new_balance,original_transaction_id)
VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10);
