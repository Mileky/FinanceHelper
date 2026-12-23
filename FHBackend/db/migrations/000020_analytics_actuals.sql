-- +goose Up
CREATE VIEW analytics_actual_parts AS
SELECT o.owner_id,o.id,o.business_date,o.account_id,o.target_account_id,
       o.kind,a.amount,a.system_code,a.user_category_id,a.label,
       CASE WHEN o.kind<>'INCOME' THEN a.necessity END AS necessity,
       false AS on_credit,0::numeric AS interest,0::numeric AS fees,0::numeric AS penalties
FROM financial_operations o JOIN operation_allocations a
    ON a.owner_id=o.owner_id AND a.operation_id=o.id AND a.revision=o.revision
WHERE o.deleted_at IS NULL AND o.kind IN ('INCOME','EXPENSE','REFUND')
UNION ALL
SELECT o.owner_id,o.id,o.business_date,o.account_id,o.target_account_id,
       o.kind,o.amount,NULL,NULL,NULL,NULL,false,0,0,0
FROM financial_operations o WHERE o.deleted_at IS NULL AND o.kind='TRANSFER'
UNION ALL
SELECT d.owner_id,d.id,d.business_date,d.account_id,NULL,
       d.kind,d.amount,d.system_code,d.user_category_id,d.label,d.necessity,
       f.kind IN ('PURCHASE','REFUND'),f.interest,f.fees,f.penalties
FROM debt_consumption d JOIN debt_facts f ON f.owner_id=d.owner_id AND f.id=d.id
UNION ALL
SELECT p.owner_id,p.id,p.business_date,p.account_id,NULL,
       'PRINCIPAL',p.principal,NULL,NULL,NULL,NULL,false,0,0,0
FROM debt_facts p WHERE p.kind='PAYMENT' AND p.principal>0;

-- +goose Down
DROP VIEW analytics_actual_parts;
