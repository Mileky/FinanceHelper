-- name: UpdateProfile :one
UPDATE users
SET display_name = COALESCE(sqlc.narg(name)::text, display_name),
    region_code = NULLIF(COALESCE(sqlc.narg(region)::text, region_code), ''),
    timezone = NULLIF(COALESCE(sqlc.narg(zone)::text, timezone), ''),
    version = version + 1
WHERE id = sqlc.arg(user_id) AND version = sqlc.arg(expected_revision)
RETURNING *;

-- name: CancelEmailChange :exec
DELETE FROM auth_email_changes WHERE user_id = $1;

-- name: ProposeEmailChange :execrows
INSERT INTO auth_email_changes (user_id, new_email, token_hash, expires_at)
SELECT sqlc.arg(user_id)::uuid, sqlc.arg(new_email)::citext, sqlc.arg(token_hash)::bytea,
       LEAST(sqlc.arg(expires_at)::timestamptz, now() + interval '24 hours')
WHERE NOT EXISTS (SELECT 1 FROM users WHERE email = sqlc.arg(new_email)::citext);

-- name: ConsumeEmailChange :one
DELETE FROM auth_email_changes
WHERE user_id = $1 AND token_hash = $2 AND expires_at > clock_timestamp()
RETURNING new_email;

-- name: SetVerifiedEmail :one
UPDATE users SET email = $2, email_verified_at = clock_timestamp(), version = version + 1
WHERE id = $1
RETURNING *;

-- name: DeleteAccount :execrows
DELETE FROM users WHERE id = $1 AND version = $2;

-- name: IdentityDataPresent :one
SELECT (EXISTS (SELECT 1 FROM users u WHERE u.id = $1)
    OR EXISTS (SELECT 1 FROM auth_sessions s WHERE s.user_id = $1)
    OR EXISTS (SELECT 1 FROM auth_one_time_tokens t WHERE t.user_id = $1)
    OR EXISTS (SELECT 1 FROM auth_email_changes c WHERE c.user_id = $1))::boolean AS present;
