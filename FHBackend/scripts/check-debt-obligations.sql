WITH active AS (
    SELECT o.owner_id,o.debt_id,o.debt_installment_id,o.due_date,o.amount_mode,
           o.planned_amount-o.paid_amount AS remaining,i.terms_revision
    FROM scheduled_occurrences o JOIN debt_schedule_installments i
      ON i.owner_id=o.owner_id AND i.occurrence_id=o.id
    WHERE o.kind='DEBT' AND o.superseded_at IS NULL AND o.status_override IS NULL
      AND o.paid_amount<o.planned_amount
), latest AS (
    SELECT owner_id,debt_id,max(revision) AS revision
    FROM debt_terms_versions GROUP BY owner_id,debt_id
)
SELECT 'CHECK_STATEMENT' AS reason,a.debt_id,a.debt_installment_id,a.due_date,a.remaining,
       p.id AS fact_id,p.business_date
FROM active a JOIN debt_facts s ON s.owner_id=a.owner_id AND s.debt_id=a.debt_id
    AND s.revision=a.terms_revision AND s.kind='STATEMENT'
JOIN debt_facts p ON p.owner_id=s.owner_id AND p.debt_id=s.debt_id AND p.kind='PAYMENT'
    AND p.installment_id IS NULL AND p.revision<s.revision AND p.business_date>=s.business_date
WHERE NOT EXISTS (SELECT FROM debt_facts f WHERE f.owner_id=p.owner_id AND f.debt_id=p.debt_id
      AND f.kind='STATEMENT' AND jsonb_exists(f.details->'matched_payment_ids',p.id::text))
  AND NOT EXISTS (SELECT FROM ledger_transactions t WHERE t.owner_id=p.owner_id
      AND t.reverses_transaction_id=p.ledger_transaction_id)
UNION ALL
SELECT 'CHECK_RECONCILIATION',a.debt_id,a.debt_installment_id,a.due_date,a.remaining,
       r.id,r.business_date
FROM active a JOIN latest l ON l.owner_id=a.owner_id AND l.debt_id=a.debt_id
JOIN debt_facts r ON r.owner_id=l.owner_id AND r.debt_id=l.debt_id AND r.kind='RECONCILIATION'
    AND r.revision>l.revision AND r.amount<>0
WHERE a.amount_mode='ESTIMATED'
ORDER BY debt_id,due_date,business_date;
