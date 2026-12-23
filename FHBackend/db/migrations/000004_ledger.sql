-- +goose Up
CREATE TABLE ledger_accounts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    code text NOT NULL CHECK (code ~ '^[A-Za-z0-9_:.-]{1,100}$'),
    account_type text NOT NULL CHECK (account_type IN ('ASSET', 'LIABILITY', 'EQUITY', 'INCOME', 'EXPENSE')),
    normal_side text NOT NULL CHECK (normal_side IN ('DEBIT', 'CREDIT')),
    technical boolean NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (owner_id, id),
    UNIQUE (owner_id, code),
    CHECK ((normal_side = 'DEBIT') = (account_type IN ('ASSET', 'EXPENSE'))),
    CHECK (technical = (account_type IN ('EQUITY', 'INCOME', 'EXPENSE')))
);

CREATE TABLE ledger_transactions (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    source_kind text NOT NULL CHECK (source_kind ~ '^[A-Za-z0-9_:.-]{1,100}$'),
    source_id uuid NOT NULL,
    business_date date NOT NULL CHECK (isfinite(business_date)),
    posted_at timestamptz NOT NULL DEFAULT clock_timestamp() CHECK (isfinite(posted_at)),
    sequence bigint GENERATED ALWAYS AS IDENTITY UNIQUE,
    currency text NOT NULL DEFAULT 'RUB' CHECK (currency = 'RUB'),
    reverses_transaction_id uuid,
    replaces_transaction_id uuid,
    posting_xid xid8 NOT NULL,
    UNIQUE (owner_id, id),
    FOREIGN KEY (owner_id, reverses_transaction_id) REFERENCES ledger_transactions(owner_id, id),
    FOREIGN KEY (owner_id, replaces_transaction_id) REFERENCES ledger_transactions(owner_id, id),
    CHECK (reverses_transaction_id IS NULL OR replaces_transaction_id IS NULL),
    CHECK (reverses_transaction_id <> id AND replaces_transaction_id <> id)
);

CREATE UNIQUE INDEX ledger_original_source_idx ON ledger_transactions (owner_id, source_kind, source_id)
    WHERE reverses_transaction_id IS NULL AND replaces_transaction_id IS NULL;
CREATE UNIQUE INDEX ledger_reversal_idx ON ledger_transactions (owner_id, reverses_transaction_id)
    WHERE reverses_transaction_id IS NOT NULL;
CREATE UNIQUE INDEX ledger_replacement_idx ON ledger_transactions (owner_id, replaces_transaction_id)
    WHERE replaces_transaction_id IS NOT NULL;
CREATE INDEX ledger_transactions_owner_date_idx ON ledger_transactions (owner_id, business_date, posted_at, id);

CREATE TABLE ledger_entries (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    ledger_transaction_id uuid NOT NULL,
    ledger_account_id uuid NOT NULL,
    side text NOT NULL CHECK (side IN ('DEBIT', 'CREDIT')),
    amount numeric(18,2) NOT NULL CHECK (amount > 0 AND amount < 'Infinity'::numeric),
    FOREIGN KEY (owner_id, ledger_transaction_id) REFERENCES ledger_transactions(owner_id, id),
    FOREIGN KEY (owner_id, ledger_account_id) REFERENCES ledger_accounts(owner_id, id)
);
CREATE INDEX ledger_entries_tx_idx ON ledger_entries (owner_id, ledger_transaction_id);
CREATE INDEX ledger_entries_account_idx ON ledger_entries (owner_id, ledger_account_id, ledger_transaction_id);

CREATE TABLE ledger_balances (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    ledger_account_id uuid NOT NULL,
    normal_balance numeric(18,2) NOT NULL DEFAULT 0
        CHECK (normal_balance > '-Infinity'::numeric AND normal_balance < 'Infinity'::numeric),
    last_ledger_sequence bigint NOT NULL DEFAULT 0 CHECK (last_ledger_sequence >= 0),
    version bigint NOT NULL DEFAULT 1 CHECK (version > 0),
    PRIMARY KEY (owner_id, ledger_account_id),
    FOREIGN KEY (owner_id, ledger_account_id) REFERENCES ledger_accounts(owner_id, id)
);

-- +goose StatementBegin
CREATE FUNCTION ledger_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF pg_trigger_depth() > 1 AND NOT EXISTS (SELECT 1 FROM users WHERE id = OLD.owner_id) THEN
            RETURN OLD;
        END IF;
    ELSIF TG_TABLE_NAME = 'ledger_balances' AND TG_OP IN ('INSERT', 'UPDATE') AND pg_trigger_depth() > 1 THEN
        RETURN NEW;
    END IF;
    RAISE EXCEPTION '% on % is not allowed', TG_OP, TG_TABLE_NAME USING ERRCODE = '55000';
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER ledger_account_guard BEFORE UPDATE OR DELETE ON ledger_accounts
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER ledger_transaction_guard BEFORE UPDATE OR DELETE ON ledger_transactions
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER ledger_entry_guard BEFORE UPDATE OR DELETE ON ledger_entries
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER ledger_balance_guard BEFORE INSERT OR UPDATE OR DELETE ON ledger_balances
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER ledger_account_truncate BEFORE TRUNCATE ON ledger_accounts
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER ledger_transaction_truncate BEFORE TRUNCATE ON ledger_transactions
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER ledger_entry_truncate BEFORE TRUNCATE ON ledger_entries
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER ledger_balance_truncate BEFORE TRUNCATE ON ledger_balances
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

-- +goose StatementBegin
CREATE FUNCTION ledger_open_balance() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO ledger_balances (owner_id, ledger_account_id) VALUES (NEW.owner_id, NEW.id);
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER ledger_open_balance AFTER INSERT ON ledger_accounts
    FOR EACH ROW EXECUTE FUNCTION ledger_open_balance();

-- +goose StatementBegin
CREATE FUNCTION ledger_check_insert() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    creator xid8;
BEGIN
    IF TG_TABLE_NAME = 'ledger_transactions' THEN
        NEW.posting_xid := pg_current_xact_id();
        RETURN NEW;
    END IF;
    SELECT posting_xid INTO creator FROM ledger_transactions
        WHERE owner_id = NEW.owner_id AND id = NEW.ledger_transaction_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Missing ledger transaction for owner' USING ERRCODE = '23503';
    END IF;
    IF creator <> pg_current_xact_id() OR EXISTS (
        SELECT 1 FROM ledger_transactions
        WHERE owner_id = NEW.owner_id AND reverses_transaction_id = NEW.ledger_transaction_id
    ) THEN
        RAISE EXCEPTION 'Cannot append to a closed ledger transaction' USING ERRCODE = '55000';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER ledger_create_header BEFORE INSERT ON ledger_transactions
    FOR EACH ROW EXECUTE FUNCTION ledger_check_insert();
CREATE TRIGGER ledger_append_entry BEFORE INSERT ON ledger_entries
    FOR EACH ROW EXECUTE FUNCTION ledger_check_insert();

-- +goose StatementBegin
CREATE FUNCTION ledger_apply_entries() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    accounts_updated bigint;
BEGIN
    WITH changes AS (
        SELECT e.owner_id, e.ledger_account_id, max(t.sequence) AS last_sequence,
            sum(CASE WHEN e.side = a.normal_side THEN e.amount ELSE -e.amount END) AS delta
        FROM inserted_entries e
        JOIN ledger_accounts a ON a.owner_id = e.owner_id AND a.id = e.ledger_account_id
        JOIN ledger_transactions t ON t.owner_id = e.owner_id AND t.id = e.ledger_transaction_id
        GROUP BY e.owner_id, e.ledger_account_id
    )
    UPDATE ledger_balances b
    SET normal_balance = b.normal_balance + c.delta,
        last_ledger_sequence = greatest(b.last_ledger_sequence, c.last_sequence),
        version = b.version + 1
    FROM changes c
    WHERE b.owner_id = c.owner_id AND b.ledger_account_id = c.ledger_account_id;
    GET DIAGNOSTICS accounts_updated = ROW_COUNT;
    IF accounts_updated <> (SELECT count(DISTINCT (owner_id, ledger_account_id)) FROM inserted_entries) THEN
        RAISE EXCEPTION 'Missing ledger balance' USING ERRCODE = '23503';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER ledger_apply_entries AFTER INSERT ON ledger_entries
    REFERENCING NEW TABLE AS inserted_entries
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_apply_entries();

-- +goose StatementBegin
CREATE FUNCTION ledger_validate_posting() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    posting ledger_transactions%ROWTYPE;
    original ledger_transactions%ROWTYPE;
    entry_count bigint;
    account_count bigint;
    net numeric;
BEGIN
    IF TG_TABLE_NAME = 'ledger_transactions' THEN
        posting := NEW;
    ELSE
        SELECT * INTO posting FROM ledger_transactions
            WHERE owner_id = NEW.owner_id AND id = NEW.ledger_transaction_id;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM users WHERE id = NEW.owner_id) THEN
        RETURN NULL;
    END IF;
    SELECT count(*), count(DISTINCT ledger_account_id), sum(CASE WHEN side = 'DEBIT' THEN amount ELSE -amount END)
        INTO entry_count, account_count, net
        FROM ledger_entries WHERE owner_id = posting.owner_id AND ledger_transaction_id = posting.id;
    IF entry_count < 2 OR account_count < 2 OR net <> 0 THEN
        RAISE EXCEPTION 'Ledger posting must balance across at least two accounts' USING ERRCODE = '23514';
    END IF;

    IF posting.reverses_transaction_id IS NULL AND posting.replaces_transaction_id IS NULL THEN
        RETURN NULL;
    END IF;
    SELECT * INTO original FROM ledger_transactions
        WHERE owner_id = posting.owner_id
            AND id = coalesce(posting.reverses_transaction_id, posting.replaces_transaction_id);
    IF NOT FOUND OR original.sequence >= posting.sequence OR original.posted_at > posting.posted_at
        OR original.reverses_transaction_id IS NOT NULL
        OR original.source_kind <> posting.source_kind OR original.source_id <> posting.source_id THEN
        RAISE EXCEPTION 'Invalid ledger correction reference' USING ERRCODE = '23514';
    END IF;
    IF posting.replaces_transaction_id IS NOT NULL THEN
        IF NOT EXISTS (
            SELECT 1 FROM ledger_transactions
            WHERE owner_id = posting.owner_id AND reverses_transaction_id = original.id
                AND posting_xid = posting.posting_xid AND posted_at = posting.posted_at
        ) THEN
            RAISE EXCEPTION 'Replacement requires a reversal in the same transaction at the same time' USING ERRCODE = '23514';
        END IF;
        RETURN NULL;
    END IF;

    IF posting.business_date <> original.business_date OR EXISTS (
        SELECT 1 FROM ledger_entries
        WHERE owner_id = posting.owner_id AND ledger_transaction_id IN (posting.id, original.id)
        GROUP BY ledger_account_id, amount,
            CASE WHEN ledger_transaction_id = original.id THEN side
                WHEN side = 'DEBIT' THEN 'CREDIT' ELSE 'DEBIT' END
        HAVING count(*) FILTER (WHERE ledger_transaction_id = posting.id)
            <> count(*) FILTER (WHERE ledger_transaction_id = original.id)
    ) THEN
        RAISE EXCEPTION 'Reversal must mirror original date and every entry' USING ERRCODE = '23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE CONSTRAINT TRIGGER ledger_check_header AFTER INSERT ON ledger_transactions
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ledger_validate_posting();
CREATE CONSTRAINT TRIGGER ledger_check_entry AFTER INSERT ON ledger_entries
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION ledger_validate_posting();

-- +goose Down
LOCK TABLE ledger_accounts, ledger_transactions, ledger_entries, ledger_balances IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM ledger_accounts) OR EXISTS (SELECT 1 FROM ledger_transactions)
        OR EXISTS (SELECT 1 FROM ledger_entries) OR EXISTS (SELECT 1 FROM ledger_balances) THEN
        RAISE EXCEPTION 'Cannot remove Ledger while financial data exists';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE ledger_balances;
DROP TABLE ledger_entries;
DROP TABLE ledger_transactions;
DROP TABLE ledger_accounts;
DROP FUNCTION ledger_validate_posting();
DROP FUNCTION ledger_apply_entries();
DROP FUNCTION ledger_check_insert();
DROP FUNCTION ledger_open_balance();
DROP FUNCTION ledger_guard();
