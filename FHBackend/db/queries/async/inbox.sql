-- name: LockOwner :one
SELECT id FROM users WHERE id = $1 FOR KEY SHARE;

-- name: RecordApproval :execrows
INSERT INTO analytics_plan_approvals(owner_id,plan_id,event_id)
SELECT p.owner_id,p.id,sqlc.arg(event_id)::uuid FROM plan_versions p
WHERE p.owner_id=sqlc.arg(owner_id) AND p.id=sqlc.arg(plan_id)
    AND p.status='APPROVED' AND p.revision=sqlc.arg(revision);

-- name: RecordDebtPayment :execrows
INSERT INTO analytics_debt_payments(owner_id,debt_id,payment_id,event_id)
SELECT f.owner_id,f.debt_id,f.id,sqlc.arg(event_id)::uuid FROM debt_facts f
WHERE f.owner_id=sqlc.arg(owner_id) AND f.id=sqlc.arg(payment_id)
    AND f.kind='PAYMENT' AND f.revision=sqlc.arg(revision);

-- name: RememberEvent :execrows
INSERT INTO processed_inbox_events(consumer, event_id, owner_id)
VALUES ($1, $2, $3) ON CONFLICT (consumer, event_id) DO NOTHING;

-- name: SetImportPhase :exec
UPDATE import_deliveries d SET phase=sqlc.arg(phase),changed_at=clock_timestamp()
FROM import_batches b
WHERE d.event_id=sqlc.arg(event_id) AND d.owner_id=sqlc.arg(owner_id)
    AND d.batch_id=sqlc.arg(batch_id) AND d.revision=sqlc.arg(revision)
    AND b.owner_id=d.owner_id AND b.id=d.batch_id AND b.revision=d.revision
    AND b.status='PROCESSING';

-- name: RecordLedgerFact :execrows
INSERT INTO analytics_ledger_facts(owner_id, command_id, command_kind, posted_at, event_id)
SELECT a.owner_id, a.command_id, a.command_kind, a.posted_at, sqlc.arg(event_id)::uuid
FROM ledger_audit a
WHERE a.owner_id=sqlc.arg(owner_id) AND a.command_id=sqlc.arg(command_id);

-- name: ProjectOperation :execrows
INSERT INTO analytics_operations(owner_id, operation_id, revision, business_date, kind, amount, active, event_id)
SELECT o.owner_id, o.id, o.revision, o.business_date, o.kind, o.amount, o.deleted_at IS NULL, sqlc.arg(event_id)::uuid
FROM financial_operations o WHERE o.owner_id=sqlc.arg(owner_id) AND o.id=sqlc.arg(operation_id)
    AND o.revision=sqlc.arg(revision)
ON CONFLICT (owner_id, operation_id) DO UPDATE
SET revision=EXCLUDED.revision, business_date=EXCLUDED.business_date, kind=EXCLUDED.kind,
    amount=EXCLUDED.amount, active=EXCLUDED.active, event_id=EXCLUDED.event_id
WHERE analytics_operations.revision < EXCLUDED.revision;

-- name: HasNewerRevision :one
SELECT EXISTS (SELECT 1 FROM financial_operations o
    WHERE o.owner_id=$1 AND o.id=$2 AND o.revision>$3);

-- name: RecordOccurrence :execrows
INSERT INTO scheduler_occurrences(job, slot, event_id)
SELECT s.job, s.slot_at, sqlc.arg(event_id)::uuid FROM scheduler_slots s
WHERE s.id=sqlc.arg(slot_id) AND s.job=sqlc.arg(job) AND s.slot_at=sqlc.arg(slot_at)
ON CONFLICT (job, slot) DO NOTHING;
