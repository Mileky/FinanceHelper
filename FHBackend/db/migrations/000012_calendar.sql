-- +goose Up
CREATE TABLE recurrence_rules (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    id uuid NOT NULL DEFAULT gen_random_uuid(),
    version bigint NOT NULL CHECK (version > 0),
    effective_from date NOT NULL CHECK (isfinite(effective_from)),
    status text NOT NULL CHECK (status IN ('ACTIVE','PAUSED','CANCELLED')),
    name text NOT NULL CHECK (btrim(name) <> '' AND char_length(name) <= 120),
    direction text NOT NULL CHECK (direction IN ('EXPENSE','INCOME')),
    frequency text NOT NULL CHECK (frequency IN ('DAY','WEEK','MONTH','YEAR')),
    interval_count integer NOT NULL CHECK (interval_count >= 1),
    start_date date NOT NULL CHECK (isfinite(start_date)),
    end_date date CHECK (isfinite(end_date) AND end_date >= start_date),
    timezone text NOT NULL,
    amount_mode text NOT NULL CHECK (amount_mode IN ('FIXED','ESTIMATED')),
    amount numeric(18,2) NOT NULL CHECK (amount > 0 AND amount < 'Infinity'::numeric),
    account_id uuid NOT NULL,
    system_code text,
    user_category_id uuid,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (owner_id, id, version),
    CHECK (char_length(timezone) <= 128 AND timezone ~ '^(UTC|[A-Z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)+)$'
           AND isfinite(timezone(timezone, created_at))),
    CHECK (num_nonnulls(system_code, user_category_id)=1),
    FOREIGN KEY (owner_id, account_id) REFERENCES financial_accounts(owner_id, id),
    FOREIGN KEY (system_code, direction) REFERENCES system_categories(code, kind),
    FOREIGN KEY (owner_id, user_category_id) REFERENCES user_categories(owner_id, id)
);
CREATE TRIGGER recurrence_rules_immutable BEFORE UPDATE OR DELETE ON recurrence_rules
    FOR EACH ROW EXECUTE FUNCTION ledger_command_guard();

CREATE TABLE scheduled_occurrences (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    recurrence_rule_id uuid,
    rule_version bigint,
    kind text NOT NULL CHECK (kind IN ('RECURRING','DEBT','GOAL','SAVINGS','FORECAST')),
    direction text NOT NULL CHECK (direction IN ('EXPENSE','INCOME')),
    name text NOT NULL CHECK (btrim(name) <> '' AND char_length(name) <= 120),
    timezone text NOT NULL,
    due_date date NOT NULL CHECK (isfinite(due_date)),
    amount_mode text NOT NULL CHECK (amount_mode IN ('FIXED','ESTIMATED')),
    planned_amount numeric(18,2) NOT NULL CHECK (planned_amount > 0 AND planned_amount < 'Infinity'::numeric),
    paid_amount numeric(18,2) NOT NULL DEFAULT 0 CHECK (paid_amount BETWEEN 0 AND planned_amount),
    account_id uuid,
    system_code text,
    user_category_id uuid,
    debt_id uuid,
    debt_installment_id uuid,
    goal_id uuid,
    savings_id uuid,
    status_override text CHECK (status_override IS NULL OR (status_override IN ('SKIPPED','CANCELLED') AND paid_amount=0)),
    revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    superseded_at timestamptz CHECK (superseded_at IS NULL OR (paid_amount=0 AND status_override IS NULL)),
    UNIQUE (owner_id, id),
    UNIQUE (owner_id, recurrence_rule_id, rule_version, due_date),
    FOREIGN KEY (owner_id, recurrence_rule_id, rule_version) REFERENCES recurrence_rules(owner_id, id, version),
    FOREIGN KEY (owner_id, account_id) REFERENCES financial_accounts(owner_id, id),
    FOREIGN KEY (system_code, direction) REFERENCES system_categories(code, kind),
    FOREIGN KEY (owner_id, user_category_id) REFERENCES user_categories(owner_id, id),
    CHECK (char_length(timezone) <= 128 AND timezone ~ '^(UTC|[A-Z][A-Za-z0-9_+-]*(/[A-Za-z0-9_+-]+)+)$'
           AND isfinite(timezone(timezone, created_at))),
    CHECK (num_nonnulls(system_code, user_category_id) <= 1),
    CHECK ((kind='RECURRING') = (recurrence_rule_id IS NOT NULL)
        AND (kind='RECURRING') = (rule_version IS NOT NULL)
        AND (kind<>'RECURRING' OR (account_id IS NOT NULL AND num_nonnulls(system_code, user_category_id)=1))
        AND (kind='DEBT') = (debt_id IS NOT NULL)
        AND (kind='DEBT') = (debt_installment_id IS NOT NULL)
        AND (kind='GOAL') = (goal_id IS NOT NULL)
        AND (kind='SAVINGS') = (savings_id IS NOT NULL))
);
CREATE UNIQUE INDEX calendar_current_rule_date ON scheduled_occurrences(owner_id, recurrence_rule_id, due_date)
    WHERE superseded_at IS NULL AND recurrence_rule_id IS NOT NULL;
CREATE UNIQUE INDEX calendar_installment ON scheduled_occurrences(owner_id, debt_installment_id)
    WHERE debt_installment_id IS NOT NULL;
CREATE UNIQUE INDEX calendar_goal_date ON scheduled_occurrences(owner_id, goal_id, due_date)
    WHERE goal_id IS NOT NULL;
CREATE UNIQUE INDEX calendar_savings_date ON scheduled_occurrences(owner_id, savings_id, due_date)
    WHERE savings_id IS NOT NULL;
CREATE INDEX calendar_page ON scheduled_occurrences(owner_id, due_date, id) WHERE superseded_at IS NULL;
CREATE INDEX calendar_unpaid ON scheduled_occurrences(due_date, id)
    WHERE superseded_at IS NULL AND status_override IS NULL AND paid_amount < planned_amount;
CREATE UNIQUE INDEX calendar_due_event ON outbox_events(aggregate_id) WHERE event_type='calendar.occurrence.due';

CREATE TABLE occurrence_matches (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    occurrence_id uuid NOT NULL,
    operation_id uuid NOT NULL,
    operation_revision bigint NOT NULL,
    amount numeric(18,2) NOT NULL CHECK (amount > 0 AND amount < 'Infinity'::numeric),
    linked_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    released_at timestamptz,
    FOREIGN KEY (owner_id, occurrence_id) REFERENCES scheduled_occurrences(owner_id, id),
    FOREIGN KEY (owner_id, operation_id, operation_revision)
        REFERENCES operation_revisions(owner_id, operation_id, revision) DEFERRABLE INITIALLY DEFERRED
);
CREATE UNIQUE INDEX calendar_active_match ON occurrence_matches(owner_id, operation_id) WHERE released_at IS NULL;
CREATE INDEX calendar_occurrence_matches ON occurrence_matches(owner_id, occurrence_id, linked_at);
CREATE TRIGGER occurrence_delete_guard BEFORE DELETE ON scheduled_occurrences
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER match_delete_guard BEFORE DELETE ON occurrence_matches
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER calendar_rule_truncate BEFORE TRUNCATE ON recurrence_rules
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER calendar_occurrence_truncate BEFORE TRUNCATE ON scheduled_occurrences
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER calendar_match_truncate BEFORE TRUNCATE ON occurrence_matches
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

-- +goose StatementBegin
CREATE FUNCTION calendar_occurrence_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP='INSERT' THEN
        IF NEW.kind='RECURRING' AND NEW.paid_amount<>0 THEN
            RAISE EXCEPTION 'Cannot create a paid plan' USING ERRCODE='23514';
        END IF;
    ELSIF NEW.id<>OLD.id OR NEW.owner_id<>OLD.owner_id OR NEW.kind<>OLD.kind THEN
        RAISE EXCEPTION 'Cannot replace occurrence identity' USING ERRCODE='23514';
    ELSIF OLD.kind='RECURRING' AND (
        OLD.superseded_at IS NOT NULL OR OLD.status_override IS NOT NULL
        OR (NEW.recurrence_rule_id,NEW.rule_version,NEW.direction,NEW.due_date,NEW.amount_mode,
            NEW.name,NEW.timezone,NEW.account_id,NEW.system_code,NEW.user_category_id)
            IS DISTINCT FROM
           (OLD.recurrence_rule_id,OLD.rule_version,OLD.direction,OLD.due_date,OLD.amount_mode,
            OLD.name,OLD.timezone,OLD.account_id,OLD.system_code,OLD.user_category_id)
        OR (NEW.planned_amount<>OLD.planned_amount AND OLD.amount_mode<>'ESTIMATED')
        OR (NEW.paid_amount<>OLD.paid_amount AND pg_trigger_depth()=1)
    ) THEN
        RAISE EXCEPTION 'Invalid calendar projection change' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER calendar_occurrence_guard BEFORE INSERT OR UPDATE ON scheduled_occurrences
    FOR EACH ROW EXECUTE FUNCTION calendar_occurrence_guard();

-- +goose StatementBegin
CREATE FUNCTION calendar_match_snapshot() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    op financial_operations%ROWTYPE;
BEGIN
    IF TG_OP='UPDATE' THEN
        IF OLD.released_at IS NOT NULL OR NEW.owner_id<>OLD.owner_id OR NEW.id<>OLD.id
            OR NEW.occurrence_id<>OLD.occurrence_id OR NEW.operation_id<>OLD.operation_id
            OR NEW.linked_at<>OLD.linked_at THEN
            RAISE EXCEPTION 'Cannot change a historical calendar match' USING ERRCODE='23514';
        END IF;
    ELSIF NEW.released_at IS NOT NULL THEN
        RAISE EXCEPTION 'A match must start active' USING ERRCODE='23514';
    END IF;

    IF NEW.released_at IS NULL THEN
        SELECT * INTO op FROM financial_operations
            WHERE owner_id=NEW.owner_id AND id=NEW.operation_id AND deleted_at IS NULL
              AND kind IN ('INCOME','EXPENSE') FOR UPDATE;
        IF NOT FOUND OR NOT EXISTS (
            SELECT 1 FROM scheduled_occurrences WHERE owner_id=NEW.owner_id
              AND id=NEW.occurrence_id AND direction=op.kind AND kind='RECURRING'
        ) THEN
            RAISE EXCEPTION 'Actual payment is unavailable' USING ERRCODE='23514';
        END IF;
        NEW.amount := op.amount;
        NEW.operation_revision := op.revision;
    ELSE
        NEW.amount := OLD.amount;
        NEW.operation_revision := OLD.operation_revision;
    END IF;

    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER calendar_match_snapshot BEFORE INSERT OR UPDATE ON occurrence_matches
    FOR EACH ROW EXECUTE FUNCTION calendar_match_snapshot();

-- +goose StatementBegin
CREATE FUNCTION calendar_match_changed() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    delta numeric := 0;
BEGIN
    IF TG_OP='UPDATE' THEN
        delta := -OLD.amount;
    END IF;
    IF NEW.released_at IS NULL THEN
        delta := delta + NEW.amount;
    END IF;
    UPDATE scheduled_occurrences SET paid_amount=paid_amount+delta, revision=revision+1
        WHERE owner_id=NEW.owner_id AND id=NEW.occurrence_id
          AND superseded_at IS NULL AND status_override IS NULL
          AND paid_amount+delta BETWEEN 0 AND planned_amount;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Incompatible or excessive calendar payment'
            USING ERRCODE='23514', CONSTRAINT='calendar_match_amount';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER calendar_match_changed AFTER INSERT OR UPDATE ON occurrence_matches
    FOR EACH ROW EXECUTE FUNCTION calendar_match_changed();

-- +goose StatementBegin
CREATE FUNCTION calendar_operation_changed() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    UPDATE occurrence_matches
       SET released_at=NEW.deleted_at
     WHERE owner_id=NEW.owner_id AND operation_id=NEW.id AND released_at IS NULL;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER calendar_operation_changed AFTER UPDATE ON financial_operations
    FOR EACH ROW EXECUTE FUNCTION calendar_operation_changed();

-- +goose Down
LOCK TABLE financial_operations, recurrence_rules, scheduled_occurrences, occurrence_matches,
    outbox_events IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM recurrence_rules) OR EXISTS (SELECT 1 FROM scheduled_occurrences)
        OR EXISTS (SELECT 1 FROM outbox_events WHERE event_type IN ('calendar.occurrence.due','calendar.occurrence.matched')) THEN
        RAISE EXCEPTION 'Cannot remove calendar history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TRIGGER calendar_operation_changed ON financial_operations;
DROP FUNCTION calendar_operation_changed();
DROP INDEX calendar_due_event;
DROP TABLE occurrence_matches, scheduled_occurrences, recurrence_rules;
DROP FUNCTION calendar_occurrence_guard();
DROP FUNCTION calendar_match_snapshot();
DROP FUNCTION calendar_match_changed();
