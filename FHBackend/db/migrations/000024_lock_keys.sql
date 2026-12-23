-- +goose Up
-- +goose StatementBegin
CREATE FUNCTION reject_lock_key_update() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'immutable identity column' USING ERRCODE = '42501';
END
$$;
-- +goose StatementEnd

CREATE TRIGGER immutable_lock_key BEFORE UPDATE OF id ON users
    FOR EACH STATEMENT EXECUTE FUNCTION reject_lock_key_update();
CREATE TRIGGER immutable_lock_key BEFORE UPDATE OF id ON user_categories
    FOR EACH STATEMENT EXECUTE FUNCTION reject_lock_key_update();
CREATE TRIGGER immutable_lock_key BEFORE UPDATE OF id ON classification_rules
    FOR EACH STATEMENT EXECUTE FUNCTION reject_lock_key_update();

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (
        SELECT FROM pg_roles r
        CROSS JOIN (VALUES ('users'), ('user_categories'), ('classification_rules')) t(relation)
        WHERE r.rolname IN ('finance_worker','finance_scheduler')
          AND has_column_privilege(r.oid, ('public.' || t.relation)::regclass, 'id', 'UPDATE')
    ) THEN
        RAISE EXCEPTION 'revoke background UPDATE(id) grants before removing lock guards';
    END IF;
END
$$;
-- +goose StatementEnd
DROP TRIGGER immutable_lock_key ON classification_rules;
DROP TRIGGER immutable_lock_key ON user_categories;
DROP TRIGGER immutable_lock_key ON users;
DROP FUNCTION reject_lock_key_update();
