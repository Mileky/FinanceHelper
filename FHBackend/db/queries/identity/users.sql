-- name: CreateUser :one
INSERT INTO users (email, password_hash)
VALUES ($1, $2)
ON CONFLICT (email) DO NOTHING
RETURNING id;

-- name: UserForSession :one
SELECT u.* FROM users u
JOIN auth_sessions s ON s.user_id = u.id
WHERE s.user_id = sqlc.arg(user_id) AND s.id = sqlc.arg(session_id)
    AND u.status = 'active' AND u.email_verified_at IS NOT NULL
    AND s.revoked_at IS NULL AND s.expires_at > clock_timestamp();

-- name: UserByEmail :one
SELECT * FROM users WHERE email = $1 AND status = 'active';

-- name: LockUserForTokenIssue :one
SELECT id FROM users
WHERE email = $1 AND status = 'active'
    AND (email_verified_at IS NOT NULL) = sqlc.arg(verified)::boolean
FOR UPDATE;

-- name: ReplaceOneTimeToken :exec
INSERT INTO auth_one_time_tokens (user_id, type, token_hash, expires_at)
VALUES (sqlc.arg(user_id), sqlc.arg(purpose), sqlc.arg(token_hash),
    LEAST(sqlc.arg(expires_at)::timestamptz, now() + CASE sqlc.arg(purpose)::text
        WHEN 'verify_email' THEN interval '24 hours'
        WHEN 'reset_password' THEN interval '30 minutes'
    END))
ON CONFLICT (user_id, type) DO UPDATE SET
    token_hash = EXCLUDED.token_hash,
    expires_at = EXCLUDED.expires_at,
    created_at = EXCLUDED.created_at,
    used_at = NULL;

-- name: LockTokenOwner :one
SELECT u.id FROM users u
JOIN auth_one_time_tokens t ON t.user_id = u.id
WHERE t.token_hash = $1 AND t.type = $2 AND u.status = 'active'
    AND (u.email_verified_at IS NOT NULL) = (t.type = 'reset_password')
FOR UPDATE OF u;

-- name: ConsumeOneTimeToken :execrows
UPDATE auth_one_time_tokens SET used_at = clock_timestamp()
WHERE user_id = $1 AND type = $2 AND token_hash = $3
    AND used_at IS NULL AND expires_at > clock_timestamp();

-- name: MarkEmailVerified :exec
UPDATE users SET email_verified_at = clock_timestamp(), version = version + 1
WHERE id = $1;

-- name: LockVerifiedUser :one
SELECT id, email, password_hash, version FROM users
WHERE id = $1 AND status = 'active' AND email_verified_at IS NOT NULL
FOR UPDATE;

-- name: SetPassword :exec
UPDATE users SET password_hash = $2, version = version + 1 WHERE id = $1;

-- name: InvalidateReset :exec
UPDATE auth_one_time_tokens SET used_at = clock_timestamp()
WHERE user_id = $1 AND type = 'reset_password' AND used_at IS NULL;
