WITH history AS (
    SELECT v.*, lag(revision) OVER w AS prior_revision,
           lag(effective_from) OVER w AS prior_effective,
           lag(snapshot->'terms'->>'annual_rate') OVER w AS prior_rate
    FROM debt_terms_versions v
    WINDOW w AS (PARTITION BY owner_id, debt_id ORDER BY revision)
), candidates AS (
    SELECT h.*, d.opening_balance,
           coalesce((SELECT max((item->>'due_date')::date)
                     FROM jsonb_array_elements(h.snapshot->'items') item
                     WHERE (item->>'due_date')::date <= h.effective_from), d.opening_date) AS period_start
    FROM history h
    JOIN debts d ON d.owner_id=h.owner_id AND d.id=h.debt_id
    WHERE h.prior_revision IS NOT NULL AND h.snapshot->>'calculator_version' IS NULL
      AND (h.source IN ('CALCULATED','EARLY') OR h.snapshot->'alternative'->'installments' IS NOT NULL)
)
SELECT c.debt_id, c.prior_revision, c.revision, c.source,
       c.period_start, c.prior_effective, c.effective_from,
       c.prior_rate, c.snapshot->'terms'->>'annual_rate' AS annual_rate,
       c.opening_balance + facts.delta AS principal_at_change,
       facts.payments, facts.early_principal, facts.paid_interest,
       q.kind, q.next_due, q.quoted_interest
FROM candidates c
CROSS JOIN LATERAL (
    SELECT coalesce(sum(CASE f.kind WHEN 'PAYMENT' THEN -f.principal
               WHEN 'RECONCILIATION' THEN f.amount WHEN 'PURCHASE' THEN f.amount
               WHEN 'REFUND' THEN -f.amount ELSE 0 END),0) AS delta,
           count(*) FILTER (WHERE f.kind='PAYMENT' AND f.business_date>=c.period_start) AS payments,
           coalesce(sum(f.early_amount) FILTER (WHERE f.business_date>=c.period_start),0) AS early_principal,
           coalesce(sum(f.interest) FILTER (WHERE f.business_date>=c.period_start),0) AS paid_interest
    FROM debt_facts f WHERE f.owner_id=c.owner_id AND f.debt_id=c.debt_id
        AND f.revision<=c.revision AND f.business_date<=c.effective_from
) facts
CROSS JOIN LATERAL (
    SELECT CASE WHEN c.snapshot ? 'alternative' THEN 'ALTERNATIVE' ELSE 'SCHEDULE' END AS kind,
           (x->>'due_date')::date AS next_due,
           coalesce(x->>'interest', x->'split'->>'interest')::numeric AS quoted_interest
    FROM jsonb_array_elements(coalesce(c.snapshot->'alternative'->'installments',c.snapshot->'items')) x
    WHERE (x->>'due_date')::date>c.effective_from
    ORDER BY next_due LIMIT 1
) q
ORDER BY c.debt_id, c.revision;
