-- +goose Up
CREATE TABLE debt_redirects (
    owner_id uuid NOT NULL,
    id uuid NOT NULL,
    debt_id uuid NOT NULL,
    first_month date NOT NULL CHECK (isfinite(first_month) AND extract(day FROM first_month)=1),
    amount numeric(18,2) NOT NULL CHECK (amount>0 AND amount<'Infinity'::numeric),
    created_at timestamptz NOT NULL CHECK (isfinite(created_at)),
    PRIMARY KEY (owner_id,id),
    UNIQUE (owner_id,debt_id),
    FOREIGN KEY (owner_id,debt_id) REFERENCES debts(owner_id,id)
);
CREATE INDEX debt_redirect_history ON debt_redirects(owner_id,created_at DESC,id DESC);

CREATE TABLE debt_plan_applications (
    owner_id uuid NOT NULL,
    proposal_id uuid NOT NULL,
    scenario_id uuid,
    redirect_id uuid,
    strategy text CHECK (strategy IN ('AVALANCHE','SNOWBALL','PERSONALIZED')),
    fingerprint bytea NOT NULL CHECK (octet_length(fingerprint)=32),
    details jsonb NOT NULL CHECK (jsonb_typeof(details)='object'),
    PRIMARY KEY (owner_id,proposal_id),
    CHECK ((scenario_id IS NULL) <> (redirect_id IS NULL)),
    FOREIGN KEY (owner_id,proposal_id) REFERENCES plan_versions(owner_id,id),
    FOREIGN KEY (owner_id,scenario_id) REFERENCES debt_scenarios(owner_id,id),
    FOREIGN KEY (owner_id,redirect_id) REFERENCES debt_redirects(owner_id,id)
);

CREATE INDEX debt_plan_fingerprints ON debt_plan_applications(owner_id,fingerprint);

CREATE TABLE debt_redirect_decisions (
    owner_id uuid NOT NULL,
    redirect_id uuid NOT NULL,
    status text NOT NULL CHECK (status IN ('DISMISSED','PROPOSED','EXPIRED')),
    proposal_id uuid,
    decided_at timestamptz NOT NULL CHECK (isfinite(decided_at)),
    UNIQUE NULLS NOT DISTINCT (owner_id,redirect_id,proposal_id),
    CHECK ((status='PROPOSED')=(proposal_id IS NOT NULL)),
    FOREIGN KEY (owner_id,redirect_id) REFERENCES debt_redirects(owner_id,id),
    FOREIGN KEY (owner_id,proposal_id) REFERENCES debt_plan_applications(owner_id,proposal_id)
);

CREATE TABLE plan_cancellations (
    owner_id uuid NOT NULL,
    proposal_id uuid NOT NULL,
    cancelled_at timestamptz NOT NULL CHECK (isfinite(cancelled_at)),
    PRIMARY KEY (owner_id,proposal_id),
    FOREIGN KEY (owner_id,proposal_id) REFERENCES plan_versions(owner_id,id)
);

CREATE TRIGGER debt_redirects_immutable BEFORE UPDATE OR DELETE ON debt_redirects FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_redirect_decisions_immutable BEFORE UPDATE OR DELETE ON debt_redirect_decisions FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_plan_applications_immutable BEFORE UPDATE OR DELETE ON debt_plan_applications FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER plan_cancellations_immutable BEFORE UPDATE OR DELETE ON plan_cancellations FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_redirects_truncate BEFORE TRUNCATE ON debt_redirects FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_redirect_decisions_truncate BEFORE TRUNCATE ON debt_redirect_decisions FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER debt_plan_applications_truncate BEFORE TRUNCATE ON debt_plan_applications FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER plan_cancellations_truncate BEFORE TRUNCATE ON plan_cancellations FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    LOCK TABLE debt_redirects, debt_redirect_decisions, debt_plan_applications, plan_cancellations IN ACCESS EXCLUSIVE MODE;
    IF EXISTS (SELECT FROM debt_redirects) OR EXISTS (SELECT FROM debt_plan_applications)
       OR EXISTS (SELECT FROM plan_cancellations)
       OR EXISTS (SELECT FROM plan_versions WHERE jsonb_path_exists(details,'$.parameters.options.overrides[*].debt_targets')) THEN
        RAISE EXCEPTION 'Cannot remove debt decisions or targeted prepayments from plan history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE plan_cancellations, debt_redirect_decisions, debt_plan_applications, debt_redirects;
