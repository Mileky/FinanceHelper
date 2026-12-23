-- +goose Up
CREATE TABLE daily_commands (
    id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    scope text NOT NULL,
    idempotency_key text NOT NULL CHECK (idempotency_key ~ '^[!-~]{1,128}$'),
    request_hash bytea NOT NULL CHECK (octet_length(request_hash) = 32),
    correlation_id uuid NOT NULL,
    result jsonb NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE(owner_id, scope, idempotency_key),
    UNIQUE(owner_id, id)
);
CREATE TRIGGER daily_commands_immutable BEFORE UPDATE OR DELETE ON daily_commands
    FOR EACH ROW EXECUTE FUNCTION ledger_command_guard();

CREATE TABLE financial_operations (
    id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind text NOT NULL CHECK (kind IN ('INCOME','EXPENSE','TRANSFER','REFUND','ADJUSTMENT')),
    account_id uuid NOT NULL,
    target_account_id uuid,
    purchase_id uuid,
    business_date date NOT NULL CHECK (isfinite(business_date)),
    amount numeric(18,2) NOT NULL CHECK (amount <> 0 AND amount < 'Infinity'::numeric
        AND amount > '-Infinity'::numeric AND (kind = 'ADJUSTMENT' OR amount > 0)),
    description text NOT NULL CHECK (length(description) <= 500),
    merchant text NOT NULL CHECK (length(merchant) <= 150),
    mcc text NOT NULL CHECK (mcc = '' OR (mcc ~ '^[0-9]{4}$' AND mcc <> '0000')),
    source text NOT NULL DEFAULT 'MANUAL',
    revision bigint NOT NULL CHECK (revision > 0),
    ledger_transaction_id uuid NOT NULL UNIQUE,
    deleted_at timestamptz,
    UNIQUE (owner_id, id),
    FOREIGN KEY (owner_id, account_id) REFERENCES financial_accounts(owner_id, id),
    FOREIGN KEY (owner_id, target_account_id) REFERENCES financial_accounts(owner_id, id),
    FOREIGN KEY (owner_id, purchase_id) REFERENCES financial_operations(owner_id, id),
    FOREIGN KEY (owner_id, ledger_transaction_id) REFERENCES ledger_transactions(owner_id, id),
    CHECK ((kind='TRANSFER') = (target_account_id IS NOT NULL)),
    CHECK ((kind='REFUND') = (purchase_id IS NOT NULL)),
    CHECK (target_account_id <> account_id AND purchase_id <> id)
);
CREATE INDEX financial_operation_page ON financial_operations(owner_id, business_date DESC, id DESC) WHERE deleted_at IS NULL;
CREATE INDEX financial_operation_purchase ON financial_operations(owner_id, purchase_id) WHERE purchase_id IS NOT NULL;
CREATE INDEX financial_operation_account ON financial_operations(owner_id, account_id, business_date DESC, id DESC);
CREATE INDEX financial_operation_target ON financial_operations(owner_id, target_account_id, business_date DESC, id DESC)
    WHERE target_account_id IS NOT NULL;

CREATE TABLE operation_revisions (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    operation_id uuid NOT NULL,
    revision bigint NOT NULL CHECK (revision > 0),
    command_id uuid NOT NULL UNIQUE,
    actor_id uuid NOT NULL CHECK (actor_id=owner_id),
    action text NOT NULL CHECK (action IN ('CREATED','UPDATED','DELETED','REFUNDED','RECONCILED')),
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    after_json jsonb NOT NULL,
    ledger_transaction_id uuid NOT NULL,
    PRIMARY KEY (owner_id, operation_id, revision),
    FOREIGN KEY (owner_id, operation_id) REFERENCES financial_operations(owner_id,id),
    FOREIGN KEY (owner_id, ledger_transaction_id) REFERENCES ledger_transactions(owner_id,id),
    FOREIGN KEY (owner_id, command_id) REFERENCES daily_commands(owner_id,id) DEFERRABLE INITIALLY DEFERRED
);
ALTER TABLE financial_operations ADD CONSTRAINT current_operation_revision
    FOREIGN KEY (owner_id, id, revision) REFERENCES operation_revisions(owner_id,operation_id,revision)
    DEFERRABLE INITIALLY DEFERRED;

CREATE TABLE operation_allocations (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    operation_id uuid NOT NULL,
    revision bigint NOT NULL,
    id uuid NOT NULL,
    user_category_id uuid,
    system_code text NOT NULL REFERENCES system_categories(code),
    label text NOT NULL,
    default_necessity boolean NOT NULL,
    necessity boolean NOT NULL,
    amount numeric(18,2) NOT NULL CHECK (amount>0 AND amount<'Infinity'::numeric),
    purchase_id uuid,
    purchase_revision bigint,
    original_allocation_id uuid,
    PRIMARY KEY(owner_id,operation_id,revision,id),
    FOREIGN KEY (owner_id,operation_id,revision) REFERENCES operation_revisions(owner_id,operation_id,revision),
    FOREIGN KEY (owner_id,user_category_id) REFERENCES user_categories(owner_id,id),
    CHECK ((purchase_id IS NULL) = (original_allocation_id IS NULL)
       AND (purchase_id IS NULL) = (purchase_revision IS NULL)),
    FOREIGN KEY (owner_id,purchase_id,purchase_revision,original_allocation_id)
        REFERENCES operation_allocations(owner_id,operation_id,revision,id)
);
CREATE INDEX allocation_category_idx ON operation_allocations(owner_id,system_code,operation_id,revision);
CREATE INDEX allocation_user_category_idx ON operation_allocations(owner_id,user_category_id,operation_id,revision)
    WHERE user_category_id IS NOT NULL;

CREATE TABLE daily_outbox (
    command_id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    operation_id uuid NOT NULL,
    revision bigint NOT NULL,
    event_type text NOT NULL,
    affected_from date NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    FOREIGN KEY (owner_id,command_id) REFERENCES daily_commands(owner_id,id) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY (owner_id,operation_id,revision) REFERENCES operation_revisions(owner_id,operation_id,revision)
);
CREATE TRIGGER operation_revision_guard BEFORE UPDATE OR DELETE ON operation_revisions
    FOR EACH ROW EXECUTE FUNCTION ledger_command_guard();
CREATE TRIGGER operation_allocation_guard BEFORE UPDATE OR DELETE ON operation_allocations
    FOR EACH ROW EXECUTE FUNCTION ledger_command_guard();
CREATE TRIGGER financial_operation_guard BEFORE DELETE ON financial_operations
    FOR EACH ROW EXECUTE FUNCTION ledger_command_guard();
CREATE TRIGGER operation_revision_truncate BEFORE TRUNCATE ON operation_revisions
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_command_guard();
CREATE TRIGGER allocation_truncate BEFORE TRUNCATE ON operation_allocations
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_command_guard();

-- +goose StatementBegin
CREATE FUNCTION validate_daily_operation() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    asset_id uuid;
    offset_id uuid;
    asset_side text;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM users WHERE id=NEW.owner_id) THEN
        RETURN NULL;
    END IF;
    IF TG_OP='UPDATE' AND (OLD.deleted_at IS NOT NULL OR NEW.revision<>OLD.revision+1
        OR NEW.kind<>OLD.kind OR NEW.owner_id<>OLD.owner_id OR NEW.id<>OLD.id
        OR NEW.purchase_id IS DISTINCT FROM OLD.purchase_id OR NEW.source<>OLD.source) THEN
        RAISE EXCEPTION 'Invalid operation revision' USING ERRCODE='23514';
    END IF;
    IF NOT EXISTS (
        SELECT 1 FROM ledger_transactions t WHERE t.owner_id=NEW.owner_id AND t.id=NEW.ledger_transaction_id
          AND t.business_date=NEW.business_date AND t.source_id=NEW.id
          AND t.source_kind=CASE WHEN NEW.kind='ADJUSTMENT' THEN 'adjustment' ELSE 'operation' END
          AND t.reverses_transaction_id IS NULL
          AND (NEW.deleted_at IS NOT NULL) = EXISTS (
              SELECT 1 FROM ledger_transactions r WHERE r.owner_id=t.owner_id AND r.reverses_transaction_id=t.id
          )
    ) THEN
        RAISE EXCEPTION 'Invalid operation posting' USING ERRCODE='23514';
    END IF;
    SELECT ledger_account_id INTO asset_id FROM financial_accounts
        WHERE owner_id=NEW.owner_id AND id=NEW.account_id;
    IF NEW.kind='TRANSFER' THEN
        SELECT ledger_account_id INTO offset_id FROM financial_accounts
            WHERE owner_id=NEW.owner_id AND id=NEW.target_account_id;
    ELSE
        SELECT id INTO offset_id FROM ledger_accounts
        WHERE owner_id=NEW.owner_id AND technical AND (
            (NEW.kind='INCOME' AND code='income:daily' AND account_type='INCOME')
            OR (NEW.kind IN ('EXPENSE','REFUND') AND code='expense:daily' AND account_type='EXPENSE')
            OR (NEW.kind='ADJUSTMENT' AND code='equity:adjustment' AND account_type='EQUITY')
        );
    END IF;
    asset_side := CASE WHEN NEW.kind IN ('TRANSFER','EXPENSE') OR NEW.amount < 0 THEN 'CREDIT' ELSE 'DEBIT' END;
    IF NOT EXISTS (
        SELECT 1 FROM ledger_entries e
        WHERE e.owner_id=NEW.owner_id AND e.ledger_transaction_id=NEW.ledger_transaction_id
        HAVING count(*)=2
            AND count(*) FILTER (WHERE e.ledger_account_id=asset_id AND e.side=asset_side AND e.amount=abs(NEW.amount))=1
            AND count(*) FILTER (WHERE e.ledger_account_id=offset_id AND e.side<>asset_side AND e.amount=abs(NEW.amount))=1
    ) THEN
        RAISE EXCEPTION 'Operation does not match ledger entries' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE CONSTRAINT TRIGGER daily_operation_check AFTER INSERT OR UPDATE ON financial_operations
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION validate_daily_operation();

-- +goose StatementBegin
CREATE FUNCTION validate_daily_parts() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    op financial_operations%ROWTYPE;
    parts integer;
    total numeric;
    invalid_part boolean;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM users WHERE id=NEW.owner_id) THEN
        RETURN NULL;
    END IF;
    IF TG_TABLE_NAME='operation_allocations' THEN
        SELECT * INTO op FROM financial_operations
        WHERE owner_id=NEW.owner_id AND id=NEW.operation_id AND revision=NEW.revision;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Cannot append to a past revision' USING ERRCODE='23514';
        END IF;
    ELSE
        op := NEW;
    END IF;
    SELECT count(*), coalesce(sum(a.amount),0),
           bool_or(c.kind <> CASE WHEN op.kind='INCOME' THEN 'INCOME' ELSE 'EXPENSE' END
                OR a.purchase_id IS DISTINCT FROM op.purchase_id)
      INTO parts,total,invalid_part
      FROM operation_allocations a JOIN system_categories c ON c.code=a.system_code
     WHERE a.owner_id=op.owner_id AND a.operation_id=op.id AND a.revision=op.revision;
    IF (op.kind IN ('INCOME','EXPENSE','REFUND') AND total<>op.amount)
        OR (op.kind='INCOME' AND parts<>1) OR (op.kind IN ('TRANSFER','ADJUSTMENT') AND parts<>0)
        OR invalid_part THEN
        RAISE EXCEPTION 'Invalid allocation total or category' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE CONSTRAINT TRIGGER daily_operation_parts AFTER INSERT OR UPDATE ON financial_operations
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION validate_daily_parts();
CREATE CONSTRAINT TRIGGER daily_allocation_check AFTER INSERT ON operation_allocations
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION validate_daily_parts();

-- +goose Down
LOCK TABLE daily_commands, financial_operations, operation_revisions, operation_allocations, daily_outbox IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM daily_commands) OR EXISTS (SELECT 1 FROM financial_operations) THEN
        RAISE EXCEPTION 'Cannot remove daily finance history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE daily_outbox, operation_allocations, operation_revisions, financial_operations, daily_commands;
DROP FUNCTION validate_daily_parts();
DROP FUNCTION validate_daily_operation();
