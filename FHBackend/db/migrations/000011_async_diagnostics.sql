-- +goose Up
CREATE TABLE async_replay_audit (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    actor text NOT NULL CHECK (actor ~ '^[A-Za-z0-9_.-]{1,64}$'),
    reason text NOT NULL CHECK (reason ~ '^[A-Za-z0-9_.-]{1,64}$'),
    action text NOT NULL CHECK (action IN ('reset_outbox','replay','discard_invalid')),
    queue text NOT NULL CHECK (queue IN ('outbox','analytics','scheduler')),
    event_id uuid,
    requested_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    completed_at timestamptz,
    CHECK (event_id IS NOT NULL OR action='discard_invalid')
);
CREATE INDEX async_replay_event ON async_replay_audit(event_id);
CREATE TABLE async_delivery_stats (
    component text NOT NULL CHECK (component IN ('outbox','analytics','scheduler')),
    outcome text NOT NULL CHECK (outcome IN ('published','publish_retry','failed','processed','retry','dlq','transport_error')),
    count bigint NOT NULL CHECK (count>0),
    duration_ms bigint NOT NULL CHECK (duration_ms>=0),
    last_seen_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (component,outcome)
);

-- +goose Down
LOCK TABLE async_replay_audit IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM async_replay_audit) THEN
        RAISE EXCEPTION 'Cannot remove async replay audit';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE async_delivery_stats, async_replay_audit;
