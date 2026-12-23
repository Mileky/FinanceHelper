-- +goose Up
CREATE TABLE push_devices (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    platform text NOT NULL CHECK (platform IN ('ANDROID','IOS')),
    token_hash bytea NOT NULL CHECK (octet_length(token_hash) = 32),
    created_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    revoked_at timestamptz,
    UNIQUE (owner_id,id)
);
CREATE UNIQUE INDEX push_devices_active ON push_devices(owner_id,token_hash)
    WHERE revoked_at IS NULL;

CREATE TABLE push_delivery_attempts (
    owner_id uuid NOT NULL,
    notification_id uuid NOT NULL,
    device_id uuid NOT NULL,
    attempt integer NOT NULL CHECK (attempt BETWEEN 1 AND 3),
    state text NOT NULL DEFAULT 'PENDING'
        CHECK (state IN ('PENDING','RECORDED','CANCELLED','INVALID_DEVICE','RETRY','FAILED')),
    available_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    processed_at timestamptz,
    PRIMARY KEY (owner_id,notification_id,device_id,attempt),
    FOREIGN KEY (owner_id,notification_id) REFERENCES in_app_notifications(owner_id,id) ON DELETE CASCADE,
    FOREIGN KEY (owner_id,device_id) REFERENCES push_devices(owner_id,id) ON DELETE CASCADE,
    CHECK ((state = 'PENDING') = (processed_at IS NULL)),
    CHECK (state <> 'RETRY' OR attempt < 3)
);
CREATE INDEX push_attempts_device ON push_delivery_attempts(owner_id,device_id);
CREATE INDEX push_attempts_due ON push_delivery_attempts(available_at,notification_id,device_id)
    WHERE state = 'PENDING';

-- +goose Down
LOCK TABLE push_devices, push_delivery_attempts IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM push_devices) OR EXISTS (SELECT 1 FROM push_delivery_attempts) THEN
        RAISE EXCEPTION 'Cannot remove notification history or preferences';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE push_delivery_attempts, push_devices;
