-- +goose Up
CREATE TABLE plan_versions (
    id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    parent_id uuid,
    status text NOT NULL CHECK (status IN ('DRAFT','PROPOSED','APPROVED','SCENARIO')),
    revision bigint NOT NULL CHECK (revision>0),
    details jsonb NOT NULL,
    created_at timestamptz NOT NULL CHECK (isfinite(created_at)),
    UNIQUE(owner_id,id),
    FOREIGN KEY(owner_id,parent_id) REFERENCES plan_versions(owner_id,id),
    CHECK (parent_id IS DISTINCT FROM id),
    CHECK (status<>'APPROVED' OR parent_id IS NOT NULL),
    CHECK (details ?& ARRAY['id','status','revision','parameters','snapshot','result','calculator_version']
        AND (details->>'id')::uuid=id AND details->>'status'=status
        AND (details->>'revision')::bigint=revision
        AND (details->'parameters'->>'parent_id')::uuid IS NOT DISTINCT FROM parent_id
        AND jsonb_typeof(details->'snapshot')='object' AND jsonb_typeof(details->'result')='object')
);
CREATE INDEX plan_history ON plan_versions(owner_id,created_at DESC,id DESC);
CREATE UNIQUE INDEX plan_approved_revision ON plan_versions(owner_id,revision) WHERE status='APPROVED';
CREATE UNIQUE INDEX plan_approved_parent ON plan_versions(owner_id,parent_id) WHERE status='APPROVED';
CREATE UNIQUE INDEX plan_approved_event ON outbox_events(aggregate_id) WHERE event_type='planning.plan.approved';

CREATE TABLE recommendations (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    plan_id uuid NOT NULL,
    fingerprint bytea NOT NULL CHECK (octet_length(fingerprint)=32),
    details jsonb NOT NULL CHECK (details ?& ARRAY['kind','reason','metric','action','month','target','baseline']),
    created_at timestamptz NOT NULL CHECK (isfinite(created_at)),
    UNIQUE(owner_id,id),
    UNIQUE(owner_id,fingerprint),
    FOREIGN KEY(owner_id,plan_id) REFERENCES plan_versions(owner_id,id)
);
CREATE INDEX recommendation_history ON recommendations(owner_id,created_at DESC,id DESC);

CREATE TABLE recommendation_decisions (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    recommendation_id uuid NOT NULL,
    status text NOT NULL CHECK (status IN ('ACCEPTED','DISMISSED')),
    proposal_id uuid,
    decided_at timestamptz NOT NULL CHECK (isfinite(decided_at)),
    PRIMARY KEY(owner_id,recommendation_id),
    FOREIGN KEY(owner_id,recommendation_id) REFERENCES recommendations(owner_id,id),
    FOREIGN KEY(owner_id,proposal_id) REFERENCES plan_versions(owner_id,id),
    CHECK ((status='ACCEPTED')=(proposal_id IS NOT NULL))
);

CREATE TABLE analytics_plan_approvals (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    plan_id uuid PRIMARY KEY,
    event_id uuid NOT NULL UNIQUE REFERENCES outbox_events(event_id) ON DELETE CASCADE,
    FOREIGN KEY(owner_id,plan_id) REFERENCES plan_versions(owner_id,id)
);
CREATE INDEX analytics_approval_owner ON analytics_plan_approvals(owner_id);

CREATE TRIGGER plan_immutable BEFORE UPDATE OR DELETE ON plan_versions
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER plan_truncate BEFORE TRUNCATE ON plan_versions
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER recommendation_immutable BEFORE UPDATE OR DELETE ON recommendations
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER recommendation_truncate BEFORE TRUNCATE ON recommendations
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER decision_immutable BEFORE UPDATE OR DELETE ON recommendation_decisions
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER decision_truncate BEFORE TRUNCATE ON recommendation_decisions
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

ALTER TABLE scheduled_occurrences ADD COLUMN plan_id uuid,
    ADD FOREIGN KEY (owner_id,plan_id) REFERENCES plan_versions(owner_id,id),
    ADD CHECK (plan_id IS NULL OR kind IN ('GOAL','SAVINGS')),
    DROP CONSTRAINT calendar_supersession;
ALTER TABLE scheduled_occurrences ADD CONSTRAINT calendar_supersession CHECK (
    superseded_at IS NULL OR (status_override IS NULL AND (paid_amount=0 OR kind='DEBT' OR plan_id IS NOT NULL))
);
DROP INDEX calendar_goal_date;
DROP INDEX calendar_savings_date;
CREATE UNIQUE INDEX calendar_goal_date ON scheduled_occurrences(owner_id,goal_id,due_date)
    WHERE goal_id IS NOT NULL AND superseded_at IS NULL;
CREATE UNIQUE INDEX calendar_savings_date ON scheduled_occurrences(owner_id,savings_id,due_date)
    WHERE savings_id IS NOT NULL AND superseded_at IS NULL;

-- +goose StatementBegin
CREATE FUNCTION plan_saving_progress() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    destination uuid;
BEGIN
    SELECT goal_id INTO destination FROM fund_allocations WHERE owner_id=NEW.owner_id AND id=NEW.allocation_id;
    UPDATE scheduled_occurrences o SET revision=o.revision+1,
        paid_amount=least(o.planned_amount,greatest(0,(
            SELECT coalesce(sum(r.after_amount-r.before_amount),0)
            FROM fund_allocation_revisions r JOIN fund_allocations a
              ON a.owner_id=r.owner_id AND a.id=r.allocation_id
            WHERE r.owner_id=o.owner_id AND a.goal_id IS NOT DISTINCT FROM destination
              AND r.changed_at>=p.created_at
              AND date_trunc('month',r.changed_at AT TIME ZONE o.timezone)=date_trunc('month',o.due_date::timestamp)
        )))
    FROM plan_versions p WHERE p.id=o.plan_id AND p.owner_id=o.owner_id AND o.owner_id=NEW.owner_id
      AND o.goal_id IS NOT DISTINCT FROM destination
      AND o.superseded_at IS NULL AND o.status_override IS NULL
      AND date_trunc('month',NEW.changed_at AT TIME ZONE o.timezone)=date_trunc('month',o.due_date::timestamp);
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER plan_saving_progress AFTER INSERT ON fund_allocation_revisions
    FOR EACH ROW EXECUTE FUNCTION plan_saving_progress();

-- +goose StatementBegin
CREATE FUNCTION retire_plan_reminders() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    goal uuid;
BEGIN
    IF TG_TABLE_NAME='financial_goals' THEN
        goal:=NEW.id;
    END IF;
    UPDATE scheduled_occurrences SET superseded_at=clock_timestamp(),revision=revision+1
    WHERE owner_id=NEW.owner_id AND plan_id IS NOT NULL AND superseded_at IS NULL
      AND paid_amount<planned_amount AND goal_id IS NOT DISTINCT FROM goal;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER retire_goal AFTER UPDATE ON financial_goals FOR EACH ROW
    WHEN (OLD.status IS DISTINCT FROM NEW.status AND NEW.status<>'ACTIVE') EXECUTE FUNCTION retire_plan_reminders();
CREATE TRIGGER retire_reserve AFTER UPDATE ON reserve_settings FOR EACH ROW
    WHEN (OLD.enabled AND NOT NEW.enabled) EXECUTE FUNCTION retire_plan_reminders();

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT FROM plan_versions)
        OR EXISTS (SELECT FROM outbox_events WHERE event_type='planning.plan.approved') THEN
        RAISE EXCEPTION 'Cannot remove personal plans with history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TRIGGER retire_goal ON financial_goals;
DROP TRIGGER retire_reserve ON reserve_settings;
DROP FUNCTION retire_plan_reminders();
DROP TRIGGER plan_saving_progress ON fund_allocation_revisions;
DROP FUNCTION plan_saving_progress();
DROP INDEX calendar_goal_date;
DROP INDEX calendar_savings_date;
CREATE UNIQUE INDEX calendar_goal_date ON scheduled_occurrences(owner_id,goal_id,due_date) WHERE goal_id IS NOT NULL;
CREATE UNIQUE INDEX calendar_savings_date ON scheduled_occurrences(owner_id,savings_id,due_date) WHERE savings_id IS NOT NULL;
ALTER TABLE scheduled_occurrences DROP CONSTRAINT calendar_supersession, DROP COLUMN plan_id;
ALTER TABLE scheduled_occurrences ADD CONSTRAINT calendar_supersession CHECK (
    superseded_at IS NULL OR (status_override IS NULL AND (paid_amount=0 OR kind='DEBT'))
);
DROP INDEX plan_approved_event;
DROP TABLE analytics_plan_approvals, recommendation_decisions, recommendations, plan_versions;
