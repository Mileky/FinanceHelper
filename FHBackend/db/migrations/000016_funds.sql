-- +goose Up
CREATE TABLE financial_goals (
    id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name text NOT NULL CHECK (btrim(name)<>'' AND length(name)<=120),
    target_amount numeric(18,2) NOT NULL CHECK (target_amount>0 AND target_amount<'Infinity'::numeric),
    target_date date NOT NULL CHECK (isfinite(target_date)),
    priority integer NOT NULL CHECK (priority BETWEEN 1 AND 100),
    status text NOT NULL DEFAULT 'ACTIVE' CHECK (status IN ('ACTIVE','ACHIEVED','ARCHIVED')),
    revision bigint NOT NULL DEFAULT 1 CHECK (revision>0),
    UNIQUE(owner_id,id)
);

CREATE TABLE reserve_settings (
    owner_id uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    enabled boolean NOT NULL,
    months_target integer NOT NULL CHECK (months_target BETWEEN 3 AND 6),
    custom_target_amount numeric(18,2) CHECK (custom_target_amount>0 AND custom_target_amount<'Infinity'::numeric),
    essential_monthly numeric(18,2) CHECK (essential_monthly>0 AND essential_monthly<'Infinity'::numeric),
    priority integer NOT NULL CHECK (priority BETWEEN 1 AND 100),
    revision bigint NOT NULL DEFAULT 1 CHECK (revision>0)
);

CREATE TABLE fund_allocations (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    financial_account_id uuid NOT NULL,
    goal_id uuid,
    allocated_amount numeric(18,2) NOT NULL CHECK (allocated_amount>=0 AND allocated_amount<'Infinity'::numeric),
    revision bigint NOT NULL DEFAULT 1 CHECK (revision>0),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE(owner_id,id),
    UNIQUE NULLS NOT DISTINCT(owner_id,financial_account_id,goal_id),
    FOREIGN KEY(owner_id,financial_account_id) REFERENCES financial_accounts(owner_id,id),
    FOREIGN KEY(owner_id,goal_id) REFERENCES financial_goals(owner_id,id)
);
CREATE INDEX fund_destination ON fund_allocations(owner_id,goal_id);

CREATE TABLE fund_allocation_revisions (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    allocation_id uuid NOT NULL,
    revision bigint NOT NULL,
    before_amount numeric(18,2) NOT NULL,
    after_amount numeric(18,2) NOT NULL,
    reason text NOT NULL CHECK (reason IN ('MANUAL','REDUCED')),
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY(owner_id,allocation_id,revision),
    FOREIGN KEY(owner_id,allocation_id) REFERENCES fund_allocations(owner_id,id)
);

CREATE TABLE fund_audit (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    allocation_id uuid NOT NULL,
    revision bigint NOT NULL,
    action text NOT NULL CHECK (action IN ('SET','RELEASE','REDUCE')),
    command_hash text,
    occurred_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY(owner_id,allocation_id,revision),
    FOREIGN KEY(owner_id,allocation_id,revision) REFERENCES fund_allocation_revisions(owner_id,allocation_id,revision)
);
CREATE UNIQUE INDEX fund_reduction_event ON outbox_events(aggregate_id,(payload->>'revision'))
    WHERE event_type='planning.allocation.reduced';

CREATE TRIGGER fund_goals_delete BEFORE DELETE ON financial_goals FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER fund_reserve_delete BEFORE DELETE ON reserve_settings FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER fund_allocation_delete BEFORE DELETE ON fund_allocations FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER fund_history_immutable BEFORE UPDATE OR DELETE ON fund_allocation_revisions FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER fund_audit_immutable BEFORE UPDATE OR DELETE ON fund_audit FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER fund_goals_truncate BEFORE TRUNCATE ON financial_goals FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER fund_reserve_truncate BEFORE TRUNCATE ON reserve_settings FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER fund_allocation_truncate BEFORE TRUNCATE ON fund_allocations FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER fund_history_truncate BEFORE TRUNCATE ON fund_allocation_revisions FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER fund_audit_truncate BEFORE TRUNCATE ON fund_audit FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

-- +goose StatementBegin
CREATE FUNCTION fund_destination_guard() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.owner_id<>OLD.owner_id OR NEW.revision<>OLD.revision+1 THEN
        RAISE EXCEPTION 'Invalid destination revision' USING ERRCODE='23514';
    END IF;
    IF TG_TABLE_NAME='financial_goals' THEN
        IF NEW.id<>OLD.id OR OLD.status='ARCHIVED'
            OR (NEW.status='ARCHIVED' AND EXISTS (SELECT 1 FROM fund_allocations
                WHERE owner_id=NEW.owner_id AND goal_id=NEW.id AND allocated_amount>0))
            OR (NEW.status='ACHIEVED' AND NEW.target_amount>(SELECT coalesce(sum(allocated_amount),0)
                FROM fund_allocations WHERE owner_id=NEW.owner_id AND goal_id=NEW.id)) THEN
            RAISE EXCEPTION 'Invalid goal state' USING ERRCODE='23514';
        END IF;
    ELSIF NOT NEW.enabled AND EXISTS (SELECT 1 FROM fund_allocations
        WHERE owner_id=NEW.owner_id AND goal_id IS NULL AND allocated_amount>0) THEN
        RAISE EXCEPTION 'Disable requires releasing reserve allocations' USING ERRCODE='23514';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER fund_goal_update BEFORE UPDATE ON financial_goals FOR EACH ROW EXECUTE FUNCTION fund_destination_guard();
CREATE TRIGGER fund_reserve_update BEFORE UPDATE ON reserve_settings FOR EACH ROW EXECUTE FUNCTION fund_destination_guard();

-- +goose StatementBegin
CREATE FUNCTION fund_allocation_guard() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    available numeric;
BEGIN
    IF TG_OP='UPDATE' AND (
        NEW.owner_id<>OLD.owner_id OR NEW.id<>OLD.id OR NEW.financial_account_id<>OLD.financial_account_id
        OR NEW.goal_id IS DISTINCT FROM OLD.goal_id OR NEW.created_at<>OLD.created_at
        OR NEW.revision<>OLD.revision+1
    ) THEN
        RAISE EXCEPTION 'Invalid allocation revision' USING ERRCODE='23514';
    END IF;
    IF TG_OP='INSERT' OR NEW.allocated_amount>OLD.allocated_amount THEN
        PERFORM 1 FROM financial_accounts WHERE owner_id=NEW.owner_id AND id=NEW.financial_account_id
            AND archived_at IS NULL FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Missing active account' USING ERRCODE='23503';
        END IF;
        IF NEW.goal_id IS NULL THEN
            PERFORM 1 FROM reserve_settings WHERE owner_id=NEW.owner_id AND enabled FOR UPDATE;
        ELSE
            PERFORM 1 FROM financial_goals WHERE owner_id=NEW.owner_id AND id=NEW.goal_id AND status='ACTIVE' FOR UPDATE;
        END IF;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Missing active destination' USING ERRCODE='23514';
        END IF;
        SELECT greatest(b.normal_balance,0)-coalesce((
            SELECT sum(f.allocated_amount) FROM fund_allocations f WHERE f.owner_id=a.owner_id
              AND f.financial_account_id=a.id AND f.goal_id IS DISTINCT FROM NEW.goal_id
        ),0) INTO available
        FROM financial_accounts a JOIN ledger_balances b ON b.owner_id=a.owner_id AND b.ledger_account_id=a.ledger_account_id
        WHERE a.owner_id=NEW.owner_id AND a.id=NEW.financial_account_id;
        IF available IS NULL OR NEW.allocated_amount>available THEN
            RAISE EXCEPTION 'Insufficient unreserved cash' USING ERRCODE='23514',CONSTRAINT='fund_capacity';
        END IF;
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER fund_allocation_guard BEFORE INSERT OR UPDATE ON fund_allocations
    FOR EACH ROW EXECUTE FUNCTION fund_allocation_guard();

-- +goose StatementBegin
CREATE FUNCTION fund_allocation_changed() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    reduced boolean:=pg_trigger_depth()>1;
BEGIN
    INSERT INTO fund_allocation_revisions(owner_id,allocation_id,revision,before_amount,after_amount,reason)
    VALUES (NEW.owner_id,NEW.id,NEW.revision,coalesce(OLD.allocated_amount,0),NEW.allocated_amount,
        CASE WHEN reduced THEN 'REDUCED' ELSE 'MANUAL' END);
    INSERT INTO fund_audit(owner_id,allocation_id,revision,action,command_hash)
    VALUES (NEW.owner_id,NEW.id,NEW.revision,
        CASE WHEN reduced THEN 'REDUCE' WHEN NEW.allocated_amount=0 THEN 'RELEASE' ELSE 'SET' END,
        nullif(current_setting('finance.command_hash',true),''));
    IF reduced THEN
        IF NEW.goal_id IS NULL THEN
            UPDATE reserve_settings SET revision=revision+1 WHERE owner_id=NEW.owner_id;
        ELSE
            UPDATE financial_goals SET revision=revision+1,
              status=CASE WHEN status='ACHIEVED' AND target_amount>(SELECT sum(allocated_amount)
                  FROM fund_allocations WHERE owner_id=NEW.owner_id AND goal_id=NEW.goal_id)
                THEN 'ACTIVE' ELSE status END
            WHERE owner_id=NEW.owner_id AND id=NEW.goal_id;
        END IF;
        INSERT INTO outbox_events(event_type,owner_id,aggregate_id,correlation_id,payload)
        VALUES ('planning.allocation.reduced',NEW.owner_id,NEW.id,NEW.id,jsonb_build_object('revision',NEW.revision));
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER fund_allocation_changed AFTER INSERT OR UPDATE ON fund_allocations
    FOR EACH ROW EXECUTE FUNCTION fund_allocation_changed();

-- +goose StatementBegin
CREATE FUNCTION fund_confirm_reductions() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    command_fingerprint text:=current_setting('finance.command_hash',true);
    confirmation text;
    reductions jsonb;
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM financial_accounts a JOIN fund_allocations f
            ON f.owner_id=a.owner_id AND f.financial_account_id=a.id
        WHERE a.owner_id=NEW.owner_id AND a.ledger_account_id=NEW.ledger_account_id AND f.allocated_amount>0
    ) THEN
        RETURN NULL;
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(NEW.owner_id::text,6));
    WITH claims AS (
        SELECT f.financial_account_id AS account_id,f.id AS allocation_id,f.goal_id,
               f.allocated_amount AS amount,f.revision,f.created_at,b.normal_balance,
               b.version AS ledger_version,a.revision AS account_revision,
               coalesce(g.revision,r.revision) AS destination_revision,coalesce(g.priority,r.priority) AS priority
        FROM fund_allocations f
        JOIN financial_accounts a ON a.owner_id=f.owner_id AND a.id=f.financial_account_id
        JOIN ledger_balances b ON b.owner_id=a.owner_id AND b.ledger_account_id=a.ledger_account_id
        LEFT JOIN financial_goals g ON g.owner_id=f.owner_id AND g.id=f.goal_id
        LEFT JOIN reserve_settings r ON r.owner_id=f.owner_id AND f.goal_id IS NULL
        WHERE f.owner_id=NEW.owner_id AND f.allocated_amount>0
    ), ranked AS (
        SELECT c.*,
            sum(amount) OVER (PARTITION BY account_id)-greatest(normal_balance,0) AS deficit,
            sum(amount) OVER (PARTITION BY account_id ORDER BY priority DESC,(goal_id IS NULL),created_at,allocation_id
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running
        FROM claims c
    ), affected AS (
        SELECT row_number() OVER (ORDER BY account_id,priority DESC,(goal_id IS NULL),created_at,allocation_id) AS position,
            jsonb_strip_nulls(jsonb_build_object(
                'account_id',account_id,'allocation_id',allocation_id,'goal_id',goal_id,
                'balance_after',normal_balance::text,'before',amount::text,
                'after',greatest(running-deficit,0)::numeric(18,2)::text
            )) AS detail,
            jsonb_build_array(revision,ledger_version,account_revision,destination_revision) AS versions
        FROM ranked WHERE running-amount<deficit
    )
    SELECT jsonb_agg(detail ORDER BY position),
        encode(sha256(convert_to(jsonb_build_array(NEW.owner_id,command_fingerprint,
            jsonb_agg(jsonb_build_array(detail,versions) ORDER BY position))::text,'UTF8')),'hex')
    INTO reductions,confirmation FROM affected;
    IF reductions IS NULL THEN
        RETURN NULL;
    END IF;
    IF nullif(command_fingerprint,'') IS NULL OR current_setting('finance.allocation_confirmation',true)
        IS DISTINCT FROM confirmation THEN
        RAISE EXCEPTION 'Allocation confirmation required' USING ERRCODE='PFA01',
            DETAIL=jsonb_build_object('confirmation_token',confirmation,'reductions',reductions)::text;
    END IF;
    UPDATE fund_allocations f SET allocated_amount=(x.value->>'after')::numeric,revision=f.revision+1
    FROM jsonb_array_elements(reductions) x
    WHERE f.owner_id=NEW.owner_id AND f.id=(x.value->>'allocation_id')::uuid;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE CONSTRAINT TRIGGER fund_confirm_reductions AFTER UPDATE ON ledger_balances
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (OLD.normal_balance>NEW.normal_balance)
    EXECUTE FUNCTION fund_confirm_reductions();

-- +goose Down
LOCK TABLE ledger_balances,financial_goals,reserve_settings,fund_allocations,fund_allocation_revisions,
    fund_audit,outbox_events IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM financial_goals) OR EXISTS (SELECT 1 FROM reserve_settings)
       OR EXISTS (SELECT 1 FROM fund_allocations)
       OR EXISTS (SELECT 1 FROM outbox_events WHERE event_type='planning.allocation.reduced') THEN
        RAISE EXCEPTION 'Cannot remove savings history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TRIGGER fund_confirm_reductions ON ledger_balances;
DROP INDEX fund_reduction_event;
DROP TABLE fund_audit,fund_allocation_revisions,fund_allocations,reserve_settings,financial_goals;
DROP FUNCTION fund_confirm_reductions();
DROP FUNCTION fund_allocation_changed();
DROP FUNCTION fund_allocation_guard();
DROP FUNCTION fund_destination_guard();
