WITH assets AS (
    SELECT a.owner_id, a.id, a.ledger_account_id, a.opening_balance, a.opening_date,
           l.created_at, coalesce(nullif(u.timezone, ''), 'UTC') AS zone
    FROM financial_accounts a
    JOIN users u ON u.id = a.owner_id
    JOIN ledger_accounts l ON l.owner_id = a.owner_id AND l.id = a.ledger_account_id
), candidates AS (
    SELECT a.owner_id, a.ledger_account_id, t.sequence, t.source_kind,
           t.business_date, t.posted_at, (t.posted_at AT TIME ZONE a.zone)::date AS posted_day,
           r.sequence AS reversed_by,
           sum(CASE WHEN e.side = 'DEBIT' THEN e.amount ELSE -e.amount END) AS delta
    FROM assets a
    JOIN ledger_entries e ON e.owner_id = a.owner_id AND e.ledger_account_id = a.ledger_account_id
    JOIN ledger_transactions t ON t.owner_id = e.owner_id AND t.id = e.ledger_transaction_id
    LEFT JOIN ledger_transactions r ON r.owner_id = t.owner_id AND r.reverses_transaction_id = t.id
    WHERE t.reverses_transaction_id IS NULL
      AND t.source_kind IN ('opening', 'operation', 'adjustment', 'debt.payment')
      AND (t.business_date > (t.posted_at AT TIME ZONE a.zone)::date
           OR (t.source_kind = 'adjustment' AND t.business_date < (t.posted_at AT TIME ZONE a.zone)::date))
    GROUP BY a.owner_id, a.ledger_account_id, t.id, a.zone, r.sequence

    UNION ALL

    SELECT a.owner_id, a.ledger_account_id, NULL, 'zero_opening',
           coalesce(first_change.old_date, a.opening_date), a.created_at,
           (a.created_at AT TIME ZONE a.zone)::date, NULL, 0
    FROM assets a
    LEFT JOIN LATERAL (
        SELECT h.old_date, h.old_balance
        FROM account_opening_revisions h
        WHERE h.owner_id = a.owner_id AND h.account_id = a.id
        ORDER BY h.old_date DESC LIMIT 1
    ) first_change ON true
    WHERE coalesce(first_change.old_balance, a.opening_balance) = 0
      AND coalesce(first_change.old_date, a.opening_date) > (a.created_at AT TIME ZONE a.zone)::date
)
SELECT CASE WHEN c.business_date < c.posted_day THEN 'A01' ELSE 'A02' END AS finding,
       c.sequence, c.source_kind, c.business_date,
       c.posted_at AT TIME ZONE 'UTC' AS posted_utc, c.posted_day, c.reversed_by,
       prior.on_date AS on_date_before, prior.current AS current_before, c.delta,
       prior.on_date + c.delta AS on_date_after, prior.current + c.delta AS current_after,
       prior.on_posted_day + CASE WHEN c.business_date <= c.posted_day THEN c.delta ELSE 0 END AS on_posted_day_after
FROM candidates c
CROSS JOIN LATERAL (
    SELECT coalesce(sum(CASE WHEN e.side = 'DEBIT' THEN e.amount ELSE -e.amount END)
                    FILTER (WHERE t.business_date <= c.business_date), 0) AS on_date,
           coalesce(sum(CASE WHEN e.side = 'DEBIT' THEN e.amount ELSE -e.amount END)
                    FILTER (WHERE t.business_date <= c.posted_day), 0) AS on_posted_day,
           coalesce(sum(CASE WHEN e.side = 'DEBIT' THEN e.amount ELSE -e.amount END), 0) AS current
    FROM ledger_entries e
    JOIN ledger_transactions t ON t.owner_id = e.owner_id AND t.id = e.ledger_transaction_id
    WHERE e.owner_id = c.owner_id AND e.ledger_account_id = c.ledger_account_id
      AND t.sequence < c.sequence
) prior
ORDER BY c.sequence, c.posted_at, c.delta;
