-- +goose Up
CREATE TABLE monthly_budgets (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    year_month date NOT NULL CHECK (isfinite(year_month) AND extract(day FROM year_month)=1),
    UNIQUE (owner_id, year_month),
    UNIQUE (owner_id, id)
);

CREATE TABLE budget_versions (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    budget_id uuid NOT NULL,
    revision bigint NOT NULL CHECK (revision > 0),
    status text NOT NULL CHECK (status IN ('DRAFT','APPROVED')),
    total_limit numeric(18,2) NOT NULL CHECK (total_limit >= 0 AND total_limit < 'Infinity'::numeric),
    created_at timestamptz NOT NULL CHECK (isfinite(created_at)),
    creator_xid xid8 NOT NULL,
    PRIMARY KEY (owner_id, budget_id, revision),
    FOREIGN KEY (owner_id, budget_id) REFERENCES monthly_budgets(owner_id,id)
);
CREATE INDEX budget_latest_approved ON budget_versions(owner_id,budget_id,revision DESC) WHERE status='APPROVED';

CREATE TABLE category_budget_limits (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    budget_id uuid NOT NULL,
    revision bigint NOT NULL,
    position integer NOT NULL CHECK (position > 0),
    system_code text NOT NULL REFERENCES system_categories(code),
    user_category_id uuid,
    label text NOT NULL CHECK (btrim(label)<>''),
    default_necessity boolean NOT NULL,
    limit_amount numeric(18,2) NOT NULL CHECK (limit_amount >= 0 AND limit_amount < 'Infinity'::numeric),
    PRIMARY KEY (owner_id,budget_id,revision,position),
    FOREIGN KEY (owner_id,budget_id,revision) REFERENCES budget_versions(owner_id,budget_id,revision),
    FOREIGN KEY (owner_id,user_category_id) REFERENCES user_categories(owner_id,id)
);
CREATE UNIQUE INDEX budget_system_scope ON category_budget_limits(owner_id,budget_id,revision,system_code)
    WHERE user_category_id IS NULL;
CREATE UNIQUE INDEX budget_user_scope ON category_budget_limits(owner_id,budget_id,revision,user_category_id)
    WHERE user_category_id IS NOT NULL;

-- +goose StatementBegin
CREATE FUNCTION check_budget_version() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    previous budget_versions%ROWTYPE;
BEGIN
    SELECT * INTO previous FROM budget_versions
        WHERE owner_id=NEW.owner_id AND budget_id=NEW.budget_id ORDER BY revision DESC LIMIT 1;
    IF NEW.revision<>coalesce(previous.revision,0)+1 OR
        (NEW.status='APPROVED' AND (previous.status IS DISTINCT FROM 'DRAFT' OR previous.total_limit<>NEW.total_limit)) THEN
        RAISE EXCEPTION 'Stale budget version or invalid approval'
            USING ERRCODE='23514', CONSTRAINT='budget_version_sequence';
    END IF;
    IF NEW.status='APPROVED' AND EXISTS (
        SELECT 1 FROM category_budget_limits l JOIN user_categories c
            ON c.owner_id=l.owner_id AND c.id=l.user_category_id
        WHERE l.owner_id=NEW.owner_id AND l.budget_id=NEW.budget_id AND l.revision=previous.revision
            AND (c.archived_at IS NOT NULL OR c.system_category_code<>l.system_code)
    ) THEN
        RAISE EXCEPTION 'Stale budget category'
            USING ERRCODE='23514', CONSTRAINT='budget_version_sequence';
    END IF;
    NEW.creator_xid := pg_current_xact_id();
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER check_budget_version BEFORE INSERT ON budget_versions
    FOR EACH ROW EXECUTE FUNCTION check_budget_version();

-- +goose StatementBegin
CREATE FUNCTION check_budget_limit() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM budget_versions v WHERE v.owner_id=NEW.owner_id AND v.budget_id=NEW.budget_id
            AND v.revision=NEW.revision AND v.creator_xid=pg_current_xact_id() AND v.status='DRAFT'
            AND NOT EXISTS (SELECT 1 FROM budget_versions n WHERE n.owner_id=v.owner_id
                AND n.budget_id=v.budget_id AND n.revision>v.revision)
    ) THEN
        RAISE EXCEPTION 'Cannot append limits to a closed budget snapshot' USING ERRCODE='23514';
    END IF;
    IF NEW.user_category_id IS NULL THEN
        PERFORM 1 FROM system_categories
            WHERE code=NEW.system_code AND kind='EXPENSE' AND name=NEW.label
              AND default_necessity=NEW.default_necessity;
    ELSE
        PERFORM 1 FROM user_categories
            WHERE owner_id=NEW.owner_id AND id=NEW.user_category_id AND kind='EXPENSE' AND archived_at IS NULL
              AND system_category_code=NEW.system_code AND name=NEW.label
              AND default_necessity=NEW.default_necessity FOR SHARE;
    END IF;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Invalid or archived budget category' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER check_budget_limit BEFORE INSERT ON category_budget_limits
    FOR EACH ROW EXECUTE FUNCTION check_budget_limit();

CREATE TRIGGER monthly_budgets_immutable BEFORE UPDATE OR DELETE ON monthly_budgets
    FOR EACH ROW EXECUTE FUNCTION ledger_command_guard();
CREATE TRIGGER budget_versions_immutable BEFORE UPDATE OR DELETE ON budget_versions
    FOR EACH ROW EXECUTE FUNCTION ledger_command_guard();
CREATE TRIGGER category_budget_limits_immutable BEFORE UPDATE OR DELETE ON category_budget_limits
    FOR EACH ROW EXECUTE FUNCTION ledger_command_guard();
CREATE TRIGGER monthly_budgets_no_truncate BEFORE TRUNCATE ON monthly_budgets
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER budget_versions_no_truncate BEFORE TRUNCATE ON budget_versions
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER category_budget_limits_no_truncate BEFORE TRUNCATE ON category_budget_limits
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

CREATE VIEW budget_version_details AS
SELECT b.owner_id,b.year_month,v.revision,v.status,v.total_limit,v.created_at,
       coalesce((
           SELECT jsonb_agg(jsonb_build_object(
               'category',jsonb_strip_nulls(jsonb_build_object('system_code',l.system_code,
                   'user_category_id',l.user_category_id,'label',l.label,'default_necessity',l.default_necessity)),
               'amount',l.limit_amount::text
           ) ORDER BY l.position)
           FROM category_budget_limits l WHERE l.owner_id=v.owner_id AND l.budget_id=v.budget_id
               AND l.revision=CASE WHEN v.status='APPROVED' THEN v.revision-1 ELSE v.revision END
       ),'[]'::jsonb)::jsonb AS limits
FROM monthly_budgets b JOIN budget_versions v ON v.owner_id=b.owner_id AND v.budget_id=b.id;

CREATE VIEW budget_consumption AS
SELECT o.owner_id,o.business_date,a.system_code,a.user_category_id,
       (CASE o.kind WHEN 'REFUND' THEN -a.amount ELSE a.amount END)::numeric AS net_amount
FROM financial_operations o JOIN operation_allocations a
    ON a.owner_id=o.owner_id AND a.operation_id=o.id AND a.revision=o.revision
WHERE o.deleted_at IS NULL AND o.kind IN ('EXPENSE','REFUND');

CREATE TABLE budget_thresholds (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    budget_id uuid NOT NULL,
    revision bigint NOT NULL,
    levels jsonb NOT NULL CHECK (jsonb_typeof(levels)='object'),
    checked_at timestamptz NOT NULL CHECK (isfinite(checked_at)),
    PRIMARY KEY(owner_id,budget_id),
    FOREIGN KEY (owner_id,budget_id,revision) REFERENCES budget_versions(owner_id,budget_id,revision)
);

-- +goose StatementBegin
CREATE FUNCTION budget_threshold_changed() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.revision IS DISTINCT FROM (
        SELECT max(v.revision) FROM budget_versions v WHERE v.owner_id=NEW.owner_id
            AND v.budget_id=NEW.budget_id AND v.status='APPROVED'
    ) THEN
        RAISE EXCEPTION 'Threshold requires the current approved budget' USING ERRCODE='23514';
    END IF;
    IF (TG_OP='INSERT' AND NEW.levels<>'{}'::jsonb)
        OR (TG_OP='UPDATE' AND NEW.levels IS DISTINCT FROM OLD.levels) THEN
        INSERT INTO outbox_events(event_type,aggregate_id,owner_id,correlation_id,payload)
        VALUES ('budget.threshold.changed',NEW.budget_id,NEW.owner_id,gen_random_uuid(),
                jsonb_build_object('revision',NEW.revision));
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER budget_threshold_changed AFTER INSERT OR UPDATE ON budget_thresholds
    FOR EACH ROW EXECUTE FUNCTION budget_threshold_changed();

-- +goose Down
LOCK TABLE monthly_budgets, budget_versions, category_budget_limits, budget_thresholds, outbox_events
    IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM monthly_budgets)
        OR EXISTS (SELECT 1 FROM outbox_events WHERE event_type='budget.threshold.changed') THEN
        RAISE EXCEPTION 'Cannot remove monthly budget history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP VIEW budget_consumption, budget_version_details;
DROP TABLE budget_thresholds, category_budget_limits, budget_versions, monthly_budgets;
DROP FUNCTION budget_threshold_changed();
DROP FUNCTION check_budget_limit();
DROP FUNCTION check_budget_version();
