-- +goose Up
-- +goose StatementBegin
CREATE FUNCTION debt_statement_minimum() RETURNS trigger LANGUAGE plpgsql AS $$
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
CREATE TRIGGER debt_statement_minimum BEFORE INSERT ON scheduled_occurrences
    FOR EACH ROW WHEN (NEW.kind='DEBT') EXECUTE FUNCTION debt_statement_minimum();

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    LOCK TABLE debt_facts IN SHARE ROW EXCLUSIVE MODE;
    IF EXISTS (SELECT FROM debt_facts WHERE kind='STATEMENT' AND details ? 'matched_installment_id') THEN
        RAISE EXCEPTION 'Previous version cannot read linked statement payments';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TRIGGER debt_statement_minimum ON scheduled_occurrences;
DROP FUNCTION debt_statement_minimum();
