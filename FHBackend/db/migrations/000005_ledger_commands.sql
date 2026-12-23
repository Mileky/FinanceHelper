-- +goose Up
CREATE TABLE ledger_commands (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    command_kind text NOT NULL CHECK (command_kind IN ('create_account','post','reverse','replace')),
    idempotency_key text NOT NULL CHECK (idempotency_key ~ '^[!-~]{1,128}$'),
    request_hash bytea NOT NULL CHECK (octet_length(request_hash) = 32),
    UNIQUE (owner_id, command_kind, idempotency_key),
    UNIQUE (owner_id, id, command_kind)
);

CREATE TABLE ledger_audit (
    command_id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    command_kind text NOT NULL,
    actor_id uuid NOT NULL CHECK (actor_id = owner_id),
    correlation_id uuid NOT NULL,
    reason text NOT NULL CHECK (reason ~ '^[A-Za-z0-9_:.-]{1,100}$'),
    account_id uuid UNIQUE,
    original_transaction_id uuid,
    reversal_transaction_id uuid UNIQUE,
    transaction_id uuid UNIQUE,
    posted_at timestamptz NOT NULL CHECK (isfinite(posted_at)),
    FOREIGN KEY (owner_id, command_id, command_kind)
        REFERENCES ledger_commands(owner_id, id, command_kind),
    FOREIGN KEY (owner_id, account_id) REFERENCES ledger_accounts(owner_id, id),
    FOREIGN KEY (owner_id, original_transaction_id) REFERENCES ledger_transactions(owner_id, id),
    FOREIGN KEY (owner_id, reversal_transaction_id) REFERENCES ledger_transactions(owner_id, id),
    FOREIGN KEY (owner_id, transaction_id) REFERENCES ledger_transactions(owner_id, id),
    CHECK ((command_kind = 'create_account') = (account_id IS NOT NULL)),
    CHECK ((command_kind IN ('reverse','replace')) = (original_transaction_id IS NOT NULL)),
    CHECK ((command_kind IN ('reverse','replace')) = (reversal_transaction_id IS NOT NULL)),
    CHECK ((command_kind IN ('post','replace')) = (transaction_id IS NOT NULL))
);
CREATE INDEX ledger_audit_owner_time_idx ON ledger_audit(owner_id, posted_at, command_id);

-- +goose StatementBegin
CREATE FUNCTION ledger_check_receipt() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.reversal_transaction_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM ledger_transactions
        WHERE owner_id = NEW.owner_id AND id = NEW.reversal_transaction_id
          AND reverses_transaction_id = NEW.original_transaction_id
          AND posted_at = NEW.posted_at AND posting_xid = pg_current_xact_id()
    ) THEN
        RAISE EXCEPTION 'Invalid reversal receipt' USING ERRCODE = '23514';
    END IF;
    IF NEW.transaction_id IS NOT NULL AND NOT EXISTS (
        SELECT 1 FROM ledger_transactions
        WHERE owner_id = NEW.owner_id AND id = NEW.transaction_id
          AND reverses_transaction_id IS NULL
          AND replaces_transaction_id IS NOT DISTINCT FROM NEW.original_transaction_id
          AND posted_at = NEW.posted_at AND posting_xid = pg_current_xact_id()
    ) THEN
        RAISE EXCEPTION 'Invalid posting receipt' USING ERRCODE = '23514';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER ledger_receipt_links BEFORE INSERT ON ledger_audit
    FOR EACH ROW EXECUTE FUNCTION ledger_check_receipt();

CREATE TABLE ledger_outbox (
    command_id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    event_type text NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    published_at timestamptz,
    FOREIGN KEY (owner_id, command_id, event_type)
        REFERENCES ledger_commands(owner_id, id, command_kind)
);
CREATE INDEX ledger_outbox_owner_idx ON ledger_outbox(owner_id);
ALTER TABLE ledger_commands ADD CONSTRAINT ledger_receipt_required
    FOREIGN KEY (id) REFERENCES ledger_audit(command_id) DEFERRABLE INITIALLY DEFERRED;
ALTER TABLE ledger_commands ADD CONSTRAINT ledger_event_required
    FOREIGN KEY (id) REFERENCES ledger_outbox(command_id) DEFERRABLE INITIALLY DEFERRED;

-- +goose StatementBegin
CREATE FUNCTION ledger_command_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'DELETE' THEN
        IF NOT EXISTS (SELECT 1 FROM users WHERE id = OLD.owner_id) THEN
            RETURN OLD;
        END IF;
    END IF;
    RAISE EXCEPTION 'immutable ledger command' USING ERRCODE = '23514';
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER ledger_commands_immutable BEFORE UPDATE OR DELETE ON ledger_commands
    FOR EACH ROW EXECUTE FUNCTION ledger_command_guard();
CREATE TRIGGER ledger_audit_immutable BEFORE UPDATE OR DELETE ON ledger_audit
    FOR EACH ROW EXECUTE FUNCTION ledger_command_guard();
CREATE TRIGGER ledger_commands_no_truncate BEFORE TRUNCATE ON ledger_commands
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_command_guard();
CREATE TRIGGER ledger_audit_no_truncate BEFORE TRUNCATE ON ledger_audit
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_command_guard();

-- +goose Down
LOCK TABLE ledger_commands, ledger_audit, ledger_outbox IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM ledger_commands) THEN
        RAISE EXCEPTION 'cannot remove ledger command history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE ledger_outbox, ledger_audit, ledger_commands;
DROP FUNCTION ledger_check_receipt();
DROP FUNCTION ledger_command_guard();
