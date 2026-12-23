-- +goose Up
CREATE TABLE debts (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    id uuid PRIMARY KEY,
    liability_ledger_account_id uuid NOT NULL CHECK (liability_ledger_account_id=id),
    kind text NOT NULL CHECK (kind IN ('CONSUMER','AUTO','MORTGAGE','CARD','INSTALLMENT','PERSONAL','OTHER')),
    name text NOT NULL CHECK (btrim(name)<>'' AND length(name)<=120),
    creditor text NOT NULL,
    timezone text NOT NULL,
    opening_date date NOT NULL CHECK (isfinite(opening_date)),
    opening_balance numeric(18,2) NOT NULL CHECK (opening_balance>=0 AND opening_balance<'Infinity'::numeric),
    opening_source text NOT NULL CHECK (opening_source IN ('USER','VERIFIED_CREDITOR')),
    credit_limit numeric(18,2) CHECK (credit_limit IS NULL OR
        (kind='CARD' AND credit_limit>0 AND credit_limit<'Infinity'::numeric)),
    revision bigint NOT NULL DEFAULT 1 CHECK (revision>0),
    closed boolean NOT NULL DEFAULT false,
    change_xid xid8 NOT NULL,
    UNIQUE(owner_id,id),
    FOREIGN KEY(owner_id,liability_ledger_account_id) REFERENCES ledger_accounts(owner_id,id)
);

CREATE TABLE debt_terms_versions (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    debt_id uuid NOT NULL,
    revision bigint NOT NULL CHECK (revision>0),
    effective_from date NOT NULL CHECK (isfinite(effective_from)),
    source text NOT NULL CHECK (source IN ('CALCULATED','MANUAL','VERIFIED_CREDITOR','STATEMENT','EARLY')),
    snapshot jsonb NOT NULL,
    created_at timestamptz NOT NULL,
    PRIMARY KEY(owner_id,debt_id,revision),
    FOREIGN KEY(owner_id,debt_id) REFERENCES debts(owner_id,id)
);

CREATE TABLE debt_schedule_installments (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    debt_id uuid NOT NULL,
    id uuid PRIMARY KEY,
    terms_revision bigint NOT NULL,
    due_date date NOT NULL CHECK (isfinite(due_date)),
    total numeric(18,2) NOT NULL CHECK (total>0 AND total<'Infinity'::numeric),
    occurrence_id uuid NOT NULL UNIQUE,
    UNIQUE(owner_id,debt_id,id),
    FOREIGN KEY(owner_id,debt_id,terms_revision) REFERENCES debt_terms_versions(owner_id,debt_id,revision),
    FOREIGN KEY(owner_id,occurrence_id) REFERENCES scheduled_occurrences(owner_id,id)
);

CREATE TABLE debt_facts (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    debt_id uuid NOT NULL,
    id uuid PRIMARY KEY,
    revision bigint NOT NULL CHECK (revision>1),
    kind text NOT NULL CHECK (kind IN ('PAYMENT','PURCHASE','REFUND','RECONCILIATION','STATEMENT')),
    business_date date NOT NULL CHECK (isfinite(business_date)),
    amount numeric(18,2) NOT NULL CHECK (amount>'-Infinity'::numeric AND amount<'Infinity'::numeric),
    principal numeric(18,2) NOT NULL CHECK (principal>=0),
    interest numeric(18,2) NOT NULL CHECK (interest>=0),
    fees numeric(18,2) NOT NULL CHECK (fees>=0),
    penalties numeric(18,2) NOT NULL CHECK (penalties>=0),
    early_amount numeric(18,2) NOT NULL CHECK (early_amount BETWEEN 0 AND principal),
    account_id uuid,
    installment_id uuid,
    purchase_id uuid,
    operation_id uuid UNIQUE,
    system_code text REFERENCES system_categories(code),
    user_category_id uuid,
    label text,
    default_necessity boolean,
    necessity boolean NOT NULL,
    ledger_transaction_id uuid UNIQUE,
    external_id text CHECK (btrim(external_id)<>'' AND length(external_id)<=128),
    source text NOT NULL CHECK (source IN ('USER','ESTIMATED','VERIFIED_CREDITOR')),
    details jsonb NOT NULL,
    created_at timestamptz NOT NULL,
    UNIQUE(owner_id,debt_id,revision),
    UNIQUE(owner_id,debt_id,id),
    UNIQUE(owner_id,external_id),
    FOREIGN KEY(owner_id,debt_id) REFERENCES debts(owner_id,id),
    FOREIGN KEY(owner_id,debt_id,installment_id) REFERENCES debt_schedule_installments(owner_id,debt_id,id),
    FOREIGN KEY(owner_id,debt_id,purchase_id) REFERENCES debt_facts(owner_id,debt_id,id),
    FOREIGN KEY(owner_id,account_id) REFERENCES financial_accounts(owner_id,id),
    FOREIGN KEY(owner_id,operation_id) REFERENCES financial_operations(owner_id,id),
    FOREIGN KEY(owner_id,user_category_id) REFERENCES user_categories(owner_id,id),
    FOREIGN KEY(owner_id,ledger_transaction_id) REFERENCES ledger_transactions(owner_id,id),
    CHECK ((amount<>0)=(ledger_transaction_id IS NOT NULL)),
    CHECK ((kind='PAYMENT')=(account_id IS NOT NULL)),
    CHECK (kind='PAYMENT' OR (operation_id IS NULL AND installment_id IS NULL)),
    CHECK ((kind='REFUND')=(purchase_id IS NOT NULL)),
    CHECK (kind='RECONCILIATION' OR (kind='STATEMENT' AND amount=0)
        OR (kind IN ('PAYMENT','PURCHASE','REFUND') AND amount>0)),
    CHECK (principal+interest+fees+penalties=CASE WHEN kind='PAYMENT' THEN amount ELSE 0 END),
    CHECK ((kind IN ('PURCHASE','REFUND'))=(system_code IS NOT NULL)),
    CHECK ((system_code IS NULL)=(label IS NULL) AND (system_code IS NULL)=(default_necessity IS NULL)
        AND (user_category_id IS NULL OR system_code IS NOT NULL))
);
CREATE INDEX debt_fact_date ON debt_facts(owner_id,business_date,kind);
CREATE INDEX debt_refunds ON debt_facts(owner_id,debt_id,purchase_id) WHERE purchase_id IS NOT NULL;
CREATE UNIQUE INDEX debt_payment_outbox ON outbox_events(aggregate_id) WHERE event_type='debts.payment.confirmed';
CREATE UNIQUE INDEX debt_reminder_outbox ON outbox_events(aggregate_id,event_type)
    WHERE event_type IN ('debts.installment.upcoming','debts.installment.overdue');

CREATE TABLE debt_scenarios (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    id uuid PRIMARY KEY,
    parent_id uuid CHECK (parent_id<>id),
    snapshot jsonb NOT NULL,
    created_at timestamptz NOT NULL,
    UNIQUE(owner_id,id),
    FOREIGN KEY(owner_id,parent_id) REFERENCES debt_scenarios(owner_id,id)
);

CREATE TRIGGER debts_delete BEFORE DELETE ON debts FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_versions_immutable BEFORE UPDATE OR DELETE ON debt_terms_versions FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_items_immutable BEFORE UPDATE OR DELETE ON debt_schedule_installments FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_facts_immutable BEFORE UPDATE OR DELETE ON debt_facts FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_scenarios_immutable BEFORE UPDATE OR DELETE ON debt_scenarios FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debts_truncate BEFORE TRUNCATE ON debts FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_versions_truncate BEFORE TRUNCATE ON debt_terms_versions FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_items_truncate BEFORE TRUNCATE ON debt_schedule_installments FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_facts_truncate BEFORE TRUNCATE ON debt_facts FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_scenarios_truncate BEFORE TRUNCATE ON debt_scenarios FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

-- +goose StatementBegin
DO $$
DECLARE
    original_name text;
BEGIN
    SELECT conname INTO STRICT original_name FROM pg_constraint
     WHERE conrelid='scheduled_occurrences'::regclass AND contype='c'
       AND pg_get_constraintdef(oid) LIKE '%superseded_at%';
    EXECUTE format('ALTER TABLE scheduled_occurrences DROP CONSTRAINT %I', original_name);
END;
$$;
-- +goose StatementEnd
ALTER TABLE scheduled_occurrences ADD CONSTRAINT calendar_supersession CHECK (
    superseded_at IS NULL OR (status_override IS NULL AND (paid_amount=0 OR kind='DEBT'))
);

-- +goose StatementBegin
CREATE FUNCTION debt_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP='INSERT' THEN
        IF NEW.revision<>1 OR NEW.closed OR NOT EXISTS (
            SELECT 1 FROM ledger_accounts a JOIN ledger_balances b ON b.owner_id=a.owner_id
                AND b.ledger_account_id=a.id
            WHERE a.owner_id=NEW.owner_id AND a.id=NEW.id AND a.account_type='LIABILITY'
              AND a.code='liability:'||NEW.id AND b.normal_balance=NEW.opening_balance
        ) THEN
            RAISE EXCEPTION 'Missing or incompatible liability' USING ERRCODE='23514';
        END IF;
    ELSE
        IF OLD.closed OR NEW.revision<>OLD.revision+1
            OR (NEW.owner_id,NEW.id,NEW.kind,NEW.name,NEW.creditor,NEW.timezone,
                NEW.opening_date,NEW.opening_balance,NEW.opening_source,NEW.credit_limit)
            IS DISTINCT FROM
               (OLD.owner_id,OLD.id,OLD.kind,OLD.name,OLD.creditor,OLD.timezone,
                OLD.opening_date,OLD.opening_balance,OLD.opening_source,OLD.credit_limit) THEN
            RAISE EXCEPTION 'Invalid debt revision' USING ERRCODE='23514';
        END IF;
        IF NEW.closed THEN
            PERFORM 1 FROM ledger_balances WHERE owner_id=NEW.owner_id AND ledger_account_id=NEW.id
                AND normal_balance=0 FOR UPDATE;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'Cannot close an outstanding liability' USING ERRCODE='23514';
            END IF;
        END IF;
    END IF;
    NEW.change_xid:=pg_current_xact_id();
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER debt_guard BEFORE INSERT OR UPDATE ON debts FOR EACH ROW EXECUTE FUNCTION debt_guard();

-- +goose StatementBegin
CREATE FUNCTION debt_check_revision() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NOT NEW.closed AND EXISTS (SELECT 1 FROM users WHERE id=NEW.owner_id)
        AND NOT EXISTS (SELECT 1 FROM debt_terms_versions WHERE owner_id=NEW.owner_id AND debt_id=NEW.id AND revision=NEW.revision)
        AND NOT EXISTS (SELECT 1 FROM debt_facts WHERE owner_id=NEW.owner_id AND debt_id=NEW.id AND revision=NEW.revision) THEN
        RAISE EXCEPTION 'Empty debt revision' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE CONSTRAINT TRIGGER debt_check_revision AFTER INSERT OR UPDATE ON debts DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION debt_check_revision();

-- +goose StatementBegin
CREATE FUNCTION debt_calendar_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF pg_trigger_depth()=1 THEN
        RAISE EXCEPTION 'Debt occurrences are managed by the debt schedule' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER debt_calendar_guard BEFORE UPDATE ON scheduled_occurrences FOR EACH ROW
    WHEN (OLD.kind='DEBT') EXECUTE FUNCTION debt_calendar_guard();
CREATE TRIGGER debt_installment_guard BEFORE INSERT ON debt_schedule_installments
    FOR EACH ROW EXECUTE FUNCTION debt_calendar_guard();

-- +goose StatementBegin
CREATE FUNCTION debt_sync_calendar() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    d debts%ROWTYPE;
    items jsonb := '[]'::jsonb;
BEGIN
    IF TG_TABLE_NAME='debts' THEN
        d:=NEW;
    ELSE
        SELECT * INTO d FROM debts
        WHERE owner_id=NEW.owner_id AND id=NEW.debt_id AND revision=NEW.revision
            AND NOT closed AND change_xid=pg_current_xact_id();
        IF NOT FOUND OR NEW.effective_from<d.opening_date THEN
            RAISE EXCEPTION 'Invalid schedule revision' USING ERRCODE='23514';
        END IF;
        items:=NEW.snapshot->'items';
    END IF;

    UPDATE scheduled_occurrences o SET superseded_at=clock_timestamp(),revision=o.revision+1
    FROM debt_schedule_installments i
    WHERE i.owner_id=d.owner_id AND i.debt_id=d.id AND i.occurrence_id=o.id
      AND o.owner_id=d.owner_id AND o.superseded_at IS NULL AND o.paid_amount<o.planned_amount
      AND NOT EXISTS (SELECT 1 FROM jsonb_to_recordset(items) x(id uuid) WHERE x.id=i.id);

    IF NOT d.closed THEN
        WITH added AS (
            INSERT INTO scheduled_occurrences(owner_id,kind,direction,name,timezone,due_date,amount_mode,
                                              planned_amount,debt_id,debt_installment_id)
            SELECT d.owner_id,'DEBT','EXPENSE',d.name,d.timezone,x.due_date,
                CASE WHEN x.source IN ('CALCULATED','EARLY','ESTIMATED') THEN 'ESTIMATED' ELSE 'FIXED' END,
                x.amount,d.id,x.id
            FROM jsonb_to_recordset(items) x(id uuid,due_date date,amount numeric,source text)
            WHERE NOT EXISTS (
                SELECT 1 FROM debt_schedule_installments i JOIN scheduled_occurrences o ON o.id=i.occurrence_id
                WHERE i.owner_id=d.owner_id AND i.debt_id=d.id AND i.id=x.id AND i.total=x.amount
                  AND i.due_date=x.due_date AND o.superseded_at IS NULL
            )
            RETURNING id,debt_installment_id,due_date,planned_amount
        )
        INSERT INTO debt_schedule_installments(owner_id,debt_id,id,terms_revision,due_date,total,occurrence_id)
        SELECT d.owner_id,d.id,a.debt_installment_id,d.revision,a.due_date,a.planned_amount,a.id FROM added a;
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER debt_schedule_changed AFTER INSERT ON debt_terms_versions
    FOR EACH ROW EXECUTE FUNCTION debt_sync_calendar();
CREATE TRIGGER debt_closed AFTER UPDATE ON debts FOR EACH ROW WHEN (NEW.closed)
    EXECUTE FUNCTION debt_sync_calendar();

-- +goose StatementBegin
CREATE FUNCTION debt_fact_snapshot() RETURNS trigger LANGUAGE plpgsql AS $$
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
CREATE TRIGGER debt_fact_snapshot BEFORE INSERT ON debt_facts FOR EACH ROW EXECUTE FUNCTION debt_fact_snapshot();

-- +goose StatementBegin
CREATE FUNCTION debt_payment_confirmed() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    applied numeric:=NEW.amount-NEW.early_amount;
BEGIN
    IF NEW.installment_id IS NOT NULL THEN
        UPDATE scheduled_occurrences o SET paid_amount=least(o.planned_amount,o.paid_amount+applied),
            revision=o.revision+1
        FROM debts d
        WHERE d.owner_id=NEW.owner_id AND d.id=NEW.debt_id AND o.owner_id=d.owner_id
          AND o.debt_id=d.id AND o.debt_installment_id=NEW.installment_id
          AND o.superseded_at IS NULL AND o.status_override IS NULL AND o.paid_amount<o.planned_amount
          AND (d.kind='CARD' OR o.paid_amount+applied<=o.planned_amount);
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Invalid debt installment payment' USING ERRCODE='23514',CONSTRAINT='debt_payment_cap';
        END IF;
    END IF;
    INSERT INTO outbox_events(event_type,owner_id,aggregate_id,correlation_id,payload)
    VALUES ('debts.payment.confirmed',NEW.owner_id,NEW.id,NEW.id,jsonb_build_object('revision',NEW.revision));
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER debt_payment_confirmed AFTER INSERT ON debt_facts
    FOR EACH ROW WHEN (NEW.kind='PAYMENT') EXECUTE FUNCTION debt_payment_confirmed();

-- +goose StatementBegin
CREATE FUNCTION debt_verify_posting() RETURNS trigger LANGUAGE plpgsql AS $$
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
CREATE CONSTRAINT TRIGGER debt_opening_posting AFTER INSERT ON debts DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW WHEN (NEW.opening_balance<>0) EXECUTE FUNCTION debt_verify_posting();
CREATE CONSTRAINT TRIGGER debt_fact_posting AFTER INSERT ON debt_facts DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW WHEN (NEW.amount<>0) EXECUTE FUNCTION debt_verify_posting();

-- +goose StatementBegin
CREATE FUNCTION debt_verify_entry() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    d debts%ROWTYPE;
BEGIN
    SELECT * INTO d FROM debts WHERE owner_id=NEW.owner_id AND id=NEW.ledger_account_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM ledger_transactions t WHERE t.owner_id=d.owner_id AND t.id=NEW.ledger_transaction_id
          AND t.reverses_transaction_id IS NULL AND t.replaces_transaction_id IS NULL
          AND ((t.source_kind='opening' AND t.source_id=d.id AND t.business_date=d.opening_date
                AND NEW.side='CREDIT' AND d.opening_balance=NEW.amount)
            OR EXISTS (SELECT 1 FROM debt_facts f WHERE f.owner_id=d.owner_id AND f.debt_id=d.id
                AND f.ledger_transaction_id=t.id AND f.id=t.source_id AND t.source_kind='debt.'||lower(f.kind)))
    ) THEN
        RAISE EXCEPTION 'Missing debt fact for liability entry' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE CONSTRAINT TRIGGER debt_verify_entry AFTER INSERT ON ledger_entries DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION debt_verify_entry();

-- +goose Down
LOCK TABLE ledger_entries, debts, debt_terms_versions, debt_schedule_installments, debt_facts, debt_scenarios,
    scheduled_occurrences, outbox_events IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM debts) OR EXISTS (SELECT 1 FROM debt_scenarios)
       OR EXISTS (SELECT 1 FROM outbox_events WHERE event_type IN (
           'debts.payment.confirmed','debts.installment.upcoming','debts.installment.overdue')) THEN
        RAISE EXCEPTION 'Cannot remove debt history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TRIGGER debt_verify_entry ON ledger_entries;
DROP FUNCTION debt_verify_entry();
DROP TRIGGER debt_calendar_guard ON scheduled_occurrences;
ALTER TABLE scheduled_occurrences DROP CONSTRAINT calendar_supersession;
ALTER TABLE scheduled_occurrences ADD CONSTRAINT calendar_supersession
    CHECK (superseded_at IS NULL OR (paid_amount=0 AND status_override IS NULL));
DROP INDEX debt_payment_outbox;
DROP INDEX debt_reminder_outbox;
DROP TABLE debt_facts, debt_schedule_installments, debt_terms_versions, debts, debt_scenarios;
DROP FUNCTION debt_verify_posting();
DROP FUNCTION debt_payment_confirmed();
DROP FUNCTION debt_fact_snapshot();
DROP FUNCTION debt_sync_calendar();
DROP FUNCTION debt_calendar_guard();
DROP FUNCTION debt_check_revision();
DROP FUNCTION debt_guard();
