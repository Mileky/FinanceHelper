-- +goose Up
-- +goose StatementBegin
DO $$
DECLARE
    account_guard name;
    category_guard name;
BEGIN
    SELECT conname INTO STRICT account_guard FROM pg_constraint
    WHERE conrelid='debt_facts'::regclass AND contype='c' AND
        (SELECT array_agg(attname::text ORDER BY attname) FROM pg_attribute
            WHERE attrelid=conrelid AND attnum=ANY(conkey))=ARRAY['account_id','kind'];
    SELECT conname INTO STRICT category_guard FROM pg_constraint
    WHERE conrelid='debt_facts'::regclass AND contype='c' AND
        (SELECT array_agg(attname::text ORDER BY attname) FROM pg_attribute
            WHERE attrelid=conrelid AND attnum=ANY(conkey))=ARRAY['kind','system_code'];
    EXECUTE format('ALTER TABLE debt_facts DROP CONSTRAINT %I, DROP CONSTRAINT %I',account_guard,category_guard);
END;
$$;
-- +goose StatementEnd
ALTER TABLE debt_facts ADD CONSTRAINT debt_cash_target CHECK (
    kind='REFUND' OR (kind='PAYMENT')=(account_id IS NOT NULL)
), ADD CONSTRAINT debt_category_source CHECK (
    (kind IN ('PURCHASE','REFUND'))=(system_code IS NOT NULL OR details ? 'allocations')
    AND NOT (system_code IS NOT NULL AND details ? 'allocations')
);

CREATE TABLE debt_card_parts (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    debt_id uuid NOT NULL,
    fact_id uuid NOT NULL,
    id uuid PRIMARY KEY,
    position_no integer NOT NULL CHECK (position_no BETWEEN 1 AND 100),
    amount numeric(18,2) NOT NULL CHECK (amount>0 AND amount<'Infinity'::numeric),
    system_code text NOT NULL REFERENCES system_categories(code),
    user_category_id uuid,
    label text NOT NULL,
    default_necessity boolean NOT NULL,
    necessity boolean NOT NULL,
    purchase_id uuid,
    original_allocation_id uuid,
    UNIQUE(owner_id,debt_id,fact_id,id),
    UNIQUE(owner_id,fact_id,position_no),
    UNIQUE(owner_id,fact_id,original_allocation_id),
    CHECK ((purchase_id IS NULL)=(original_allocation_id IS NULL)),
    FOREIGN KEY(owner_id,debt_id,fact_id) REFERENCES debt_facts(owner_id,debt_id,id),
    FOREIGN KEY(owner_id,user_category_id) REFERENCES user_categories(owner_id,id),
    FOREIGN KEY(owner_id,debt_id,purchase_id,original_allocation_id)
        REFERENCES debt_card_parts(owner_id,debt_id,fact_id,id)
);
CREATE INDEX card_return_parts ON debt_card_parts(owner_id,original_allocation_id) WHERE original_allocation_id IS NOT NULL;
CREATE TRIGGER card_part_guard BEFORE INSERT ON debt_card_parts
    FOR EACH ROW WHEN (pg_trigger_depth()=0) EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER card_part_immutable BEFORE UPDATE OR DELETE ON debt_card_parts
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER card_part_truncate BEFORE TRUNCATE ON debt_card_parts
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

-- +goose StatementBegin
CREATE FUNCTION debt_card_split() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO debt_card_parts(owner_id,debt_id,fact_id,id,position_no,amount,system_code,
        user_category_id,label,default_necessity,necessity,purchase_id,original_allocation_id)
    SELECT NEW.owner_id,NEW.debt_id,NEW.id,(part->>'id')::uuid,ordinality,
        (part->>'amount')::numeric,part->'category'->>'system_code',(part->'category'->>'user_category_id')::uuid,
        part->'category'->>'label',(part->'category'->>'default_necessity')::boolean,
        (part->>'necessity')::boolean,NEW.purchase_id,(part->>'original_allocation_id')::uuid
    FROM jsonb_array_elements(NEW.details->'allocations') WITH ORDINALITY AS x(part,ordinality);
    IF NEW.amount IS DISTINCT FROM (SELECT sum(p.amount) FROM debt_card_parts p
            WHERE p.owner_id=NEW.owner_id AND p.fact_id=NEW.id) THEN
        RAISE EXCEPTION 'Invalid card allocation total' USING ERRCODE='23514';
    END IF;
    IF NEW.kind='REFUND' AND EXISTS (
        SELECT FROM debt_card_parts r JOIN debt_card_parts p ON p.owner_id=r.owner_id AND p.id=r.original_allocation_id
        WHERE r.owner_id=NEW.owner_id AND r.fact_id=NEW.id AND (
            (r.system_code,r.user_category_id,r.label,r.default_necessity,r.necessity)
              IS DISTINCT FROM (p.system_code,p.user_category_id,p.label,p.default_necessity,p.necessity)
            OR p.amount<(SELECT sum(part.amount) FROM debt_card_parts part WHERE part.owner_id=p.owner_id
                AND part.original_allocation_id=p.id)
        )
    ) THEN
        RAISE EXCEPTION 'Invalid card allocation refund' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER debt_card_split AFTER INSERT ON debt_facts FOR EACH ROW
    WHEN (NEW.details ? 'allocations') EXECUTE FUNCTION debt_card_split();

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION debt_fact_snapshot() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    f jsonb:=NEW.details;
    d debts%ROWTYPE;
BEGIN
    NEW.id:=(f->>'id')::uuid;
    NEW.revision:=(f->>'revision')::bigint;
    NEW.kind:=f->>'kind';
    NEW.business_date:=(f->>'business_date')::date;
    NEW.amount:=(f->>'amount')::numeric;
    NEW.principal:=coalesce((f->'split'->>'principal')::numeric,0);
    NEW.interest:=coalesce((f->'split'->>'interest')::numeric,0);
    NEW.fees:=coalesce((f->'split'->>'fees')::numeric,0);
    NEW.penalties:=coalesce((f->'split'->>'penalties')::numeric,0);
    NEW.early_amount:=(f->>'early_amount')::numeric;
    NEW.account_id:=(f->>'account_id')::uuid;
    NEW.installment_id:=(f->>'installment_id')::uuid;
    NEW.purchase_id:=(f->>'purchase_id')::uuid;
    NEW.operation_id:=(f->>'operation_id')::uuid;
    NEW.system_code:=f->'category'->>'system_code';
    NEW.user_category_id:=(f->'category'->>'user_category_id')::uuid;
    NEW.label:=f->'category'->>'label';
    NEW.default_necessity:=(f->'category'->>'default_necessity')::boolean;
    NEW.necessity:=(f->>'necessity')::boolean;
    NEW.ledger_transaction_id:=(f->>'ledger_transaction_id')::uuid;
    NEW.external_id:=f->>'external_id';
    NEW.source:=f->>'source';
    NEW.created_at:=(f->>'created_at')::timestamptz;

    SELECT * INTO d FROM debts WHERE owner_id=NEW.owner_id AND id=NEW.debt_id AND revision=NEW.revision
        AND NOT closed AND change_xid=pg_current_xact_id();
    IF NOT FOUND OR NEW.business_date<d.opening_date
       OR (NEW.kind IN ('PURCHASE','REFUND','STATEMENT') AND d.kind<>'CARD') THEN
        RAISE EXCEPTION 'Invalid debt fact revision' USING ERRCODE='23514';
    END IF;
    IF NEW.operation_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM financial_operations WHERE owner_id=NEW.owner_id AND id=NEW.operation_id
          AND kind='EXPENSE' AND deleted_at IS NOT NULL AND account_id=NEW.account_id
          AND business_date=NEW.business_date AND amount=NEW.amount
    ) THEN
        RAISE EXCEPTION 'Invalid reclassification' USING ERRCODE='23514';
    END IF;
    IF NEW.kind='REFUND' AND NOT EXISTS (
        SELECT 1 FROM debt_facts p WHERE p.owner_id=NEW.owner_id AND p.debt_id=NEW.debt_id
          AND p.id=NEW.purchase_id AND p.kind='PURCHASE' AND p.business_date<=NEW.business_date
          AND p.system_code IS NOT DISTINCT FROM NEW.system_code AND p.user_category_id IS NOT DISTINCT FROM NEW.user_category_id
          AND (p.system_code IS NULL OR (p.label=NEW.label AND p.default_necessity=NEW.default_necessity AND p.necessity=NEW.necessity))
          AND p.amount>=NEW.amount+coalesce((SELECT sum(r.amount) FROM debt_facts r
              WHERE r.owner_id=p.owner_id AND r.debt_id=p.debt_id AND r.purchase_id=p.id),0)
    ) THEN
        RAISE EXCEPTION 'Invalid refund' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION debt_verify_posting() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    expected jsonb;
    liability text;
    cash_code text;
    delta numeric;
    source_name text;
    as_of date;
    posting uuid;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM users WHERE id=NEW.owner_id) THEN
        RETURN NULL;
    END IF;
    IF TG_TABLE_NAME='debts' THEN
        expected:=jsonb_build_object('liability:'||NEW.id,-NEW.opening_balance,'equity:opening',NEW.opening_balance);
        source_name:='opening';
        as_of:=NEW.opening_date;
    ELSE
        liability:='liability:'||NEW.debt_id;
        source_name:='debt.'||lower(NEW.kind);
        as_of:=NEW.business_date;
        posting:=NEW.ledger_transaction_id;
        IF NEW.kind='PAYMENT' THEN
            SELECT a.code INTO STRICT cash_code FROM financial_accounts f
            JOIN ledger_accounts a ON a.owner_id=f.owner_id AND a.id=f.ledger_account_id
            WHERE f.owner_id=NEW.owner_id AND f.id=NEW.account_id;
            expected:=jsonb_strip_nulls(jsonb_build_object(
                cash_code,-NEW.amount,liability,nullif(NEW.principal,0),
                'expense:interest',nullif(NEW.interest,0),'expense:fees',nullif(NEW.fees,0),
                'expense:penalties',nullif(NEW.penalties,0)));
        ELSIF NEW.kind='REFUND' AND NEW.account_id IS NOT NULL THEN
            SELECT a.code INTO STRICT cash_code FROM financial_accounts f
            JOIN ledger_accounts a ON a.owner_id=f.owner_id AND a.id=f.ledger_account_id
            WHERE f.owner_id=NEW.owner_id AND f.id=NEW.account_id AND f.archived_at IS NULL
              AND f.opening_date<=NEW.business_date;
            expected:=jsonb_build_object(cash_code,NEW.amount,'expense:daily',-NEW.amount);
        ELSIF NEW.kind='RECONCILIATION' THEN
            expected:=jsonb_build_object(liability,-NEW.amount,'equity:debt-adjustment',NEW.amount);
        ELSE
            delta:=CASE WHEN NEW.kind='REFUND' THEN -NEW.amount ELSE NEW.amount END;
            expected:=jsonb_build_object(liability,-delta,'expense:daily',delta);
        END IF;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM ledger_transactions t
        JOIN ledger_entries e ON e.owner_id=t.owner_id AND e.ledger_transaction_id=t.id
        JOIN ledger_accounts a ON a.owner_id=e.owner_id AND a.id=e.ledger_account_id
        WHERE t.owner_id=NEW.owner_id AND t.source_id=NEW.id AND t.source_kind=source_name
          AND t.business_date=as_of AND (posting IS NULL OR t.id=posting)
          AND t.reverses_transaction_id IS NULL AND t.replaces_transaction_id IS NULL
          AND t.posting_xid=pg_current_xact_id()
          AND NOT EXISTS (SELECT 1 FROM ledger_transactions r WHERE r.owner_id=t.owner_id AND r.reverses_transaction_id=t.id)
        GROUP BY t.id
        HAVING count(*)=count(DISTINCT a.code)
           AND jsonb_object_agg(a.code,CASE WHEN e.side='DEBIT' THEN e.amount ELSE -e.amount END)=expected
    ) THEN
        RAISE EXCEPTION 'Posting does not match debt' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd

CREATE VIEW debt_consumption_parts AS
SELECT f.owner_id, f.debt_id, f.id, f.business_date, f.revision, f.purchase_id,
       coalesce(f.account_id,f.debt_id) AS account_id,
       CASE WHEN f.kind='REFUND' THEN 'REFUND' ELSE 'EXPENSE' END AS kind,
       CASE WHEN f.kind='PAYMENT' THEN (f.interest+f.fees+f.penalties)::numeric(18,2)
            ELSE coalesce(a.amount,f.amount) END AS amount,
       coalesce(a.system_code,f.system_code,c.code) AS system_code, coalesce(a.user_category_id,f.user_category_id) AS user_category_id,
       coalesce(a.label,f.label,c.name) AS label,
       coalesce(a.default_necessity,f.default_necessity,c.default_necessity) AS default_necessity,
       CASE WHEN f.kind='PAYMENT' THEN c.default_necessity ELSE coalesce(a.necessity,f.necessity) END AS necessity,
       coalesce(a.id,f.id) AS allocation_id, coalesce(a.original_allocation_id,f.purchase_id) AS original_id,
       coalesce(a.position_no,1) AS position_no
FROM active_debt_facts f JOIN system_categories c ON c.code='MANDATORY_PAYMENTS'
LEFT JOIN debt_card_parts a ON a.owner_id=f.owner_id AND a.fact_id=f.id
WHERE f.kind IN ('PURCHASE','REFUND') OR (f.kind='PAYMENT' AND f.amount>f.principal);

CREATE OR REPLACE VIEW debt_consumption AS
SELECT owner_id,debt_id,id,business_date,revision,purchase_id,account_id,kind,amount,
       system_code,user_category_id,label,default_necessity,necessity
FROM debt_consumption_parts;

CREATE OR REPLACE VIEW debt_operation_details AS
SELECT f.owner_id,f.id,jsonb_strip_nulls(jsonb_build_object(
   'id',f.id,'kind',CASE WHEN f.kind='REFUND' THEN 'REFUND' ELSE 'EXPENSE' END,
   'debt_id',f.debt_id,'account_id',coalesce(f.account_id,f.debt_id),
   'business_date',f.business_date,'amount',CASE WHEN f.kind='PAYMENT'
       THEN (f.interest+f.fees+f.penalties)::numeric(18,2)::text ELSE f.amount::text END,
   'source','DEBT','revision',f.revision,'deleted',false,'purchase_id',f.purchase_id,
   'description',f.details->>'description','merchant',f.details->>'merchant','mcc',f.details->>'mcc',
   'allocations',(SELECT jsonb_agg(jsonb_build_object(
        'id',d.allocation_id,'amount',d.amount::text,'original_allocation_id',d.original_id,'necessity',d.necessity,
        'category',jsonb_build_object('system_code',d.system_code,'user_category_id',d.user_category_id,
           'label',d.label,'default_necessity',d.default_necessity),
        'refunded',CASE WHEN d.kind='EXPENSE' THEN (
           SELECT coalesce(sum(r.amount),0)::numeric(18,2)::text FROM debt_consumption_parts r
           WHERE r.owner_id=d.owner_id AND r.debt_id=d.debt_id AND r.purchase_id=d.id AND r.original_id=d.allocation_id
        ) END
   ) ORDER BY d.position_no) FROM debt_consumption_parts d WHERE d.owner_id=f.owner_id AND d.id=f.id)
))::jsonb AS snapshot
FROM active_debt_facts f
WHERE f.kind IN ('PURCHASE','REFUND') OR (f.kind='PAYMENT' AND f.amount>f.principal);

CREATE OR REPLACE VIEW analytics_actual_parts AS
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
       f.account_id IS NULL AND f.kind IN ('PURCHASE','REFUND'),f.interest,f.fees,f.penalties
FROM debt_consumption d JOIN debt_facts f ON f.owner_id=d.owner_id AND f.id=d.id
UNION ALL
SELECT p.owner_id,p.id,p.business_date,p.account_id,NULL,
       'PRINCIPAL',p.principal,NULL,NULL,NULL,NULL,false,0,0,0
FROM active_debt_facts p WHERE p.kind='PAYMENT' AND p.principal>0;

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    LOCK TABLE debt_facts IN SHARE ROW EXCLUSIVE MODE;
    IF EXISTS (SELECT FROM debt_facts WHERE (kind='REFUND' AND account_id IS NOT NULL)
            OR details ?| array['allocations','description','merchant','mcc']) THEN
        RAISE EXCEPTION 'Previous version cannot represent new card activity';
    END IF;
END;
$$;
-- +goose StatementEnd
CREATE OR REPLACE VIEW analytics_actual_parts AS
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
FROM active_debt_facts p WHERE p.kind='PAYMENT' AND p.principal>0;

CREATE OR REPLACE VIEW debt_operation_details AS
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

CREATE OR REPLACE VIEW debt_consumption AS
SELECT f.owner_id, f.debt_id, f.id, f.business_date, f.revision, f.purchase_id,
       coalesce(f.account_id,f.debt_id) AS account_id,
       CASE WHEN f.kind='REFUND' THEN 'REFUND' ELSE 'EXPENSE' END AS kind,
       CASE WHEN f.kind='PAYMENT' THEN (f.interest+f.fees+f.penalties)::numeric(18,2)
            ELSE f.amount END AS amount,
       coalesce(f.system_code, c.code) AS system_code, f.user_category_id,
       coalesce(f.label,c.name) AS label,
       coalesce(f.default_necessity,c.default_necessity) AS default_necessity,
       CASE WHEN f.kind='PAYMENT' THEN c.default_necessity ELSE f.necessity END AS necessity
FROM active_debt_facts f JOIN system_categories c ON c.code='MANDATORY_PAYMENTS'
WHERE f.kind IN ('PURCHASE','REFUND') OR (f.kind='PAYMENT' AND f.amount>f.principal);

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION debt_fact_snapshot() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    f jsonb:=NEW.details;
    d debts%ROWTYPE;
BEGIN
    NEW.id:=(f->>'id')::uuid;
    NEW.revision:=(f->>'revision')::bigint;
    NEW.kind:=f->>'kind';
    NEW.business_date:=(f->>'business_date')::date;
    NEW.amount:=(f->>'amount')::numeric;
    NEW.principal:=coalesce((f->'split'->>'principal')::numeric,0);
    NEW.interest:=coalesce((f->'split'->>'interest')::numeric,0);
    NEW.fees:=coalesce((f->'split'->>'fees')::numeric,0);
    NEW.penalties:=coalesce((f->'split'->>'penalties')::numeric,0);
    NEW.early_amount:=(f->>'early_amount')::numeric;
    NEW.account_id:=(f->>'account_id')::uuid;
    NEW.installment_id:=(f->>'installment_id')::uuid;
    NEW.purchase_id:=(f->>'purchase_id')::uuid;
    NEW.operation_id:=(f->>'operation_id')::uuid;
    NEW.system_code:=f->'category'->>'system_code';
    NEW.user_category_id:=(f->'category'->>'user_category_id')::uuid;
    NEW.label:=f->'category'->>'label';
    NEW.default_necessity:=(f->'category'->>'default_necessity')::boolean;
    NEW.necessity:=(f->>'necessity')::boolean;
    NEW.ledger_transaction_id:=(f->>'ledger_transaction_id')::uuid;
    NEW.external_id:=f->>'external_id';
    NEW.source:=f->>'source';
    NEW.created_at:=(f->>'created_at')::timestamptz;

    SELECT * INTO d FROM debts WHERE owner_id=NEW.owner_id AND id=NEW.debt_id AND revision=NEW.revision
        AND NOT closed AND change_xid=pg_current_xact_id();
    IF NOT FOUND OR NEW.business_date<d.opening_date
       OR (NEW.kind IN ('PURCHASE','REFUND','STATEMENT') AND d.kind<>'CARD') THEN
        RAISE EXCEPTION 'Invalid debt fact revision' USING ERRCODE='23514';
    END IF;
    IF NEW.operation_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM financial_operations WHERE owner_id=NEW.owner_id AND id=NEW.operation_id
          AND kind='EXPENSE' AND deleted_at IS NOT NULL AND account_id=NEW.account_id
          AND business_date=NEW.business_date AND amount=NEW.amount
    ) THEN
        RAISE EXCEPTION 'Invalid reclassification' USING ERRCODE='23514';
    END IF;
    IF NEW.kind='REFUND' AND NOT EXISTS (
        SELECT 1 FROM debt_facts p WHERE p.owner_id=NEW.owner_id AND p.debt_id=NEW.debt_id
          AND p.id=NEW.purchase_id AND p.kind='PURCHASE' AND p.business_date<=NEW.business_date
          AND p.system_code=NEW.system_code AND p.user_category_id IS NOT DISTINCT FROM NEW.user_category_id
          AND p.amount>=NEW.amount+coalesce((SELECT sum(r.amount) FROM debt_facts r
              WHERE r.owner_id=p.owner_id AND r.debt_id=p.debt_id AND r.purchase_id=p.id),0)
    ) THEN
        RAISE EXCEPTION 'Invalid refund' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION debt_verify_posting() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    expected jsonb;
    liability text;
    cash_code text;
    delta numeric;
    source_name text;
    as_of date;
    posting uuid;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM users WHERE id=NEW.owner_id) THEN
        RETURN NULL;
    END IF;
    IF TG_TABLE_NAME='debts' THEN
        expected:=jsonb_build_object('liability:'||NEW.id,-NEW.opening_balance,'equity:opening',NEW.opening_balance);
        source_name:='opening';
        as_of:=NEW.opening_date;
    ELSE
        liability:='liability:'||NEW.debt_id;
        source_name:='debt.'||lower(NEW.kind);
        as_of:=NEW.business_date;
        posting:=NEW.ledger_transaction_id;
        IF NEW.kind='PAYMENT' THEN
            SELECT a.code INTO STRICT cash_code FROM financial_accounts f
            JOIN ledger_accounts a ON a.owner_id=f.owner_id AND a.id=f.ledger_account_id
            WHERE f.owner_id=NEW.owner_id AND f.id=NEW.account_id;
            expected:=jsonb_strip_nulls(jsonb_build_object(
                cash_code,-NEW.amount,liability,nullif(NEW.principal,0),
                'expense:interest',nullif(NEW.interest,0),'expense:fees',nullif(NEW.fees,0),
                'expense:penalties',nullif(NEW.penalties,0)));
        ELSIF NEW.kind='RECONCILIATION' THEN
            expected:=jsonb_build_object(liability,-NEW.amount,'equity:debt-adjustment',NEW.amount);
        ELSE
            delta:=CASE WHEN NEW.kind='REFUND' THEN -NEW.amount ELSE NEW.amount END;
            expected:=jsonb_build_object(liability,-delta,'expense:daily',delta);
        END IF;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM ledger_transactions t
        JOIN ledger_entries e ON e.owner_id=t.owner_id AND e.ledger_transaction_id=t.id
        JOIN ledger_accounts a ON a.owner_id=e.owner_id AND a.id=e.ledger_account_id
        WHERE t.owner_id=NEW.owner_id AND t.source_id=NEW.id AND t.source_kind=source_name
          AND t.business_date=as_of AND (posting IS NULL OR t.id=posting)
          AND t.reverses_transaction_id IS NULL AND t.replaces_transaction_id IS NULL
          AND t.posting_xid=pg_current_xact_id()
          AND NOT EXISTS (SELECT 1 FROM ledger_transactions r WHERE r.owner_id=t.owner_id AND r.reverses_transaction_id=t.id)
        GROUP BY t.id
        HAVING count(*)=count(DISTINCT a.code)
           AND jsonb_object_agg(a.code,CASE WHEN e.side='DEBIT' THEN e.amount ELSE -e.amount END)=expected
    ) THEN
        RAISE EXCEPTION 'Posting does not match debt' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd

DROP VIEW debt_consumption_parts;
DROP TRIGGER debt_card_split ON debt_facts;
DROP FUNCTION debt_card_split();
DROP TABLE debt_card_parts;
ALTER TABLE debt_facts DROP CONSTRAINT debt_cash_target, DROP CONSTRAINT debt_category_source,
    ADD CHECK ((kind='PAYMENT')=(account_id IS NOT NULL)),
    ADD CHECK ((kind IN ('PURCHASE','REFUND'))=(system_code IS NOT NULL));
