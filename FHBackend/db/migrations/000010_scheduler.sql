-- +goose Up
CREATE TABLE scheduler_slots (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    job text NOT NULL CHECK (job IN ('hourly', 'daily')),
    slot_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    UNIQUE (job, slot_at),
    CHECK (isfinite(slot_at) AND slot_at = date_trunc(
        CASE job WHEN 'hourly' THEN 'hour' ELSE 'day' END, slot_at, 'UTC'
    ))
);
CREATE UNIQUE INDEX outbox_scheduler_tick ON outbox_events (aggregate_id)
    WHERE event_type = 'scheduler.tick';

-- +goose Down
LOCK TABLE scheduler_slots IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM scheduler_slots) THEN
        RAISE EXCEPTION 'Cannot remove scheduler history';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP INDEX outbox_scheduler_tick;
DROP TABLE scheduler_slots;
