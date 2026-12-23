-- +goose Up
CREATE VIEW debt_consumption AS
SELECT f.owner_id, f.debt_id, f.id, f.business_date, f.revision, f.purchase_id,
       coalesce(f.account_id,f.debt_id) AS account_id,
       CASE WHEN f.kind='REFUND' THEN 'REFUND' ELSE 'EXPENSE' END AS kind,
       CASE WHEN f.kind='PAYMENT' THEN (f.interest+f.fees+f.penalties)::numeric(18,2)
            ELSE f.amount END AS amount,
       coalesce(f.system_code, c.code) AS system_code, f.user_category_id,
       coalesce(f.label,c.name) AS label,
       coalesce(f.default_necessity,c.default_necessity) AS default_necessity,
       CASE WHEN f.kind='PAYMENT' THEN c.default_necessity ELSE f.necessity END AS necessity
FROM debt_facts f JOIN system_categories c ON c.code='MANDATORY_PAYMENTS'
WHERE f.kind IN ('PURCHASE','REFUND') OR (f.kind='PAYMENT' AND f.amount>f.principal);

CREATE VIEW combined_consumption AS
SELECT owner_id,business_date,system_code,user_category_id,net_amount FROM budget_consumption
UNION ALL
SELECT owner_id,business_date,system_code,user_category_id,
       CASE WHEN kind='REFUND' THEN -amount ELSE amount END AS net_amount
FROM debt_consumption;

CREATE VIEW debt_operation_details AS
SELECT d.owner_id,d.id,jsonb_strip_nulls(jsonb_build_object(
   'id',d.id,'kind',d.kind,'debt_id',d.debt_id,'account_id',d.account_id,
   'business_date',d.business_date,'amount',d.amount::text,'source','DEBT',
   'revision',d.revision,'deleted',false,'purchase_id',d.purchase_id,
   'allocations',jsonb_build_array(jsonb_build_object(
      'id',d.id,'amount',d.amount::text,'original_allocation_id',d.purchase_id,'necessity',d.necessity,
      'category',jsonb_build_object('system_code',d.system_code,'user_category_id',d.user_category_id,
        'label',d.label,'default_necessity',d.default_necessity),
      'refunded',CASE WHEN d.kind='EXPENSE' THEN (
         SELECT coalesce(sum(r.amount),0)::numeric(18,2)::text FROM debt_facts r
         WHERE r.owner_id=d.owner_id AND r.debt_id=d.debt_id AND r.purchase_id=d.id
      ) END
   ))
))::jsonb AS snapshot
FROM debt_consumption d;

CREATE TABLE analytics_debt_payments (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    debt_id uuid NOT NULL,
    payment_id uuid PRIMARY KEY,
    event_id uuid NOT NULL UNIQUE REFERENCES outbox_events(event_id) ON DELETE CASCADE,
    FOREIGN KEY (owner_id,debt_id,payment_id) REFERENCES debt_facts(owner_id,debt_id,id)
);
CREATE INDEX analytics_debt_owner ON analytics_debt_payments(owner_id,debt_id);

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM debt_facts) OR EXISTS (SELECT 1 FROM analytics_debt_payments) THEN
        RAISE EXCEPTION 'Cannot remove debt reporting while facts exist';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE analytics_debt_payments;
DROP VIEW debt_operation_details, combined_consumption, debt_consumption;
