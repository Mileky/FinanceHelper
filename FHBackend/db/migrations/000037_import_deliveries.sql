-- +goose Up
CREATE TABLE import_deliveries (
    owner_id uuid NOT NULL,
    batch_id uuid NOT NULL,
    revision bigint NOT NULL CHECK (revision > 0),
    event_id uuid NOT NULL UNIQUE,
    phase text NOT NULL DEFAULT 'WAITING' CHECK (phase IN ('WAITING','RUNNING','DEAD_LETTERED')),
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY (owner_id,batch_id),
    FOREIGN KEY (owner_id,batch_id) REFERENCES import_batches(owner_id,id) ON DELETE CASCADE
);

INSERT INTO import_deliveries(owner_id,batch_id,revision,event_id)
SELECT DISTINCT ON (b.owner_id,b.id) b.owner_id,b.id,b.revision,e.event_id
FROM import_batches b
JOIN outbox_events e ON e.owner_id=b.owner_id AND e.aggregate_id=b.id
WHERE b.status='PROCESSING' AND e.event_type='imports.batch.confirmed'
    AND e.payload->>'revision'=b.revision::text
    AND NOT EXISTS (SELECT FROM processed_inbox_events p
        WHERE p.consumer='imports' AND p.event_id=e.event_id)
ORDER BY b.owner_id,b.id,e.occurred_at DESC,e.event_id DESC;

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    LOCK TABLE import_batches, import_deliveries IN ACCESS EXCLUSIVE MODE;
    IF EXISTS (SELECT FROM import_batches WHERE status='PROCESSING') THEN
        RAISE EXCEPTION 'Finish or cancel active imports before dropping delivery progress';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE import_deliveries;
