-- name: Rules :many
SELECT r.id,r.target_user_category_id,r.merchant,r.description,r.mcc,r.priority,c.kind
FROM classification_rules r JOIN user_categories c ON c.owner_id=r.owner_id AND c.id=r.target_user_category_id
WHERE r.owner_id=$1 AND c.archived_at IS NULL AND r.enabled ORDER BY r.id;

-- name: Matches :many
WITH src AS MATERIALIZED (
  SELECT (x.item->>'num')::int AS num,(x.item->>'account')::uuid AS account,(x.item->>'card')::uuid AS card,
         (x.item->>'dt')::date AS dt,(x.item->>'amount')::numeric AS amount,x.item->>'direction' AS direction,
         x.item->>'external_id' AS external_id,x.item->>'merchant' AS merchant,x.item->>'description' AS description
  FROM jsonb_array_elements(sqlc.arg(lines)::jsonb) AS x(item)
)
SELECT s.num::integer AS line_no, CASE WHEN c.kind IN ('SIMILAR','OPERATION','DEBT_PAYMENT','TRANSFER','CARD_PURCHASE','CARD_REFUND','REFUND') AND EXISTS (
    SELECT FROM import_references f WHERE f.owner_id=sqlc.arg(owner_id)
    AND f.batch_id=sqlc.arg(batch_id)::uuid AND f.fact_id=c.id) THEN 'BATCH_FACT'
    ELSE c.kind END::text AS kind,c.id::uuid AS fact_id,c.rev::bigint AS revision
FROM src s CROSS JOIN LATERAL (
    SELECT 'EXACT' AS kind,r.fact_id AS id,0::bigint AS rev FROM import_references r
      WHERE r.owner_id=sqlc.arg(owner_id) AND r.source_hash=sqlc.arg(source_hash) AND r.sheet=sqlc.arg(sheet) AND r.line_no=s.num
    UNION ALL
    SELECT 'EXTERNAL_ID',r.fact_id,0 FROM import_references r
      WHERE r.owner_id=sqlc.arg(owner_id) AND (r.account_id=s.account OR r.card_id=s.card) AND r.external_id=s.external_id
    UNION ALL
    SELECT 'EXTERNAL_ID',f.id,f.revision FROM debt_facts f
      WHERE f.owner_id=sqlc.arg(owner_id) AND f.external_id=s.external_id
        AND ((f.account_id=s.account AND f.kind IN ('PAYMENT','REFUND'))
          OR (f.debt_id=s.card AND (f.kind IN ('PAYMENT','PURCHASE') OR (f.kind='REFUND' AND f.account_id IS NULL))))
    UNION ALL
    (SELECT CASE WHEN o.kind='TRANSFER' THEN 'TRANSFER' WHEN
         (s.merchant<>'' AND lower(o.merchant)=lower(s.merchant)) OR
         (s.description<>'' AND lower(o.description)=lower(s.description)) THEN 'SIMILAR' ELSE 'OPERATION' END,
         o.id,o.revision FROM financial_operations o
     WHERE o.owner_id=sqlc.arg(owner_id) AND o.business_date=s.dt AND o.amount=s.amount AND o.deleted_at IS NULL
       AND ((o.account_id=s.account AND ((s.direction='EXPENSE' AND o.kind IN ('EXPENSE','TRANSFER'))
         OR (s.direction='INCOME' AND o.kind IN ('INCOME','REFUND'))))
         OR (s.direction='INCOME' AND o.target_account_id=s.account))
     ORDER BY o.id LIMIT 5)
    UNION ALL
    (SELECT CASE WHEN f.kind='PAYMENT' THEN 'DEBT_PAYMENT' WHEN f.kind='PURCHASE' THEN 'CARD_PURCHASE'
          WHEN f.account_id IS NULL THEN 'CARD_REFUND' ELSE 'REFUND' END, f.id,f.revision
       FROM active_debt_facts f
      WHERE f.owner_id=sqlc.arg(owner_id) AND f.amount=s.amount AND f.business_date=s.dt
        AND ((f.account_id=s.account AND ((f.kind='PAYMENT' AND s.direction='EXPENSE')
              OR (f.kind='REFUND' AND s.direction='INCOME')))
          OR (f.debt_id=s.card AND ((f.kind='PURCHASE' AND s.direction='EXPENSE')
              OR (s.direction='INCOME' AND (f.kind='PAYMENT' OR (f.kind='REFUND' AND f.account_id IS NULL))))))
      ORDER BY f.id LIMIT 5)
    UNION ALL
    (SELECT 'CARD_ORIGINAL',f.id,f.revision FROM debt_facts f
      WHERE f.owner_id=sqlc.arg(owner_id) AND f.debt_id=s.card AND s.direction='INCOME'
        AND f.kind='PURCHASE' AND f.amount>=s.amount AND f.business_date<=s.dt
      ORDER BY f.business_date DESC,f.id LIMIT 3)
    UNION ALL
    (SELECT 'PURCHASE',o.id,o.revision FROM financial_operations o
      WHERE o.owner_id=sqlc.arg(owner_id) AND s.direction='INCOME' AND s.merchant<>'' AND lower(o.merchant)=lower(s.merchant)
        AND o.kind='EXPENSE' AND o.amount>=s.amount AND o.deleted_at IS NULL AND o.account_id=s.account
        AND o.business_date<=s.dt ORDER BY o.business_date DESC,o.id LIMIT 3)
    UNION ALL
    (SELECT CASE WHEN o.kind='DEBT' THEN 'INSTALLMENT' ELSE 'OCCURRENCE' END,o.id,o.revision
       FROM scheduled_occurrences o WHERE o.owner_id=sqlc.arg(owner_id) AND s.card IS NULL AND o.kind IN ('RECURRING','DEBT')
       AND o.direction=s.direction AND o.due_date=s.dt AND (o.account_id=s.account OR o.account_id IS NULL)
       AND o.planned_amount-o.paid_amount=s.amount AND o.status_override IS NULL AND o.superseded_at IS NULL
       ORDER BY o.id LIMIT 5)
) c ORDER BY 1,2,3;

-- name: ExistingFact :one
SELECT o.id,o.kind,o.account_id,o.target_account_id,o.revision
FROM financial_operations o
WHERE o.owner_id=sqlc.arg(owner_id) AND o.id=sqlc.arg(id) AND o.deleted_at IS NULL
    AND o.business_date=sqlc.arg(dt)::date AND o.amount=sqlc.arg(amount)::numeric FOR SHARE;

-- name: ExistingDebtFact :one
SELECT f.id::uuid AS id FROM active_debt_facts f
WHERE f.owner_id=sqlc.arg(owner_id)::uuid AND f.id=sqlc.arg(id)::uuid
    AND f.business_date=sqlc.arg(dt)::date AND f.amount=sqlc.arg(amount)::numeric
    AND ((f.account_id=sqlc.narg(account_id)::uuid AND
            ((sqlc.arg(kind)::text='DEBT_PAYMENT' AND f.kind='PAYMENT') OR (sqlc.arg(kind)='REFUND' AND f.kind='REFUND')))
      OR (f.debt_id=sqlc.narg(card_id)::uuid AND
            ((sqlc.arg(kind)='CARD_PURCHASE' AND f.kind='PURCHASE')
              OR (sqlc.arg(kind)='CARD_REFUND' AND f.kind='REFUND' AND f.account_id IS NULL)
              OR (sqlc.arg(kind)='DEBT_PAYMENT' AND f.kind='PAYMENT'))));

-- name: Card :one
SELECT revision,opening_date,closed FROM debts WHERE owner_id=$1 AND id=$2 AND kind='CARD';

-- name: CardPostingRevision :one
SELECT d.revision FROM debts d
WHERE d.owner_id=sqlc.arg(owner_id) AND d.id=sqlc.arg(card_id) AND d.kind='CARD' AND NOT d.closed
  AND d.revision - sqlc.arg(initial_revision)::bigint = (
    SELECT count(*) FROM debt_facts f
    WHERE f.owner_id=d.owner_id AND f.debt_id=d.id AND f.revision>sqlc.arg(initial_revision)
      AND EXISTS (
        SELECT FROM import_references r
        JOIN import_rows i ON i.owner_id=r.owner_id AND i.batch_id=r.batch_id AND i.line_no=r.line_no
        WHERE r.owner_id=d.owner_id AND r.batch_id=sqlc.arg(batch_id)::uuid AND r.fact_id=f.id
          AND i.status='CREATED'
      )
  ) FOR UPDATE;

-- name: CardPurchaseID :one
SELECT f.id FROM import_rows r JOIN debt_facts f ON f.owner_id=r.owner_id AND f.id=(r.details->>'fact_id')::uuid
WHERE r.owner_id=sqlc.arg(owner_id) AND r.batch_id=sqlc.arg(batch_id) AND r.line_no=sqlc.arg(line_no)
  AND r.status IN ('CREATED','LINKED','SKIPPED') AND f.debt_id=sqlc.arg(card_id) AND f.kind='PURCHASE';

-- name: TransferConflicts :one
SELECT EXISTS (
    SELECT 1
    FROM jsonb_to_recordset(sqlc.arg(parts)::jsonb) AS p(
        account_id uuid, target_id uuid, dt date, amount numeric, fee numeric)
    JOIN financial_operations o ON o.owner_id=sqlc.arg(owner_id)::uuid
        AND o.account_id=p.account_id AND o.business_date=p.dt AND o.deleted_at IS NULL
    WHERE (o.kind='TRANSFER' AND o.target_account_id=p.target_id AND o.amount=p.amount
           AND NOT EXISTS (
               SELECT 1 FROM import_references f WHERE f.owner_id=o.owner_id
                   AND f.batch_id=sqlc.arg(batch_id)::uuid AND f.fact_id=o.id))
       OR (o.kind='EXPENSE' AND o.amount=p.fee)
) AS conflict;
