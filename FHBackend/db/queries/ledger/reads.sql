-- name: ReadLedgerBalance :one
WITH actor AS (
    SELECT EXISTS (
        SELECT 1 FROM auth_sessions s
        JOIN users u ON u.id = s.user_id
        WHERE s.user_id = sqlc.arg(owner_id)::uuid AND s.id = sqlc.arg(session_id)::uuid
          AND s.revoked_at IS NULL AND s.expires_at > clock_timestamp()
          AND u.status = 'active' AND u.email_verified_at IS NOT NULL
    ) AS authorized
)
SELECT actor.authorized::boolean AS authorized,
       (a.id IS NOT NULL)::boolean AS account_found,
       CASE WHEN sqlc.narg(business_date)::date IS NULL THEN b.normal_balance
            ELSE COALESCE((
                SELECT sum(CASE WHEN e.side = a.normal_side THEN e.amount ELSE -e.amount END)
                FROM ledger_entries e
                JOIN ledger_transactions t ON t.owner_id = e.owner_id AND t.id = e.ledger_transaction_id
                WHERE e.owner_id = a.owner_id AND e.ledger_account_id = a.id
                  AND t.business_date <= sqlc.narg(business_date)::date
                  AND (sqlc.narg(known_at)::timestamptz IS NULL OR t.posted_at <= sqlc.narg(known_at)::timestamptz)
            ), 0)
       END::numeric AS amount
FROM actor
LEFT JOIN ledger_accounts a ON actor.authorized
    AND a.owner_id = sqlc.arg(owner_id)::uuid AND a.id = sqlc.arg(account_id)::uuid
LEFT JOIN ledger_balances b ON b.owner_id = a.owner_id AND b.ledger_account_id = a.id;

-- name: ReconcileLedger :many
WITH account_totals AS (
    SELECT a.owner_id, a.id,
           COALESCE(sum(CASE WHEN e.side = a.normal_side THEN e.amount ELSE -e.amount END), 0) AS balance,
           COALESCE(max(t.sequence), 0) AS last_sequence
    FROM ledger_accounts a
    LEFT JOIN ledger_entries e ON e.owner_id = a.owner_id AND e.ledger_account_id = a.id
    LEFT JOIN ledger_transactions t ON t.owner_id = e.owner_id AND t.id = e.ledger_transaction_id
    GROUP BY a.owner_id, a.id
), mirror_lines AS (
    SELECT r.id AS reversal_id, e.ledger_account_id,
           CASE e.side WHEN 'DEBIT' THEN 'CREDIT' ELSE 'DEBIT' END AS side,
           e.amount, 1 AS weight
    FROM ledger_transactions r
    JOIN ledger_entries e ON e.owner_id = r.owner_id AND e.ledger_transaction_id = r.reverses_transaction_id
    UNION ALL
    SELECT r.id, e.ledger_account_id, e.side, e.amount, -1
    FROM ledger_transactions r
    JOIN ledger_entries e ON e.owner_id = r.owner_id AND e.ledger_transaction_id = r.id
    WHERE r.reverses_transaction_id IS NOT NULL
), issues AS (
    SELECT 'account_owner'::text AS kind, a.id AS record_id
    FROM ledger_accounts a
    LEFT JOIN users u ON u.id = a.owner_id
    WHERE u.id IS NULL
    UNION ALL
    SELECT 'account_type', a.id
    FROM ledger_accounts a
    WHERE a.account_type NOT IN ('ASSET','LIABILITY','EQUITY','INCOME','EXPENSE')
       OR a.normal_side <> CASE WHEN a.account_type IN ('ASSET','EXPENSE') THEN 'DEBIT' ELSE 'CREDIT' END
       OR a.technical <> (a.account_type IN ('EQUITY','INCOME','EXPENSE'))
    UNION ALL
    SELECT 'transaction_owner', t.id
    FROM ledger_transactions t
    LEFT JOIN users u ON u.id = t.owner_id
    WHERE u.id IS NULL
    UNION ALL
    SELECT 'transaction_header', t.id
    FROM ledger_transactions t
    WHERE t.currency <> 'RUB' OR btrim(t.source_kind) = ''
       OR NOT isfinite(t.business_date) OR NOT isfinite(t.posted_at)
       OR (t.reverses_transaction_id IS NOT NULL AND t.replaces_transaction_id IS NOT NULL)
    UNION ALL
    SELECT 'entry_reference', e.id
    FROM ledger_entries e
    LEFT JOIN ledger_accounts a ON a.owner_id = e.owner_id AND a.id = e.ledger_account_id
    LEFT JOIN ledger_transactions t ON t.owner_id = e.owner_id AND t.id = e.ledger_transaction_id
    WHERE a.id IS NULL OR t.id IS NULL
    UNION ALL
    SELECT 'entry_value', e.id
    FROM ledger_entries e
    WHERE e.side NOT IN ('DEBIT','CREDIT') OR e.amount <= 0 OR e.amount >= 'Infinity'::numeric
    UNION ALL
    SELECT 'unbalanced_transaction', t.id
    FROM ledger_transactions t
    LEFT JOIN ledger_entries e ON e.owner_id = t.owner_id AND e.ledger_transaction_id = t.id
    GROUP BY t.id
    HAVING count(DISTINCT e.ledger_account_id) < 2
        OR sum(CASE e.side WHEN 'DEBIT' THEN e.amount ELSE -e.amount END) <> 0
    UNION ALL
    SELECT 'reversal_reference', r.id
    FROM ledger_transactions r
    LEFT JOIN ledger_transactions t ON t.owner_id = r.owner_id AND t.id = r.reverses_transaction_id
    WHERE r.reverses_transaction_id IS NOT NULL
      AND (t.id IS NULL OR t.sequence >= r.sequence OR r.posted_at < t.posted_at
           OR t.reverses_transaction_id IS NOT NULL
           OR t.business_date <> r.business_date OR t.source_kind <> r.source_kind OR t.source_id <> r.source_id)
    UNION ALL
    SELECT 'reversal_entries', m.reversal_id
    FROM mirror_lines m
    GROUP BY m.reversal_id, m.ledger_account_id, m.side, m.amount
    HAVING sum(m.weight) <> 0
    UNION ALL
    SELECT 'replacement_reference', n.id
    FROM ledger_transactions n
    LEFT JOIN ledger_transactions t ON t.owner_id = n.owner_id AND t.id = n.replaces_transaction_id
    LEFT JOIN ledger_transactions r ON r.owner_id = n.owner_id AND r.reverses_transaction_id = t.id
    WHERE n.replaces_transaction_id IS NOT NULL
      AND (t.id IS NULL OR t.sequence >= n.sequence OR n.posted_at < t.posted_at
           OR t.reverses_transaction_id IS NOT NULL
           OR t.source_kind <> n.source_kind OR t.source_id <> n.source_id
           OR r.id IS NULL OR r.posting_xid <> n.posting_xid OR r.posted_at <> n.posted_at)
    UNION ALL
    SELECT 'audit_reference', l.command_id
    FROM ledger_audit l
    LEFT JOIN ledger_transactions r ON r.owner_id = l.owner_id AND r.id = l.reversal_transaction_id
    LEFT JOIN ledger_transactions n ON n.owner_id = l.owner_id AND n.id = l.transaction_id
    WHERE (l.command_kind IN ('reverse','replace') AND (
               r.posted_at IS DISTINCT FROM l.posted_at OR r.replaces_transaction_id IS NOT NULL
               OR r.reverses_transaction_id IS DISTINCT FROM l.original_transaction_id))
       OR (l.command_kind IN ('post','replace') AND (
               n.posted_at IS DISTINCT FROM l.posted_at OR n.reverses_transaction_id IS NOT NULL
               OR n.replaces_transaction_id IS DISTINCT FROM l.original_transaction_id))
    UNION ALL
    SELECT 'balance_missing', a.id
    FROM ledger_accounts a
    LEFT JOIN ledger_balances b ON b.owner_id = a.owner_id AND b.ledger_account_id = a.id
    WHERE b.ledger_account_id IS NULL
    UNION ALL
    SELECT 'balance_reference', b.ledger_account_id
    FROM ledger_balances b
    LEFT JOIN ledger_accounts a ON a.owner_id = b.owner_id AND a.id = b.ledger_account_id
    WHERE a.id IS NULL
    UNION ALL
    SELECT 'balance_mismatch', b.ledger_account_id
    FROM ledger_balances b
    JOIN account_totals a ON a.owner_id = b.owner_id AND a.id = b.ledger_account_id
    WHERE b.normal_balance IS DISTINCT FROM a.balance OR b.last_ledger_sequence IS DISTINCT FROM a.last_sequence
)
SELECT DISTINCT i.kind::text AS kind, i.record_id::uuid AS record_id
FROM issues i ORDER BY kind, record_id;

-- name: LedgerDataPresent :one
SELECT (EXISTS (SELECT 1 FROM ledger_accounts a WHERE a.owner_id = $1)
    OR EXISTS (SELECT 1 FROM ledger_transactions t WHERE t.owner_id = $1)
    OR EXISTS (SELECT 1 FROM ledger_entries e WHERE e.owner_id = $1)
    OR EXISTS (SELECT 1 FROM ledger_balances b WHERE b.owner_id = $1)
    OR EXISTS (SELECT 1 FROM ledger_commands c WHERE c.owner_id = $1)
    OR EXISTS (SELECT 1 FROM ledger_audit l WHERE l.owner_id = $1)
    OR EXISTS (SELECT 1 FROM ledger_outbox o WHERE o.owner_id = $1))::boolean AS present;
