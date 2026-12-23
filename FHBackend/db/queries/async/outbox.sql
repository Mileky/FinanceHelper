-- name: ReadEvent :one
SELECT * FROM outbox_events WHERE event_id = $1;

-- name: ClaimEvent :one
WITH candidate AS (
    SELECT e.event_id FROM outbox_events e
    WHERE e.published_at IS NULL AND e.failed_at IS NULL
        AND e.available_at <= statement_timestamp()
        AND (e.locked_until IS NULL OR e.locked_until <= statement_timestamp())
        AND NOT (e.event_type='scheduler.tick' AND e.payload->>'job'='hourly' AND EXISTS (
            SELECT FROM scheduler_hourly_jobs j WHERE j.slot_id=e.aggregate_id AND j.kind='CALENDAR'
              AND j.completed_at IS NULL AND (j.attempts=0 OR
                  (j.last_error IS NULL AND j.last_attempt_at>statement_timestamp()-interval '1 minute'))
        ))
    ORDER BY e.available_at, e.occurred_at, e.event_id
    LIMIT 1 FOR UPDATE SKIP LOCKED
)
UPDATE outbox_events AS o
SET lease_token=gen_random_uuid(), locked_until=clock_timestamp()+sqlc.arg(lease)::interval,
    attempts=o.attempts+1
FROM candidate c WHERE o.event_id=c.event_id
RETURNING o.*;

-- name: PublishEvent :execrows
UPDATE outbox_events SET published_at=clock_timestamp(), lease_token=NULL, locked_until=NULL, last_error=NULL
WHERE event_id=$1 AND lease_token=$2 AND locked_until>clock_timestamp();

-- name: FailEvent :execrows
UPDATE outbox_events
SET failed_at=CASE WHEN sqlc.arg(terminal)::boolean THEN clock_timestamp() END,
    available_at=clock_timestamp()+sqlc.arg(delay)::interval,
    lease_token=NULL, locked_until=NULL, last_error=sqlc.arg(reason)::text
WHERE event_id=sqlc.arg(event_id) AND lease_token=sqlc.arg(lease_token)
    AND locked_until>clock_timestamp();
