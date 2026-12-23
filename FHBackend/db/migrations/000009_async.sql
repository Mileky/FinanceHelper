-- +goose Up
CREATE TABLE outbox_events (
    event_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    event_type text NOT NULL CHECK (event_type <> ''),
    event_version integer NOT NULL DEFAULT 1 CHECK (event_version > 0),
    aggregate_id uuid NOT NULL,
    owner_id uuid REFERENCES users(id) ON DELETE CASCADE,
    correlation_id uuid NOT NULL,
    occurred_at timestamptz NOT NULL DEFAULT clock_timestamp() CHECK (isfinite(occurred_at)),
    payload jsonb NOT NULL CHECK (jsonb_typeof(payload) = 'object'),
    published_at timestamptz,
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    available_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    lease_token uuid,
    locked_until timestamptz,
    failed_at timestamptz,
    last_error text CHECK (length(last_error) <= 128),
    CHECK ((owner_id IS NULL) = (event_type = 'scheduler.tick')),
    CHECK ((lease_token IS NULL) = (locked_until IS NULL)),
    CHECK (num_nonnulls(lease_token, failed_at, published_at) <= 1)
);
CREATE INDEX outbox_events_pending ON outbox_events(available_at, occurred_at, event_id)
    WHERE published_at IS NULL AND failed_at IS NULL;
CREATE INDEX outbox_events_owner ON outbox_events(owner_id, aggregate_id);
CREATE UNIQUE INDEX outbox_ledger_command ON outbox_events(aggregate_id)
    WHERE event_type = 'finance.ledger.committed';
CREATE UNIQUE INDEX outbox_operation_revision ON outbox_events(aggregate_id, (payload->>'revision'))
    WHERE event_type LIKE 'finance.operation.%';

CREATE TABLE processed_inbox_events (
    consumer text NOT NULL,
    event_id uuid NOT NULL REFERENCES outbox_events(event_id) ON DELETE CASCADE,
    owner_id uuid REFERENCES users(id) ON DELETE CASCADE,
    processed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (consumer, event_id)
);
CREATE INDEX processed_inbox_owner ON processed_inbox_events(owner_id);

CREATE TABLE analytics_operations (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    operation_id uuid NOT NULL,
    revision bigint NOT NULL,
    business_date date NOT NULL,
    kind text NOT NULL,
    amount numeric(18,2) NOT NULL,
    active boolean NOT NULL,
    event_id uuid NOT NULL UNIQUE REFERENCES outbox_events(event_id) ON DELETE CASCADE,
    PRIMARY KEY (owner_id, operation_id),
    FOREIGN KEY (owner_id, operation_id, revision)
        REFERENCES operation_revisions(owner_id, operation_id, revision) ON DELETE CASCADE
);
CREATE INDEX analytics_operations_by_date ON analytics_operations(owner_id, business_date) WHERE active;

CREATE TABLE analytics_ledger_facts (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    command_id uuid PRIMARY KEY REFERENCES ledger_audit(command_id) ON DELETE CASCADE,
    command_kind text NOT NULL,
    posted_at timestamptz NOT NULL,
    event_id uuid NOT NULL UNIQUE REFERENCES outbox_events(event_id) ON DELETE CASCADE
);
CREATE INDEX analytics_ledger_owner ON analytics_ledger_facts(owner_id, posted_at);

CREATE TABLE scheduler_occurrences (
    job text NOT NULL,
    slot timestamptz NOT NULL,
    event_id uuid NOT NULL UNIQUE REFERENCES outbox_events(event_id) ON DELETE CASCADE,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (job, slot)
);

LOCK TABLE ledger_outbox, daily_commands IN SHARE ROW EXCLUSIVE MODE;
CREATE VIEW async_ledger_source AS
SELECT a.command_id AS aggregate_id, o.owner_id, a.correlation_id, o.created_at AS occurred_at
FROM ledger_outbox o JOIN ledger_audit a ON a.command_id=o.command_id AND a.owner_id=o.owner_id;

CREATE VIEW async_operation_source AS
SELECT o.command_id,
       CASE r.action
           WHEN 'CREATED' THEN 'finance.operation.posted'
           WHEN 'UPDATED' THEN 'finance.operation.corrected'
           WHEN 'DELETED' THEN 'finance.operation.deleted'
           WHEN 'REFUNDED' THEN 'finance.operation.refunded'
           WHEN 'RECONCILED' THEN 'finance.operation.reconciled'
       END AS event_type,
       o.operation_id AS aggregate_id, o.owner_id, c.correlation_id, o.created_at AS occurred_at,
       jsonb_build_object('operation_id', o.operation_id, 'business_date', r.after_json->>'business_date',
                          'affected_from', o.affected_from, 'revision', o.revision) AS payload
FROM daily_outbox o JOIN daily_commands c ON c.id=o.command_id AND c.owner_id=o.owner_id
JOIN operation_revisions r ON r.owner_id=o.owner_id AND r.operation_id=o.operation_id
    AND r.revision=o.revision AND r.command_id=o.command_id;

-- +goose StatementBegin
CREATE FUNCTION capture_ledger_event() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO outbox_events(event_type, aggregate_id, owner_id, correlation_id, occurred_at, payload)
    SELECT 'finance.ledger.committed', aggregate_id, owner_id, correlation_id, occurred_at, '{}'::jsonb
    FROM async_ledger_source WHERE aggregate_id=NEW.command_id;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Missing ledger receipt for outbox event' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER capture_ledger_event AFTER INSERT ON ledger_outbox
    FOR EACH ROW EXECUTE FUNCTION capture_ledger_event();

-- +goose StatementBegin
CREATE FUNCTION capture_operation_event() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO outbox_events(event_type, aggregate_id, owner_id, correlation_id, occurred_at, payload)
    SELECT event_type, aggregate_id, owner_id, correlation_id, occurred_at, payload
    FROM async_operation_source WHERE command_id=NEW.id;
    IF NOT FOUND AND EXISTS (SELECT 1 FROM operation_revisions WHERE command_id=NEW.id) THEN
        RAISE EXCEPTION 'Missing daily invalidation for operation' USING ERRCODE='23514';
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER capture_operation_event AFTER INSERT ON daily_commands
    FOR EACH ROW EXECUTE FUNCTION capture_operation_event();

INSERT INTO outbox_events(event_type, aggregate_id, owner_id, correlation_id, occurred_at, payload)
SELECT 'finance.ledger.committed', aggregate_id, owner_id, correlation_id, occurred_at, '{}'::jsonb
FROM async_ledger_source;
INSERT INTO outbox_events(event_type, aggregate_id, owner_id, correlation_id, occurred_at, payload)
SELECT event_type, aggregate_id, owner_id, correlation_id, occurred_at, payload FROM async_operation_source;

-- +goose Down
LOCK TABLE ledger_outbox, daily_commands, outbox_events, processed_inbox_events,
    analytics_operations, analytics_ledger_facts, scheduler_occurrences IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM outbox_events) THEN
        RAISE EXCEPTION 'Cannot remove async delivery history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TRIGGER capture_operation_event ON daily_commands;
DROP TRIGGER capture_ledger_event ON ledger_outbox;
DROP FUNCTION capture_operation_event();
DROP FUNCTION capture_ledger_event();
DROP VIEW async_operation_source, async_ledger_source;
DROP TABLE scheduler_occurrences, analytics_ledger_facts, analytics_operations, processed_inbox_events, outbox_events;
