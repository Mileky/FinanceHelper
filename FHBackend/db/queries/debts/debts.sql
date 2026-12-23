-- name: CreateDebt :exec
INSERT INTO debts(owner_id,id,liability_ledger_account_id,kind,name,creditor,timezone,
                 opening_date,opening_balance,opening_source,credit_limit)
VALUES (sqlc.arg(owner_id),sqlc.arg(id),sqlc.arg(id),sqlc.arg(kind),sqlc.arg(name),sqlc.arg(creditor),
        sqlc.arg(timezone),sqlc.arg(opening_date),sqlc.arg(opening_balance),sqlc.arg(opening_source),
        sqlc.narg(credit_limit));

-- name: LockDebt :one
SELECT id FROM debts WHERE owner_id=$1 AND id=$2 FOR UPDATE;

-- name: AdvanceDebt :execrows
UPDATE debts SET revision=revision+1,closed=sqlc.arg(closed)
WHERE owner_id=sqlc.arg(owner_id) AND id=sqlc.arg(id) AND revision=sqlc.arg(previous_revision)
  AND NOT closed;

-- name: AppendTerms :exec
INSERT INTO debt_terms_versions(owner_id,debt_id,revision,effective_from,source,snapshot,created_at)
VALUES (sqlc.arg(owner_id),sqlc.arg(debt_id),(sqlc.arg(snapshot)::jsonb->>'revision')::bigint,
        (sqlc.arg(snapshot)::jsonb->>'effective_from')::date,sqlc.arg(snapshot)::jsonb->>'source',
        sqlc.arg(snapshot)::jsonb,(sqlc.arg(snapshot)::jsonb->>'created_at')::timestamptz);

-- name: AppendFact :exec
INSERT INTO debt_facts(owner_id,debt_id,details) VALUES ($1,$2,$3);

-- name: AppendPaymentReversal :exec
INSERT INTO debt_payment_reversals(owner_id,debt_id,payment_id,revision,reversal_transaction_id,
                                   reason,replacement_id,created_at)
VALUES (sqlc.arg(owner_id),sqlc.arg(debt_id),sqlc.arg(payment_id),sqlc.arg(revision),
        sqlc.arg(reversal_transaction_id),sqlc.arg(reason),sqlc.narg(replacement_id),sqlc.arg(created_at));

-- name: DebtState :many
SELECT d.id,d.kind,d.name,d.creditor,d.timezone,d.opening_date,d.opening_balance,
       d.opening_source,d.credit_limit,d.revision,d.closed,b.normal_balance,
       coalesce((SELECT jsonb_agg(v.snapshot ORDER BY v.revision) FROM debt_terms_versions v
            WHERE v.owner_id=d.owner_id AND v.debt_id=d.id),'[]'::jsonb)::jsonb AS versions,
       coalesce((SELECT jsonb_agg(f.details ORDER BY f.revision) FROM debt_facts f
            WHERE f.owner_id=d.owner_id AND f.debt_id=d.id),'[]'::jsonb)::jsonb AS facts,
       (SELECT jsonb_object_agg(r.payment_id, jsonb_build_object(
            'revision',r.revision,'reversal_transaction_id',r.reversal_transaction_id,
            'reason',r.reason,'replacement_id',r.replacement_id,'created_at',r.created_at))
        FROM debt_payment_reversals r WHERE r.owner_id=d.owner_id AND r.debt_id=d.id)::jsonb AS reversals
FROM debts d JOIN ledger_balances b ON b.owner_id=d.owner_id AND b.ledger_account_id=d.liability_ledger_account_id
WHERE d.owner_id=sqlc.arg(owner_id)
ORDER BY d.id;

-- name: DebtPageIDs :one
SELECT ARRAY(
    SELECT d.id FROM debts d
    WHERE d.owner_id=sqlc.arg(owner_id)
        AND d.id>coalesce(sqlc.narg(cursor_id)::uuid,'00000000-0000-0000-0000-000000000000'::uuid)
    ORDER BY d.id LIMIT sqlc.arg(max_rows)::int
)::uuid[] AS ids
WHERE sqlc.narg(cursor_id)::uuid IS NULL OR EXISTS (
    SELECT 1 FROM debts c WHERE c.owner_id=sqlc.arg(owner_id) AND c.id=sqlc.narg(cursor_id)
);

-- name: DebtDetails :many
SELECT d.id,d.kind,d.name,d.creditor,d.timezone,d.opening_date,d.opening_balance,
       d.opening_source,d.credit_limit,d.revision,d.closed,b.normal_balance,
       coalesce((SELECT jsonb_agg(v.snapshot ORDER BY v.revision) FROM debt_terms_versions v
            WHERE v.owner_id=d.owner_id AND v.debt_id=d.id),'[]'::jsonb)::jsonb AS versions,
       coalesce((SELECT jsonb_agg(f.details ORDER BY f.revision) FROM debt_facts f
            WHERE f.owner_id=d.owner_id AND f.debt_id=d.id),'[]'::jsonb)::jsonb AS facts,
       (SELECT jsonb_object_agg(r.payment_id, jsonb_build_object(
            'revision',r.revision,'reversal_transaction_id',r.reversal_transaction_id,
            'reason',r.reason,'replacement_id',r.replacement_id,'created_at',r.created_at))
        FROM debt_payment_reversals r WHERE r.owner_id=d.owner_id AND r.debt_id=d.id)::jsonb AS reversals
FROM debts d JOIN ledger_balances b ON b.owner_id=d.owner_id AND b.ledger_account_id=d.liability_ledger_account_id
WHERE d.owner_id=sqlc.arg(owner_id) AND d.id=ANY(sqlc.arg(ids)::uuid[])
ORDER BY d.id;

-- name: Historical :one
SELECT coalesce((
    SELECT sum(CASE WHEN e.side='CREDIT' THEN e.amount ELSE -e.amount END)
    FROM ledger_entries e JOIN ledger_transactions t ON t.owner_id=e.owner_id AND t.id=e.ledger_transaction_id
    WHERE e.owner_id=d.owner_id AND e.ledger_account_id=d.liability_ledger_account_id
        AND t.business_date<=sqlc.arg(as_of)::date
),0)::numeric AS balance FROM debts d WHERE d.owner_id=sqlc.arg(owner_id) AND d.id=sqlc.arg(id);

-- name: AppendScenario :exec
INSERT INTO debt_scenarios(owner_id,id,parent_id,snapshot,created_at)
VALUES (sqlc.arg(owner_id),(sqlc.arg(snapshot)::jsonb->>'id')::uuid,(sqlc.arg(snapshot)::jsonb->>'parent_id')::uuid,
        sqlc.arg(snapshot)::jsonb,(sqlc.arg(snapshot)::jsonb->>'created_at')::timestamptz);

-- name: Scenario :one
SELECT snapshot FROM debt_scenarios WHERE owner_id=$1 AND id=$2;

-- name: ScenarioPageIDs :one
SELECT ARRAY(
    SELECT s.id FROM debt_scenarios s WHERE s.owner_id=sqlc.arg(owner_id)
        AND (s.created_at,s.id)<(coalesce(c.created_at,'infinity'::timestamptz),c.id)
    ORDER BY s.created_at DESC,s.id DESC LIMIT sqlc.arg(max_rows)::int
)::uuid[] AS ids
FROM (SELECT sqlc.narg(cursor_id)::uuid AS id) anchor
LEFT JOIN debt_scenarios c ON c.owner_id=sqlc.arg(owner_id) AND c.id=anchor.id
WHERE anchor.id IS NULL OR c.id IS NOT NULL;

-- name: ScenarioDetails :many
SELECT s.snapshot FROM debt_scenarios s
WHERE s.owner_id=sqlc.arg(owner_id) AND s.id=ANY(sqlc.arg(ids)::uuid[])
ORDER BY s.created_at DESC,s.id DESC;

-- name: DebtDataPresent :one
SELECT (EXISTS (SELECT 1 FROM debts d WHERE d.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM debt_terms_versions v WHERE v.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM debt_schedule_installments i WHERE i.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM debt_facts f WHERE f.owner_id=sqlc.arg(owner_id)::uuid)
    OR EXISTS (SELECT 1 FROM debt_scenarios s WHERE s.owner_id=sqlc.arg(owner_id)::uuid))::boolean AS present;
