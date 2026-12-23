-- +goose Up
CREATE TABLE analytics_months (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    year_month date NOT NULL CHECK (extract(day FROM year_month) = 1),
    source_version bigint NOT NULL DEFAULT 1 CHECK (source_version > 0),
    projection_version bigint NOT NULL DEFAULT 0 CHECK (projection_version BETWEEN 0 AND source_version),
    snapshot jsonb,
    refreshed_at timestamptz,
    refresh_until timestamptz,
    failed boolean NOT NULL DEFAULT false,
    PRIMARY KEY (owner_id, year_month),
    CHECK ((snapshot IS NULL) = (projection_version = 0)),
    CHECK ((refreshed_at IS NULL) = (snapshot IS NULL))
);
CREATE INDEX analytics_pending ON analytics_months(owner_id, year_month)
    WHERE source_version <> projection_version OR failed;

CREATE TABLE analytics_reconciliations (
    id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    year_month date NOT NULL,
    source_version bigint NOT NULL,
    finding text NOT NULL CHECK (finding IN ('MISSING','STALE','MISMATCH','LEDGER_MISMATCH','OUT_OF_RANGE')),
    repaired boolean NOT NULL,
    checked_at timestamptz NOT NULL DEFAULT clock_timestamp()
);
CREATE INDEX analytics_history ON analytics_reconciliations(owner_id, checked_at);

-- +goose StatementBegin
CREATE FUNCTION invalidate_actual_month() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    previous_month date;
    current_month date := date_trunc('month', NEW.business_date::timestamp)::date;
BEGIN
    IF TG_OP='UPDATE' THEN
        previous_month := date_trunc('month', OLD.business_date::timestamp)::date;
    END IF;
    INSERT INTO analytics_months(owner_id, year_month)
    SELECT DISTINCT NEW.owner_id, m FROM (VALUES (previous_month),(current_month)) AS periods(m)
    WHERE m IS NOT NULL ORDER BY m
    ON CONFLICT(owner_id,year_month) DO UPDATE SET
        source_version=analytics_months.source_version+1, failed=false, refresh_until=NULL;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd

CREATE TRIGGER operation_actual_month AFTER INSERT OR UPDATE ON financial_operations
    FOR EACH ROW EXECUTE FUNCTION invalidate_actual_month();
CREATE TRIGGER debt_actual_month AFTER INSERT ON debt_facts
    FOR EACH ROW WHEN (NEW.kind IN ('PURCHASE','PAYMENT','REFUND')) EXECUTE FUNCTION invalidate_actual_month();

CREATE VIEW analytics_source_months AS
    SELECT owner_id, date_trunc('month',business_date::timestamp)::date AS year_month FROM financial_operations
    UNION
    SELECT owner_id, date_trunc('month',business_date::timestamp)::date AS year_month FROM debt_facts
    WHERE kind IN ('PURCHASE','PAYMENT','REFUND');
INSERT INTO analytics_months(owner_id,year_month) SELECT owner_id, year_month FROM analytics_source_months;

-- +goose Down
DROP TRIGGER debt_actual_month ON debt_facts;
DROP TRIGGER operation_actual_month ON financial_operations;
DROP FUNCTION invalidate_actual_month();
DROP VIEW analytics_source_months;
DROP TABLE analytics_reconciliations, analytics_months;
