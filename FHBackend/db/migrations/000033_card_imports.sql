-- +goose Up
ALTER TABLE import_references
    ALTER COLUMN account_id DROP NOT NULL,
    ADD COLUMN card_id uuid,
    ADD CONSTRAINT import_card_owner FOREIGN KEY(owner_id,card_id) REFERENCES debts(owner_id,id),
    ADD CONSTRAINT import_one_source CHECK ((account_id IS NULL)<>(card_id IS NULL));
CREATE UNIQUE INDEX import_card_external ON import_references(owner_id,card_id,external_id)
    WHERE card_id IS NOT NULL AND external_id IS NOT NULL;

-- +goose StatementBegin
CREATE FUNCTION import_card_source() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (SELECT FROM debts WHERE owner_id=NEW.owner_id AND id=NEW.card_id AND kind='CARD') THEN
        RAISE EXCEPTION 'Invalid card source' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER import_card_source BEFORE INSERT ON import_references
    FOR EACH ROW WHEN (NEW.card_id IS NOT NULL) EXECUTE FUNCTION import_card_source();

DROP TRIGGER import_check_payment ON debt_facts;
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION import_check_payment() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (SELECT FROM import_references WHERE owner_id=NEW.owner_id
        AND (account_id=NEW.account_id OR card_id=NEW.debt_id) AND external_id=NEW.external_id) THEN
        RAISE EXCEPTION 'External ID already imported' USING ERRCODE='23505';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER import_check_payment AFTER INSERT ON debt_facts FOR EACH ROW
    WHEN (NEW.kind IN ('PAYMENT','PURCHASE','REFUND') AND NEW.external_id IS NOT NULL)
    EXECUTE FUNCTION import_check_payment();

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    LOCK TABLE import_references,import_batches,import_rows IN ACCESS EXCLUSIVE MODE;
    IF EXISTS (SELECT FROM import_references WHERE card_id IS NOT NULL)
        OR EXISTS (SELECT FROM import_batches WHERE jsonb_path_exists(details,'$.**.card_id'))
        OR EXISTS (SELECT FROM import_rows WHERE details->'decision' ? 'card_id') THEN
        RAISE EXCEPTION 'Previous version cannot read card imports';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TRIGGER import_card_source ON import_references;
DROP FUNCTION import_card_source();
DROP TRIGGER import_check_payment ON debt_facts;
-- +goose StatementBegin
CREATE OR REPLACE FUNCTION import_check_payment() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (SELECT FROM import_references WHERE owner_id=NEW.owner_id
        AND account_id=NEW.account_id AND external_id=NEW.external_id) THEN
        RAISE EXCEPTION 'Payment external ID already imported' USING ERRCODE='23505';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER import_check_payment AFTER INSERT ON debt_facts FOR EACH ROW
    WHEN (NEW.kind='PAYMENT' AND NEW.external_id IS NOT NULL) EXECUTE FUNCTION import_check_payment();
DROP INDEX import_card_external;
ALTER TABLE import_references DROP CONSTRAINT import_one_source, DROP COLUMN card_id, ALTER COLUMN account_id SET NOT NULL;
