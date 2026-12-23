-- name: CreateFinancialAccount :exec
INSERT INTO financial_accounts (id, owner_id, name, kind, opening_date, opening_balance, ledger_account_id)
VALUES ($1, $2, $3, $4, $5, $6, $7);

-- name: LockFinancialAccounts :many
SELECT id FROM financial_accounts
WHERE owner_id = $1 AND id = ANY(sqlc.arg(ids)::uuid[])
ORDER BY id FOR UPDATE;

-- name: FinancialAccountsByID :many
SELECT sqlc.embed(a), b.normal_balance, b.version AS balance_version,
    coalesce((SELECT sum(f.allocated_amount) FROM fund_allocations f
        WHERE f.owner_id=a.owner_id AND f.financial_account_id=a.id),0)::numeric AS reserved
FROM financial_accounts a
JOIN ledger_balances b ON b.owner_id = a.owner_id AND b.ledger_account_id = a.ledger_account_id
WHERE a.owner_id = $1 AND a.id = ANY(sqlc.arg(ids)::uuid[]);

-- name: ListFinancialAccounts :many
SELECT sqlc.embed(a), b.normal_balance, b.version AS balance_version,
    coalesce((SELECT sum(f.allocated_amount) FROM fund_allocations f
        WHERE f.owner_id=a.owner_id AND f.financial_account_id=a.id),0)::numeric AS reserved
FROM financial_accounts a
JOIN ledger_balances b ON b.owner_id = a.owner_id AND b.ledger_account_id = a.ledger_account_id
WHERE a.owner_id = sqlc.arg(owner_id)
    AND (a.archived_at IS NULL OR sqlc.arg(include_archived)::boolean)
    AND (sqlc.narg(kind)::text IS NULL OR a.kind = sqlc.narg(kind))
    AND (sqlc.narg(after_id)::uuid IS NULL OR a.id > sqlc.narg(after_id))
ORDER BY a.id
LIMIT sqlc.arg(page_size)::integer;

-- name: EditFinancialAccount :execrows
UPDATE financial_accounts
SET name = $3, kind = $4, revision = revision + 1
WHERE owner_id = $1 AND id = $2 AND archived_at IS NULL;

-- name: ArchiveFinancialAccount :execrows
UPDATE financial_accounts
SET archived_at = clock_timestamp(), revision = revision + 1
WHERE owner_id = $1 AND id = $2 AND archived_at IS NULL;

-- name: AccountArchiveLinks :many
WITH active_rules AS (
    SELECT r.id, r.version
    FROM recurrence_rules r
    WHERE r.owner_id = sqlc.arg(owner_id) AND r.account_id = sqlc.arg(account_id)
      AND r.status = 'ACTIVE'
      AND (r.end_date IS NULL OR r.end_date >= timezone(r.timezone, sqlc.arg(archive_at)::timestamptz)::date)
      AND NOT EXISTS (
          SELECT FROM recurrence_rules newer
          WHERE newer.owner_id = r.owner_id AND newer.id = r.id AND newer.version > r.version
      )
), unpaid AS (
    SELECT o.id, o.revision, d.id AS debt_id, d.revision AS debt_revision
    FROM scheduled_occurrences o
    LEFT JOIN debts d ON d.owner_id = o.owner_id AND d.id = o.debt_id AND NOT d.closed
    WHERE o.owner_id = sqlc.arg(owner_id) AND o.account_id = sqlc.arg(account_id)
      AND o.superseded_at IS NULL AND o.status_override IS NULL AND o.paid_amount < o.planned_amount
      AND NOT EXISTS (SELECT FROM active_rules r WHERE r.id = o.recurrence_rule_id)
)
SELECT 'RECURRENCE'::text AS kind, r.id AS link_id, r.version AS revision FROM active_rules r
UNION ALL
SELECT 'OCCURRENCE', o.id, o.revision FROM unpaid o WHERE o.debt_id IS NULL
UNION ALL
SELECT DISTINCT 'DEBT', o.debt_id, o.debt_revision FROM unpaid o WHERE o.debt_id IS NOT NULL
UNION ALL
SELECT CASE WHEN f.goal_id IS NULL THEN 'RESERVE' ELSE 'GOAL' END, coalesce(f.goal_id, f.id), f.revision
FROM fund_allocations f
WHERE f.owner_id = sqlc.arg(owner_id) AND f.financial_account_id = sqlc.arg(account_id)
  AND f.allocated_amount > 0
UNION ALL
SELECT 'IMPORT_BATCH', b.id, b.revision
FROM import_batches b
WHERE b.owner_id = sqlc.arg(owner_id) AND b.status IN ('PREVIEW', 'PROCESSING', 'PARTIAL')
  AND EXISTS (
      SELECT FROM import_rows i
      WHERE i.owner_id = b.owner_id AND i.batch_id = b.id
        AND i.status IN ('READY', 'NEEDS_REVIEW', 'QUEUED', 'FAILED')
        AND sqlc.arg(account_id)::uuid::text IN (
            i.details->'decision'->>'account_id', i.details->'decision'->>'target_account_id'
        )
  )
ORDER BY kind, link_id;
