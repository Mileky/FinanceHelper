-- +goose Up
CREATE TABLE system_categories (
    code text PRIMARY KEY CHECK (code ~ '^[A-Z][A-Z0-9_]{0,63}$'),
    kind text NOT NULL CHECK (kind IN ('INCOME', 'EXPENSE')),
    name text NOT NULL CHECK (btrim(name) <> ''),
    default_necessity boolean NOT NULL CHECK (kind = 'EXPENSE' OR NOT default_necessity),
    UNIQUE (code, kind),
    UNIQUE (kind, name)
);

INSERT INTO system_categories (code, kind, name, default_necessity) VALUES
    ('SALARY', 'INCOME', 'Зарплата', false),
    ('SCHOLARSHIP', 'INCOME', 'Стипендия', false),
    ('SIDE_JOB', 'INCOME', 'Подработка', false),
    ('FREELANCE', 'INCOME', 'Фриланс', false),
    ('INCOME_GIFTS', 'INCOME', 'Подарки', false),
    ('DEBT_RETURN', 'INCOME', 'Возврат долга', false),
    ('CASHBACK_BONUSES', 'INCOME', 'Кэшбэк и бонусы', false),
    ('SALES', 'INCOME', 'Продажа вещей', false),
    ('SOCIAL_BENEFITS', 'INCOME', 'Социальные выплаты', false),
    ('OTHER_INCOME', 'INCOME', 'Другое', false),
    ('HOUSING', 'EXPENSE', 'Жилье', true),
    ('UTILITIES', 'EXPENSE', 'Коммунальные услуги', true),
    ('GROCERIES', 'EXPENSE', 'Продукты', true),
    ('TRANSPORT', 'EXPENSE', 'Транспорт', true),
    ('COMMUNICATION', 'EXPENSE', 'Связь и интернет', true),
    ('HEALTH', 'EXPENSE', 'Здоровье', true),
    ('EDUCATION', 'EXPENSE', 'Образование', true),
    ('MANDATORY_PAYMENTS', 'EXPENSE', 'Обязательные платежи', true),
    ('HOUSEHOLD', 'EXPENSE', 'Бытовые товары', true),
    ('OTHER_REQUIRED', 'EXPENSE', 'Другое обязательное', true),
    ('CAFES', 'EXPENSE', 'Кафе и рестораны', false),
    ('ENTERTAINMENT', 'EXPENSE', 'Развлечения', false),
    ('SUBSCRIPTIONS', 'EXPENSE', 'Подписки', false),
    ('CLOTHING', 'EXPENSE', 'Одежда и аксессуары', false),
    ('HOBBIES', 'EXPENSE', 'Хобби', false),
    ('GIFTS', 'EXPENSE', 'Подарки', false),
    ('TRAVEL', 'EXPENSE', 'Путешествия', false),
    ('TAXI', 'EXPENSE', 'Такси и каршеринг', false),
    ('ELECTRONICS', 'EXPENSE', 'Техника и гаджеты', false),
    ('BEAUTY', 'EXPENSE', 'Красота и уход', false),
    ('OTHER_OPTIONAL', 'EXPENSE', 'Другое необязательное', false);

-- +goose StatementBegin
CREATE FUNCTION protect_system_categories() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'system categories are immutable' USING ERRCODE = '23514';
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER system_categories_immutable
    BEFORE INSERT OR UPDATE OR DELETE OR TRUNCATE ON system_categories
    FOR EACH STATEMENT EXECUTE FUNCTION protect_system_categories();

CREATE TABLE user_categories (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    name text NOT NULL CHECK (btrim(name) <> '' AND char_length(name) <= 100),
    kind text NOT NULL,
    system_category_code text NOT NULL,
    default_necessity boolean NOT NULL CHECK (kind = 'EXPENSE' OR NOT default_necessity),
    revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
    archived_at timestamptz,
    UNIQUE (owner_id, id),
    FOREIGN KEY (system_category_code, kind) REFERENCES system_categories(code, kind)
);

CREATE TABLE classification_rules (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    target_user_category_id uuid NOT NULL,
    merchant text NOT NULL DEFAULT '' CHECK (char_length(merchant) <= 200),
    description text NOT NULL DEFAULT '' CHECK (char_length(description) <= 1000),
    mcc text NOT NULL DEFAULT '' CHECK (mcc = '' OR (mcc ~ '^[0-9]{4}$' AND mcc <> '0000')),
    priority integer NOT NULL CHECK (priority BETWEEN 0 AND 1000000),
    enabled boolean NOT NULL DEFAULT true,
    revision bigint NOT NULL DEFAULT 1 CHECK (revision > 0),
    UNIQUE (owner_id, id),
    CHECK (btrim(merchant) <> '' OR btrim(description) <> '' OR mcc <> ''),
    FOREIGN KEY (owner_id, target_user_category_id) REFERENCES user_categories(owner_id, id) ON DELETE CASCADE
);
CREATE INDEX classification_rules_target_idx ON classification_rules(owner_id, target_user_category_id);

-- +goose Down
LOCK TABLE user_categories, classification_rules IN ACCESS EXCLUSIVE MODE;
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM user_categories) THEN
        RAISE EXCEPTION 'cannot remove categories with user data';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE classification_rules, user_categories, system_categories;
DROP FUNCTION protect_system_categories();
