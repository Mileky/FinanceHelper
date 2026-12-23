-- +goose Up
CREATE TABLE account_opening_revisions (
    command_id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    batch_id uuid NOT NULL,
    account_id uuid NOT NULL,
    expected_revision bigint NOT NULL CHECK (expected_revision>0),
    old_date date NOT NULL CHECK (isfinite(old_date)),
    old_balance numeric(18,2) NOT NULL CHECK (abs(old_balance)<'Infinity'::numeric),
    new_date date NOT NULL CHECK (isfinite(new_date) AND new_date<old_date),
    new_balance numeric(18,2) NOT NULL CHECK (abs(new_balance)<'Infinity'::numeric),
    original_transaction_id uuid,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE(owner_id,account_id,new_date),
    CHECK ((old_balance=0)=(original_transaction_id IS NULL)),
    FOREIGN KEY (owner_id,account_id) REFERENCES financial_accounts(owner_id,id),
    FOREIGN KEY (owner_id,command_id) REFERENCES daily_commands(owner_id,id) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY (owner_id,original_transaction_id) REFERENCES ledger_transactions(owner_id,id)
);
CREATE TRIGGER opening_history_immutable BEFORE UPDATE OR DELETE ON account_opening_revisions
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER opening_history_truncate BEFORE TRUNCATE ON account_opening_revisions
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

DROP TRIGGER financial_account_guard ON financial_accounts;
CREATE TRIGGER financial_account_guard BEFORE INSERT ON financial_accounts
    FOR EACH ROW EXECUTE FUNCTION financial_account_guard();
CREATE TRIGGER financial_account_update BEFORE UPDATE ON financial_accounts
    FOR EACH ROW WHEN (pg_trigger_depth()=0 OR NEW.opening_date>=OLD.opening_date
        OR OLD.archived_at IS NOT NULL OR NEW.archived_at IS NOT NULL
        OR NEW.revision<>OLD.revision+1 OR NEW.id<>OLD.id OR NEW.owner_id<>OLD.owner_id
        OR NEW.ledger_account_id<>OLD.ledger_account_id OR NEW.kind<>OLD.kind OR NEW.name<>OLD.name)
    EXECUTE FUNCTION financial_account_guard();

-- +goose StatementBegin
CREATE FUNCTION apply_opening_revision() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    UPDATE financial_accounts a SET opening_date=NEW.new_date,opening_balance=NEW.new_balance,
        revision=a.revision+1
    FROM ledger_balances b
    WHERE a.owner_id=NEW.owner_id AND a.id=NEW.account_id AND a.archived_at IS NULL
      AND a.opening_date=NEW.old_date AND a.opening_balance=NEW.old_balance
      AND b.owner_id=a.owner_id AND b.ledger_account_id=a.ledger_account_id
      AND a.revision+b.version-1-CASE WHEN a.opening_balance=0 THEN 0 ELSE 1 END=NEW.expected_revision;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Stale account opening' USING ERRCODE='23514',CONSTRAINT='opening_revision';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER apply_opening_revision AFTER INSERT ON account_opening_revisions
    FOR EACH ROW EXECUTE FUNCTION apply_opening_revision();

-- +goose StatementBegin
CREATE FUNCTION validate_opening_revision() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    asset uuid;
    carried numeric;
    first_activity date;
    receipt ledger_audit%ROWTYPE;
BEGIN
    SELECT ledger_account_id INTO asset FROM financial_accounts
    WHERE owner_id=NEW.owner_id AND id=NEW.account_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM daily_commands WHERE owner_id=NEW.owner_id AND id=NEW.command_id
        AND scope='import.'||NEW.batch_id||'.rebase') THEN
        RAISE EXCEPTION 'Missing import approval receipt' USING ERRCODE='23514';
    END IF;
    IF NEW.old_balance<>0 OR NEW.new_balance<>0 THEN
        SELECT a.* INTO receipt FROM ledger_audit a JOIN ledger_commands c
            ON c.owner_id=a.owner_id AND c.id=a.command_id
        WHERE c.owner_id=NEW.owner_id AND c.idempotency_key=NEW.command_id::text||'.rebase.opening'
          AND a.reason='rebase.opening';
        IF NOT FOUND OR receipt.original_transaction_id IS DISTINCT FROM NEW.original_transaction_id
            OR (receipt.transaction_id IS NULL)<>(NEW.new_balance=0) THEN
            RAISE EXCEPTION 'Missing opening posting' USING ERRCODE='23514';
        END IF;
        IF NEW.old_balance<>0 AND NOT EXISTS (
            SELECT 1 FROM ledger_transactions t JOIN ledger_entries e ON e.owner_id=t.owner_id AND e.ledger_transaction_id=t.id
            JOIN ledger_transactions r ON r.owner_id=t.owner_id AND r.reverses_transaction_id=t.id
            WHERE t.owner_id=NEW.owner_id AND t.id=NEW.original_transaction_id AND t.source_kind='opening'
              AND t.business_date=NEW.old_date AND e.ledger_account_id=asset
              AND (CASE WHEN e.side='DEBIT' THEN e.amount ELSE -e.amount END)=NEW.old_balance
              AND r.id=receipt.reversal_transaction_id AND r.posting_xid=pg_current_xact_id()
        ) THEN
            RAISE EXCEPTION 'Invalid reversal of original opening' USING ERRCODE='23514';
        END IF;
        IF NEW.new_balance<>0 AND NOT EXISTS (
            SELECT 1 FROM ledger_transactions t JOIN ledger_entries e ON e.owner_id=t.owner_id AND e.ledger_transaction_id=t.id
            WHERE t.owner_id=NEW.owner_id AND t.id=receipt.transaction_id AND t.source_kind='opening'
              AND t.business_date=NEW.new_date AND e.ledger_account_id=asset
              AND (CASE WHEN e.side='DEBIT' THEN e.amount ELSE -e.amount END)=NEW.new_balance
              AND t.posting_xid=pg_current_xact_id()
        ) THEN
            RAISE EXCEPTION 'Invalid new opening' USING ERRCODE='23514';
        END IF;
    END IF;
    SELECT coalesce(sum(CASE WHEN e.side='DEBIT' THEN e.amount ELSE -e.amount END),0),
           min(t.business_date) FILTER (WHERE t.source_kind<>'opening' AND t.posting_xid=pg_current_xact_id())
      INTO carried,first_activity
      FROM ledger_entries e JOIN ledger_transactions t ON t.owner_id=e.owner_id AND t.id=e.ledger_transaction_id
      WHERE e.owner_id=NEW.owner_id AND e.ledger_account_id=asset AND t.business_date<NEW.old_date;
    IF carried<>NEW.old_balance OR first_activity IS DISTINCT FROM NEW.new_date THEN
        RAISE EXCEPTION 'Imported rows do not reconcile the old and new openings'
            USING ERRCODE='23514',CONSTRAINT='opening_carry';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE CONSTRAINT TRIGGER validate_opening_revision AFTER INSERT ON account_opening_revisions
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION validate_opening_revision();

-- +goose Down
LOCK TABLE financial_accounts, account_opening_revisions, daily_commands IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM account_opening_revisions) OR EXISTS (SELECT 1 FROM daily_commands WHERE scope LIKE 'import.%') THEN
        RAISE EXCEPTION 'Cannot remove financial import history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TRIGGER financial_account_guard ON financial_accounts;
DROP TRIGGER financial_account_update ON financial_accounts;
CREATE TRIGGER financial_account_guard BEFORE INSERT OR UPDATE ON financial_accounts
    FOR EACH ROW EXECUTE FUNCTION financial_account_guard();
DROP TABLE account_opening_revisions;
DROP FUNCTION apply_opening_revision();
DROP FUNCTION validate_opening_revision();
