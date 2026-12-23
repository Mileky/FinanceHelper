-- name: LockLedgerActor :one
SELECT u.id FROM users u
JOIN auth_sessions s ON s.user_id = u.id
WHERE u.id = sqlc.arg(owner_id) AND s.id = sqlc.arg(session_id)
  AND u.status = 'active' AND u.email_verified_at IS NOT NULL
  AND s.revoked_at IS NULL AND s.expires_at > clock_timestamp()
FOR SHARE OF u, s;

-- name: ReserveLedgerCommand :one
INSERT INTO ledger_commands (owner_id, command_kind, idempotency_key, request_hash)
VALUES ($1, $2, $3, $4)
ON CONFLICT (owner_id, command_kind, idempotency_key) DO NOTHING
RETURNING id;

-- name: ReadLedgerReceipt :one
SELECT c.request_hash, a.account_id, a.transaction_id, a.reversal_transaction_id, a.posted_at
FROM ledger_commands c
JOIN ledger_audit a ON a.owner_id = c.owner_id AND a.command_id = c.id
WHERE c.owner_id = $1 AND c.command_kind = $2 AND c.idempotency_key = $3;

-- name: CreateLedgerAccount :one
INSERT INTO ledger_accounts (id, owner_id, code, account_type, normal_side, technical)
VALUES ($1, $2, $3, $4, $5, $6)
RETURNING created_at;

-- name: LockLedgerOriginal :one
SELECT source_kind, source_id, business_date, reverses_transaction_id
FROM ledger_transactions
WHERE owner_id = $1 AND id = $2 FOR UPDATE;

-- name: WasReversed :one
SELECT EXISTS (SELECT 1 FROM ledger_transactions
    WHERE owner_id = $1 AND reverses_transaction_id = $2);

-- name: ListOriginalEntries :many
SELECT ledger_account_id, side, amount FROM ledger_entries
WHERE owner_id = $1 AND ledger_transaction_id = $2 ORDER BY id;

-- name: LockLedgerBalances :many
SELECT a.id, a.code, a.account_type
FROM ledger_accounts a
JOIN ledger_balances b ON b.owner_id = a.owner_id AND b.ledger_account_id = a.id
WHERE a.owner_id = sqlc.arg(owner_id) AND a.id = ANY(sqlc.arg(ids)::uuid[])
ORDER BY a.id FOR UPDATE OF b;

-- name: LedgerPostingTime :one
SELECT clock_timestamp()::timestamptz AS posted_at;

-- name: InsertLedgerTransaction :one
INSERT INTO ledger_transactions (owner_id, source_kind, source_id, business_date, posted_at,
                                 reverses_transaction_id, replaces_transaction_id)
VALUES ($1, $2, $3, $4, $5, $6, $7)
RETURNING id;

-- name: InsertLedgerEntries :exec
INSERT INTO ledger_entries (owner_id, ledger_transaction_id, ledger_account_id, side, amount)
SELECT sqlc.arg(owner_id)::uuid, unnest(sqlc.arg(transaction_ids)::uuid[]),
       unnest(sqlc.arg(account_ids)::uuid[]), unnest(sqlc.arg(sides)::text[]),
       unnest(sqlc.arg(amounts)::numeric[]);

-- name: InsertLedgerAudit :exec
INSERT INTO ledger_audit (command_id, owner_id, command_kind, actor_id, correlation_id, reason,
                          account_id, original_transaction_id, reversal_transaction_id, transaction_id, posted_at)
VALUES ($1, $2, $3, $2, $4, $5, $6, $7, $8, $9, $10);

-- name: InsertLedgerEvent :exec
INSERT INTO ledger_outbox (command_id, owner_id, event_type) VALUES ($1, $2, $3);
