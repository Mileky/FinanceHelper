-- +goose Up
ALTER TABLE users ADD COLUMN display_name text NOT NULL DEFAULT '';

CREATE TABLE auth_email_changes (
    user_id uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    new_email citext NOT NULL CHECK (btrim(new_email::text) <> ''),
    token_hash bytea NOT NULL UNIQUE CHECK (octet_length(token_hash) = 32),
    created_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL,
    CHECK (expires_at > created_at AND expires_at <= created_at + interval '24 hours')
);

-- +goose Down
LOCK TABLE users, auth_email_changes IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM users WHERE display_name <> '')
        OR EXISTS (SELECT 1 FROM auth_email_changes) THEN
        RAISE EXCEPTION 'Cannot remove Identity profile fields with saved names or pending email changes';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE auth_email_changes;
ALTER TABLE users DROP COLUMN display_name;
