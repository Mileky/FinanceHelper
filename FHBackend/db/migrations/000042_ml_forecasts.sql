-- +goose Up
ALTER TABLE async_delivery_stats DROP CONSTRAINT async_delivery_stats_component_check,
    ADD CHECK(component IN ('outbox','analytics','scheduler','imports','notifications','ml-jobs'));
ALTER TABLE async_replay_audit DROP CONSTRAINT async_replay_audit_queue_check,
    ADD CHECK(queue IN ('outbox','analytics','scheduler','imports','notifications','ml-jobs'));

CREATE TABLE model_registry (
    task text NOT NULL,
    version text NOT NULL,
    schema_version text NOT NULL,
    artifact_sha256 text NOT NULL CHECK(artifact_sha256 ~ '^[0-9a-f]{64}$'),
    status text NOT NULL CHECK(status IN ('STAGING','ACTIVE','RETIRED','REJECTED')),
    experiment text NOT NULL,
    PRIMARY KEY(task,version)
);
CREATE UNIQUE INDEX model_registry_active ON model_registry(task) WHERE status='ACTIVE';
INSERT INTO model_registry VALUES
 ('expense_forecast','expense-calendar-v2.1','expense-total-v1',
 'cd29cec47c75de714289335ca0db8811fcc7f514aad32759b67221f1581e6dd4','STAGING',
 'sber-calendar-v2 / CatBoost 320 + MultiQuantile split 160 / P05-P95');

ALTER TABLE financial_forecasts ADD CONSTRAINT forecasts_owner_id UNIQUE(owner_id,id);
CREATE TABLE ml_forecast_jobs (
    id uuid PRIMARY KEY,
    owner_id uuid NOT NULL,
    forecast_id uuid NOT NULL,
    task text NOT NULL DEFAULT 'expense_forecast' CHECK(task='expense_forecast'),
    version text NOT NULL,
    artifact_sha256 text NOT NULL,
    request jsonb NOT NULL CHECK(jsonb_typeof(request)='object'),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    attempts smallint NOT NULL DEFAULT 0 CHECK(attempts BETWEEN 0 AND 2),
    status text NOT NULL DEFAULT 'PENDING' CHECK(status IN
        ('PENDING','SUCCESS','INSUFFICIENT_DATA','STALE','EXPIRED','UNAVAILABLE','INVALID_RESPONSE')),
    response jsonb,
    finished_at timestamptz,
    FOREIGN KEY (task,version) REFERENCES model_registry(task,version),
    FOREIGN KEY (owner_id,forecast_id) REFERENCES financial_forecasts(owner_id,id) ON DELETE CASCADE,
    CHECK ((status='PENDING')=(finished_at IS NULL)),
    CHECK (status NOT IN ('SUCCESS','INSUFFICIENT_DATA') OR response IS NOT NULL)
);
CREATE UNIQUE INDEX ml_forecast_once ON ml_forecast_jobs(owner_id,forecast_id,version)
    WHERE status IN ('PENDING','SUCCESS','INSUFFICIENT_DATA','STALE');

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
 IF EXISTS (SELECT FROM ml_forecast_jobs) OR EXISTS (SELECT FROM outbox_events WHERE event_type='ml.forecast.requested')
 THEN RAISE EXCEPTION 'Cannot remove recorded ML forecasts'; END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE ml_forecast_jobs;
ALTER TABLE financial_forecasts DROP CONSTRAINT forecasts_owner_id;
DROP TABLE model_registry;
ALTER TABLE async_delivery_stats DROP CONSTRAINT async_delivery_stats_component_check,
    ADD CHECK(component IN ('outbox','analytics','scheduler','imports','notifications'));
ALTER TABLE async_replay_audit DROP CONSTRAINT async_replay_audit_queue_check,
    ADD CHECK(queue IN ('outbox','analytics','scheduler','imports','notifications'));
