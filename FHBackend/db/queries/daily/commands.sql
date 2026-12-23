-- name: LockDailyActor :one
SELECT u.timezone, clock_timestamp()::timestamptz AS at
FROM users u JOIN auth_sessions s ON s.user_id = u.id
WHERE u.id = sqlc.arg(owner_id) AND s.id = sqlc.arg(session_id)
  AND s.revoked_at IS NULL AND s.expires_at > clock_timestamp()
  AND u.status = 'active' AND u.email_verified_at IS NOT NULL
FOR SHARE OF u, s;

-- name: LookupTechnical :one
SELECT id, account_type FROM ledger_accounts WHERE owner_id=$1 AND code=$2 AND technical;

-- name: LockTechnical :exec
SELECT pg_advisory_xact_lock(hashtextextended(sqlc.arg(owner_code)::text, 0));

-- name: LockDailyKey :exec
SELECT pg_advisory_xact_lock(hashtextextended(sqlc.arg(owner_scope_key)::text, 1)),
       set_config('finance.manual_action',sqlc.arg(manual_action)::text,true),
       set_config('finance.command_hash',sqlc.arg(command_hash)::text,true),
       set_config('finance.allocation_confirmation',sqlc.arg(confirmation)::text,true);

-- name: DailyReceipt :one
SELECT request_hash, result FROM daily_commands
WHERE owner_id=$1 AND scope=$2 AND idempotency_key=$3;

-- name: CompleteDailyCommand :exec
INSERT INTO daily_commands (id,owner_id,scope,idempotency_key,request_hash,correlation_id,result)
VALUES ($1,$2,$3,$4,$5,$6,$7);

-- name: DailyDataPresent :one
SELECT (EXISTS (SELECT 1 FROM daily_commands c WHERE c.owner_id=sqlc.arg(owner_id)::uuid)
 OR EXISTS (SELECT 1 FROM financial_accounts f WHERE f.owner_id=sqlc.arg(owner_id)::uuid)
 OR EXISTS (SELECT 1 FROM account_opening_revisions h WHERE h.owner_id=sqlc.arg(owner_id)::uuid)
 OR EXISTS (SELECT 1 FROM financial_operations o WHERE o.owner_id=sqlc.arg(owner_id)::uuid)
 OR EXISTS (SELECT 1 FROM operation_allocations a WHERE a.owner_id=sqlc.arg(owner_id)::uuid)
 OR EXISTS (SELECT 1 FROM operation_revisions r WHERE r.owner_id=sqlc.arg(owner_id)::uuid)
 OR EXISTS (SELECT 1 FROM daily_outbox b WHERE b.owner_id=sqlc.arg(owner_id)::uuid)
 OR EXISTS (SELECT 1 FROM user_categories u WHERE u.owner_id=sqlc.arg(owner_id)::uuid)
 OR EXISTS (SELECT 1 FROM classification_rules t WHERE t.owner_id=sqlc.arg(owner_id)::uuid))::boolean AS present;
