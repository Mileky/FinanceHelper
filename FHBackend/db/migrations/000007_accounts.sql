-- +goose Up
CREATE TABLE financial_accounts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name text NOT NULL CHECK (char_length(name) BETWEEN 1 AND 100 AND btrim(name) <> ''),
    kind text NOT NULL CHECK (kind IN ('CASH', 'DEBIT', 'SAVINGS')),
    opening_date date NOT NULL CHECK (isfinite(opening_date)),
    opening_balance numeric(18,2) NOT NULL
        CHECK (opening_balance > '-Infinity'::numeric AND opening_balance < 'Infinity'::numeric),
    ledger_account_id uuid NOT NULL,
    archived_at timestamptz CHECK (isfinite(archived_at)),
    revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
    UNIQUE (owner_id, id),
    UNIQUE (owner_id, ledger_account_id),
    FOREIGN KEY (owner_id, ledger_account_id) REFERENCES ledger_accounts(owner_id, id)
);

-- +goose StatementBegin
CREATE FUNCTION financial_account_guard() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    amount numeric;
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.archived_at IS NOT NULL OR NOT EXISTS (
            SELECT 1 FROM ledger_accounts
            WHERE owner_id = NEW.owner_id AND id = NEW.ledger_account_id AND account_type = 'ASSET'
        ) THEN
            RAISE EXCEPTION 'A financial account needs an active asset of its owner' USING ERRCODE = '23514';
        END IF;
    ELSE
        IF OLD.archived_at IS NOT NULL OR NEW.id <> OLD.id OR NEW.owner_id <> OLD.owner_id
            OR NEW.ledger_account_id <> OLD.ledger_account_id OR NEW.opening_date <> OLD.opening_date
            OR NEW.opening_balance <> OLD.opening_balance OR NEW.revision <> OLD.revision + 1 THEN
            RAISE EXCEPTION 'Invalid financial account revision' USING ERRCODE = '23514';
        END IF;
        IF NEW.archived_at IS NOT NULL THEN
            SELECT normal_balance INTO amount FROM ledger_balances
            WHERE owner_id = OLD.owner_id AND ledger_account_id = OLD.ledger_account_id FOR UPDATE;
            IF NOT FOUND OR amount <> 0 THEN
                RAISE EXCEPTION 'Cannot archive a nonzero balance' USING ERRCODE = '23514';
            END IF;
        END IF;
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER financial_account_guard BEFORE INSERT OR UPDATE ON financial_accounts
    FOR EACH ROW EXECUTE FUNCTION financial_account_guard();
CREATE TRIGGER financial_account_delete BEFORE DELETE ON financial_accounts
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER financial_account_truncate BEFORE TRUNCATE ON financial_accounts
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

-- +goose StatementBegin
CREATE FUNCTION financial_account_entry_guard() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    account financial_accounts%ROWTYPE;
BEGIN
    SELECT * INTO account FROM financial_accounts
        WHERE owner_id = NEW.owner_id AND ledger_account_id = NEW.ledger_account_id FOR SHARE;
    IF FOUND AND (account.archived_at IS NOT NULL OR EXISTS (
        SELECT 1 FROM ledger_transactions
        WHERE owner_id = NEW.owner_id AND id = NEW.ledger_transaction_id
            AND business_date < account.opening_date
    )) THEN
        RAISE EXCEPTION 'Financial account is closed or posting predates opening' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER financial_account_entry_guard BEFORE INSERT ON ledger_entries
    FOR EACH ROW EXECUTE FUNCTION financial_account_entry_guard();

-- +goose Down
LOCK TABLE ledger_entries, financial_accounts IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM financial_accounts) THEN
        RAISE EXCEPTION 'Cannot remove financial accounts while data exists';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TRIGGER financial_account_entry_guard ON ledger_entries;
DROP FUNCTION financial_account_entry_guard();
DROP TABLE financial_accounts;
DROP FUNCTION financial_account_guard();
