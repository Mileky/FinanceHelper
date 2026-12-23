-- name: RegisterPushDevice :one
INSERT INTO push_devices(owner_id,platform,token_hash)
VALUES (sqlc.arg(owner_id),sqlc.arg(platform),sqlc.arg(token_hash))
ON CONFLICT (owner_id,token_hash) WHERE revoked_at IS NULL
DO UPDATE SET platform=EXCLUDED.platform
RETURNING id,platform,created_at;

-- name: RevokePushDevice :execrows
UPDATE push_devices SET revoked_at=COALESCE(revoked_at,clock_timestamp())
WHERE owner_id=sqlc.arg(owner_id) AND id=sqlc.arg(id);

-- name: QueuePush :exec
INSERT INTO push_delivery_attempts(owner_id,notification_id,device_id,attempt)
SELECT d.owner_id,n.id,d.id,1
FROM push_devices d
JOIN in_app_notifications n ON n.owner_id=d.owner_id
JOIN notification_settings s ON s.owner_id=n.owner_id
WHERE d.owner_id=sqlc.arg(owner_id)::uuid AND n.id=sqlc.arg(notification_id)::uuid
  AND d.revoked_at IS NULL AND n.closed_at IS NULL AND n.read_at IS NULL
  AND s.channels->n.category->'push'='true'::jsonb
ON CONFLICT DO NOTHING;

-- name: LockPushAttempt :one
SELECT a.owner_id,a.notification_id,a.device_id,a.attempt,
    (d.revoked_at IS NULL AND n.closed_at IS NULL AND n.read_at IS NULL
        AND u.status='active' AND COALESCE(s.channels->n.category->'push'='true'::jsonb,false))::boolean AS eligible
FROM push_delivery_attempts a
JOIN push_devices d ON d.owner_id=a.owner_id AND d.id=a.device_id
JOIN in_app_notifications n ON n.owner_id=a.owner_id AND n.id=a.notification_id
JOIN users u ON u.id=a.owner_id
LEFT JOIN notification_settings s ON s.owner_id=a.owner_id
WHERE a.state='PENDING' AND a.available_at<=statement_timestamp()
ORDER BY a.available_at,a.notification_id,a.device_id
LIMIT 1 FOR UPDATE OF a SKIP LOCKED;

-- name: FinishPushAttempt :exec
WITH finished AS (
    UPDATE push_delivery_attempts AS job
    SET state=sqlc.arg(state)::text,processed_at=clock_timestamp()
    WHERE job.owner_id=sqlc.arg(owner_id) AND job.notification_id=sqlc.arg(notification_id)
      AND job.device_id=sqlc.arg(device_id) AND job.attempt=sqlc.arg(attempt) AND job.state='PENDING'
    RETURNING job.owner_id,job.notification_id,job.device_id,job.attempt,job.state,job.processed_at
)
INSERT INTO push_delivery_attempts(owner_id,notification_id,device_id,attempt,available_at)
SELECT f.owner_id,f.notification_id,f.device_id,f.attempt+1,f.processed_at+sqlc.arg(delay)::interval
FROM finished f WHERE f.state='RETRY';
