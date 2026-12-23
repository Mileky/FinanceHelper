-- +goose Up
ALTER TABLE async_delivery_stats DROP CONSTRAINT async_delivery_stats_component_check,
    ADD CHECK(component IN ('outbox','analytics','scheduler','imports','notifications'));
ALTER TABLE async_replay_audit DROP CONSTRAINT async_replay_audit_queue_check,
    ADD CHECK(queue IN ('outbox','analytics','scheduler','imports','notifications'));
CREATE TABLE notification_settings (
    owner_id uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    revision bigint NOT NULL CHECK (revision > 0),
    lead_days integer NOT NULL CHECK (lead_days BETWEEN 0 AND 365),
    channels jsonb NOT NULL CHECK (jsonb_typeof(channels)='object')
);

CREATE TABLE in_app_notifications (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    category text NOT NULL CHECK (category IN ('PAYMENTS','BUDGET','GOALS','DEFICIT','FORECAST')),
    kind text NOT NULL CHECK (kind<>''),
    entity_type text NOT NULL CHECK (entity_type IN ('OCCURRENCE','GOAL','PLAN','BUDGET','ALLOCATION')),
    entity_id uuid NOT NULL,
    detail text NOT NULL,
    target text NOT NULL CHECK (target ~ '^/(calendar/occurrences|goals|plans|budgets|reserve)(/[0-9a-f-]+)?$'),
    message text NOT NULL CHECK (message<>''),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    read_at timestamptz,
    closed_at timestamptz,
    UNIQUE(owner_id,id)
);
CREATE UNIQUE INDEX notification_active ON in_app_notifications(owner_id,category,entity_type,entity_id,detail)
    WHERE closed_at IS NULL;
CREATE INDEX notification_history ON in_app_notifications(owner_id,created_at DESC,id DESC);
CREATE INDEX notification_unread ON in_app_notifications(owner_id,created_at DESC,id DESC)
    WHERE read_at IS NULL AND closed_at IS NULL;

-- +goose Down
LOCK TABLE in_app_notifications, notification_settings IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM in_app_notifications) OR EXISTS (SELECT 1 FROM notification_settings) THEN
        RAISE EXCEPTION 'Cannot remove notification history or preferences';
    END IF;
END;
$$;
-- +goose StatementEnd
ALTER TABLE async_delivery_stats DROP CONSTRAINT async_delivery_stats_component_check,
    ADD CHECK(component IN ('outbox','analytics','scheduler','imports'));
ALTER TABLE async_replay_audit DROP CONSTRAINT async_replay_audit_queue_check,
    ADD CHECK(queue IN ('outbox','analytics','scheduler','imports'));
DROP TABLE in_app_notifications, notification_settings;
