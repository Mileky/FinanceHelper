-- +goose Up
CREATE TABLE daily_reconciliation_runs (
    event_id uuid PRIMARY KEY REFERENCES scheduler_occurrences(event_id) ON DELETE RESTRICT,
    slot_at timestamptz NOT NULL UNIQUE,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    last_attempt_at timestamptz,
    last_error text CHECK (last_error IN ('TIMEOUT','INTERRUPTED','COMMIT_UNKNOWN','DATABASE_ERROR')),
    completed_at timestamptz,
    CHECK ((attempts=0) = (last_attempt_at IS NULL)),
    CHECK (completed_at IS NULL OR (last_error IS NULL AND attempts>0))
);

CREATE TABLE daily_reconciliation_months (
    event_id uuid NOT NULL REFERENCES daily_reconciliation_runs(event_id) ON DELETE RESTRICT,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    year_month date NOT NULL CHECK (isfinite(year_month) AND extract(day FROM year_month)=1),
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    last_error text CHECK (last_error IN ('TIMEOUT','INTERRUPTED','COMMIT_UNKNOWN','DATABASE_ERROR')),
    completed_at timestamptz,
    PRIMARY KEY (event_id,owner_id,year_month),
    CHECK (completed_at IS NULL OR (last_error IS NULL AND attempts>0))
);
CREATE INDEX daily_work_pending ON daily_reconciliation_months(event_id,attempts,owner_id,year_month)
    WHERE completed_at IS NULL;
CREATE INDEX daily_work_owner ON daily_reconciliation_months(owner_id);
CREATE INDEX daily_work_completed ON daily_reconciliation_months(completed_at)
    WHERE completed_at IS NOT NULL;

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    LOCK TABLE daily_reconciliation_runs IN ACCESS EXCLUSIVE MODE;
    IF EXISTS (SELECT FROM daily_reconciliation_runs WHERE completed_at IS NULL) THEN
        RAISE EXCEPTION 'Finish pending daily reconciliations before downgrading';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE daily_reconciliation_months, daily_reconciliation_runs;
