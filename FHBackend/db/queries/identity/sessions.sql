-- name: CreateSession :exec
INSERT INTO auth_sessions (id, user_id, refresh_token_hash, device_label, expires_at)
VALUES ($1, $2, $3, $4, $5);

-- name: RotateSession :one
UPDATE auth_sessions s
SET refresh_token_hash = sqlc.arg(new_hash),
    last_seen_at = clock_timestamp(),
    expires_at = clock_timestamp() + sqlc.arg(extend_by)::interval
FROM users u
WHERE s.refresh_token_hash = sqlc.arg(old_hash)
    AND s.revoked_at IS NULL AND s.expires_at > clock_timestamp()
    AND u.id = s.user_id AND u.status = 'active' AND u.email_verified_at IS NOT NULL
RETURNING s.id, s.user_id;

-- name: ActiveSession :one
SELECT s.id FROM auth_sessions s
JOIN users u ON u.id = s.user_id
WHERE s.user_id = $1 AND s.id = $2 AND u.status = 'active'
    AND u.email_verified_at IS NOT NULL
    AND s.revoked_at IS NULL AND s.expires_at > clock_timestamp();

-- name: LockSession :one
SELECT id FROM auth_sessions
WHERE user_id = $1 AND id = $2 AND revoked_at IS NULL AND expires_at > clock_timestamp()
FOR UPDATE;

-- name: ListSessions :many
SELECT id, device_label, created_at, expires_at FROM auth_sessions
WHERE user_id = sqlc.arg(user_id) AND revoked_at IS NULL AND expires_at > clock_timestamp()
    AND (created_at, id) < (sqlc.arg(before_time)::timestamptz, sqlc.arg(before_id)::uuid)
ORDER BY created_at DESC, id DESC
LIMIT (sqlc.arg(page_size)::integer + 1);

-- name: RevokeSession :execrows
UPDATE auth_sessions SET revoked_at = clock_timestamp()
WHERE user_id = $1 AND id = $2 AND revoked_at IS NULL AND expires_at > clock_timestamp();

-- name: RevokeSessions :exec
UPDATE auth_sessions SET revoked_at = clock_timestamp()
WHERE user_id = $1 AND revoked_at IS NULL
    AND (sqlc.narg(keep_id)::uuid IS NULL OR id <> sqlc.narg(keep_id)::uuid);
