-- +goose Up
CREATE TABLE scheduler_hourly_jobs (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    slot_id uuid NOT NULL REFERENCES scheduler_slots(id) ON DELETE RESTRICT,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    kind text NOT NULL CHECK (kind IN ('CALENDAR', 'BUDGET')),
    year_month date,
    run_at timestamptz NOT NULL CHECK (isfinite(run_at)),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    attempts integer NOT NULL DEFAULT 0 CHECK (attempts >= 0),
    last_attempt_at timestamptz,
    last_error text CHECK (last_error ~ '^(SQLSTATE_[0-9A-Z]{5}|ERROR|TIMEOUT|INTERRUPTED|COMMIT_UNKNOWN)$'),
    completed_at timestamptz,
    UNIQUE NULLS NOT DISTINCT (slot_id, owner_id, kind, year_month),
    CHECK ((kind='BUDGET') = (year_month IS NOT NULL)),
    CHECK (year_month IS NULL OR (isfinite(year_month) AND extract(day FROM year_month)=1)),
    CHECK ((attempts=0) = (last_attempt_at IS NULL)),
    CHECK (attempts>0 OR (last_error IS NULL AND completed_at IS NULL)),
    CHECK (completed_at IS NULL OR last_error IS NULL)
);
CREATE INDEX scheduler_hourly_pending ON scheduler_hourly_jobs
    (coalesce(last_attempt_at, created_at), id) WHERE completed_at IS NULL;
CREATE INDEX scheduler_hourly_owner ON scheduler_hourly_jobs(owner_id);
CREATE INDEX scheduler_hourly_completed ON scheduler_hourly_jobs(completed_at)
    WHERE completed_at IS NOT NULL;

-- +goose Down
LOCK TABLE scheduler_hourly_jobs IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT FROM scheduler_hourly_jobs WHERE completed_at IS NULL) THEN
        RAISE EXCEPTION 'Finish pending hourly jobs before downgrading';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE scheduler_hourly_jobs;
