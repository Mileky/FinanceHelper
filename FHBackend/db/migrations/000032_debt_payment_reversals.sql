-- +goose Up
CREATE TABLE debt_payment_reversals (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    debt_id uuid NOT NULL,
    payment_id uuid PRIMARY KEY,
    revision bigint NOT NULL CHECK (revision>2),
    reversal_transaction_id uuid NOT NULL UNIQUE,
    reason text NOT NULL CHECK (length(btrim(reason))>0 AND length(reason)<=500),
    replacement_id uuid UNIQUE CHECK (replacement_id<>payment_id),
    created_at timestamptz NOT NULL,
    UNIQUE(owner_id,debt_id,revision),
    FOREIGN KEY(owner_id,debt_id,payment_id) REFERENCES debt_facts(owner_id,debt_id,id),
    FOREIGN KEY(owner_id,debt_id,replacement_id) REFERENCES debt_facts(owner_id,debt_id,id)
        DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(owner_id,reversal_transaction_id) REFERENCES ledger_transactions(owner_id,id)
);
CREATE TRIGGER payment_reversal_immutable BEFORE UPDATE OR DELETE ON debt_payment_reversals
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER payment_reversal_truncate BEFORE TRUNCATE ON debt_payment_reversals
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

CREATE VIEW active_debt_facts AS
SELECT f.* FROM debt_facts f WHERE NOT EXISTS (
    SELECT FROM debt_payment_reversals r WHERE r.owner_id=f.owner_id AND r.payment_id=f.id
);

-- +goose StatementBegin
CREATE FUNCTION apply_payment_reversal() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    original debt_facts%ROWTYPE;
    period date;
BEGIN
    SELECT p.* INTO original FROM debt_facts p
    JOIN debts d ON d.owner_id=p.owner_id AND d.id=p.debt_id
    JOIN ledger_transactions t ON t.owner_id=p.owner_id AND t.reverses_transaction_id=p.ledger_transaction_id
    WHERE p.owner_id=NEW.owner_id AND p.debt_id=NEW.debt_id AND p.id=NEW.payment_id AND p.kind='PAYMENT'
        AND d.revision=NEW.revision AND p.revision<NEW.revision AND NOT d.closed
        AND d.change_xid=pg_current_xact_id() AND t.posting_xid=pg_current_xact_id()
        AND t.id=NEW.reversal_transaction_id AND t.source_id=p.id AND t.source_kind='debt.payment';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Missing payment or reversal journal' USING ERRCODE='23514';
    END IF;
    IF original.installment_id IS NOT NULL THEN
        UPDATE scheduled_occurrences o SET revision=o.revision+1, paid_amount=least(o.planned_amount,(
            SELECT coalesce(sum(f.amount-f.early_amount),0) FROM active_debt_facts f
            WHERE f.owner_id=o.owner_id AND f.debt_id=o.debt_id AND f.kind='PAYMENT'
                AND (f.installment_id=o.debt_installment_id OR EXISTS (
                    SELECT FROM debt_facts s WHERE s.owner_id=o.owner_id AND s.debt_id=o.debt_id
                    AND s.kind='STATEMENT' AND s.details->>'matched_installment_id'=o.debt_installment_id::text
                    AND jsonb_exists(s.details->'matched_payment_ids',f.id::text)
                ))
        ))
        WHERE o.owner_id=NEW.owner_id AND o.debt_id=NEW.debt_id AND o.debt_installment_id=original.installment_id
            AND o.superseded_at IS NULL AND o.status_override IS NULL;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Inactive installment' USING ERRCODE='23514',CONSTRAINT='debt_payment_cap';
        END IF;
    END IF;
    period:=date_trunc('month',original.business_date::timestamp)::date;
    INSERT INTO analytics_months(owner_id,year_month) VALUES(NEW.owner_id,period)
    ON CONFLICT(owner_id,year_month) DO UPDATE SET
        source_version=analytics_months.source_version+1, failed=false, refresh_until=NULL;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER payment_reversed AFTER INSERT ON debt_payment_reversals
    FOR EACH ROW EXECUTE FUNCTION apply_payment_reversal();

-- +goose StatementBegin
CREATE FUNCTION verify_payment_reversal() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT FROM users WHERE id=NEW.owner_id) THEN
        RETURN NULL;
    END IF;
    IF TG_TABLE_NAME='ledger_transactions' THEN
        IF NOT EXISTS (SELECT FROM debt_payment_reversals r
                WHERE r.owner_id=NEW.owner_id AND r.reversal_transaction_id=NEW.id AND r.payment_id=NEW.source_id) THEN
            RAISE EXCEPTION 'Unlinked payment reversal' USING ERRCODE='23514';
        END IF;
    ELSIF NEW.replacement_id IS NOT NULL AND NOT EXISTS (
        SELECT FROM debt_facts f WHERE f.owner_id=NEW.owner_id AND f.debt_id=NEW.debt_id
            AND f.id=NEW.replacement_id AND f.revision=NEW.revision+1 AND f.kind='PAYMENT'
    ) THEN
        RAISE EXCEPTION 'Missing replacement payment' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE CONSTRAINT TRIGGER debt_reversal_link AFTER INSERT ON ledger_transactions DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW WHEN (NEW.source_kind='debt.payment' AND NEW.reverses_transaction_id IS NOT NULL)
    EXECUTE FUNCTION verify_payment_reversal();
CREATE CONSTRAINT TRIGGER debt_replacement_link AFTER INSERT ON debt_payment_reversals DEFERRABLE INITIALLY DEFERRED
    FOR EACH ROW EXECUTE FUNCTION verify_payment_reversal();

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION debt_check_revision() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NOT NEW.closed AND EXISTS (SELECT 1 FROM users WHERE id=NEW.owner_id)
        AND NOT EXISTS (SELECT 1 FROM debt_terms_versions WHERE owner_id=NEW.owner_id AND debt_id=NEW.id AND revision=NEW.revision)
        AND NOT EXISTS (SELECT 1 FROM debt_facts WHERE owner_id=NEW.owner_id AND debt_id=NEW.id AND revision=NEW.revision)
        AND NOT EXISTS (SELECT 1 FROM debt_payment_reversals WHERE owner_id=NEW.owner_id AND debt_id=NEW.id AND revision=NEW.revision) THEN
        RAISE EXCEPTION 'Empty debt revision' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION debt_verify_entry() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    d debts%ROWTYPE;
BEGIN
    SELECT * INTO d FROM debts WHERE owner_id=NEW.owner_id AND id=NEW.ledger_account_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;
    IF EXISTS (SELECT FROM debt_payment_reversals r WHERE r.owner_id=d.owner_id AND r.debt_id=d.id
            AND r.reversal_transaction_id=NEW.ledger_transaction_id) THEN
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

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION debt_statement_minimum() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    bill debt_facts%ROWTYPE;
    matched integer;
    applied numeric;
BEGIN
    SELECT f.* INTO bill FROM debts d
    JOIN debt_facts f ON f.owner_id=d.owner_id AND f.debt_id=d.id AND f.revision=d.revision
    WHERE d.owner_id=NEW.owner_id AND d.id=NEW.debt_id AND d.kind='CARD'
        AND f.kind='STATEMENT' AND f.details->>'matched_installment_id'=NEW.debt_installment_id::text;
    IF NOT FOUND THEN
        RETURN NEW;
    END IF;
    SELECT count(*),sum(p.amount) INTO matched,applied
    FROM active_debt_facts p WHERE p.owner_id=NEW.owner_id AND p.debt_id=NEW.debt_id
        AND p.kind='PAYMENT' AND p.installment_id IS NULL AND p.revision<bill.revision
        AND p.business_date>=bill.business_date AND jsonb_exists(bill.details->'matched_payment_ids',p.id::text)
        AND NOT EXISTS (
            SELECT FROM debt_facts prior WHERE prior.owner_id=p.owner_id AND prior.debt_id=p.debt_id
                AND prior.kind='STATEMENT' AND prior.revision<bill.revision
                AND jsonb_exists(prior.details->'matched_payment_ids',p.id::text)
        );
    IF matched=0 OR matched<>jsonb_array_length(bill.details->'matched_payment_ids') THEN
        RAISE EXCEPTION 'Invalid statement payments' USING ERRCODE='23514',CONSTRAINT='debt_payment_cap';
    END IF;
    NEW.paid_amount:=least(NEW.planned_amount,applied);
    RETURN NEW;
END;
$$;
-- +goose StatementEnd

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

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    LOCK TABLE debt_payment_reversals IN ACCESS EXCLUSIVE MODE;
    IF EXISTS (SELECT FROM debt_payment_reversals) THEN
        RAISE EXCEPTION 'Previous version would count reversed payments';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TRIGGER debt_reversal_link ON ledger_transactions;
DROP TRIGGER debt_replacement_link ON debt_payment_reversals;
DROP TRIGGER payment_reversed ON debt_payment_reversals;
DROP FUNCTION verify_payment_reversal(),apply_payment_reversal();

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
FROM debt_facts p WHERE p.kind='PAYMENT' AND p.principal>0;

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
FROM debt_facts f JOIN system_categories c ON c.code='MANDATORY_PAYMENTS'
WHERE f.kind IN ('PURCHASE','REFUND') OR (f.kind='PAYMENT' AND f.amount>f.principal);

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION debt_statement_minimum() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    bill debt_facts%ROWTYPE;
    matched integer;
    applied numeric;
BEGIN
    SELECT f.* INTO bill FROM debts d
    JOIN debt_facts f ON f.owner_id=d.owner_id AND f.debt_id=d.id AND f.revision=d.revision
    WHERE d.owner_id=NEW.owner_id AND d.id=NEW.debt_id AND d.kind='CARD'
        AND f.kind='STATEMENT' AND f.details->>'matched_installment_id'=NEW.debt_installment_id::text;
    IF NOT FOUND THEN
        RETURN NEW;
    END IF;
    SELECT count(*),sum(p.amount) INTO matched,applied
    FROM debt_facts p WHERE p.owner_id=NEW.owner_id AND p.debt_id=NEW.debt_id
        AND p.kind='PAYMENT' AND p.installment_id IS NULL AND p.revision<bill.revision
        AND p.business_date>=bill.business_date AND jsonb_exists(bill.details->'matched_payment_ids',p.id::text)
        AND NOT EXISTS (
            SELECT FROM debt_facts prior WHERE prior.owner_id=p.owner_id AND prior.debt_id=p.debt_id
                AND prior.kind='STATEMENT' AND prior.revision<bill.revision
                AND jsonb_exists(prior.details->'matched_payment_ids',p.id::text)
        );
    IF matched=0 OR matched<>jsonb_array_length(bill.details->'matched_payment_ids') THEN
        RAISE EXCEPTION 'Invalid statement payments' USING ERRCODE='23514',CONSTRAINT='debt_payment_cap';
    END IF;
    NEW.paid_amount:=least(NEW.planned_amount,applied);
    RETURN NEW;
END;
$$;
-- +goose StatementEnd

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION debt_verify_entry() RETURNS trigger LANGUAGE plpgsql AS $$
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

-- +goose StatementBegin
CREATE OR REPLACE FUNCTION debt_check_revision() RETURNS trigger LANGUAGE plpgsql AS $$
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

DROP VIEW active_debt_facts;
DROP TABLE debt_payment_reversals;
