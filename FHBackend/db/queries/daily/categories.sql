-- name: GetSystemCategory :one
SELECT * FROM system_categories WHERE code = $1;

-- name: ListSystemCategories :many
SELECT * FROM system_categories
WHERE code > sqlc.arg(after_code)::text
  AND (sqlc.arg(category_kind)::text = '' OR kind = sqlc.arg(category_kind))
ORDER BY code
LIMIT sqlc.arg(max_rows)::integer;

-- name: GetUserCategory :one
SELECT * FROM user_categories WHERE owner_id = $1 AND id = $2 FOR SHARE;

-- name: ListUserCategories :many
SELECT * FROM user_categories
WHERE owner_id = $1 AND id > sqlc.arg(after_id)::uuid
  AND (sqlc.arg(category_kind)::text = '' OR kind = sqlc.arg(category_kind))
  AND (sqlc.arg(include_archived)::boolean OR archived_at IS NULL)
ORDER BY id
LIMIT sqlc.arg(max_rows)::integer;

-- name: CreateUserCategory :one
INSERT INTO user_categories (owner_id, name, kind, system_category_code, default_necessity)
VALUES ($1, $2, $3, $4, $5)
RETURNING *;

-- name: UpdateUserCategory :one
UPDATE user_categories
SET name = $3, kind = $4, system_category_code = $5, default_necessity = $6,
    revision = revision + 1
WHERE owner_id = $1 AND id = $2 AND revision = $7 AND archived_at IS NULL
RETURNING *;

-- name: ArchiveUserCategory :one
UPDATE user_categories SET archived_at = clock_timestamp(), revision = revision + 1
WHERE owner_id = $1 AND id = $2 AND revision = $3 AND archived_at IS NULL
RETURNING *;

-- name: DisableCategoryRules :exec
UPDATE classification_rules SET enabled = false, revision = revision + 1
WHERE owner_id = $1 AND target_user_category_id = $2 AND enabled;

-- name: GetClassificationRule :one
SELECT * FROM classification_rules WHERE owner_id = $1 AND id = $2;

-- name: ListClassificationRules :many
SELECT r.* FROM classification_rules r
JOIN user_categories c ON (c.owner_id, c.id) = (r.owner_id, r.target_user_category_id)
WHERE r.owner_id = $1 AND r.id > sqlc.arg(after_id)::uuid
  AND (sqlc.arg(category_kind)::text = '' OR c.kind = sqlc.arg(category_kind))
ORDER BY r.id
LIMIT sqlc.arg(max_rows)::integer;

-- name: CreateClassificationRule :one
INSERT INTO classification_rules (owner_id, target_user_category_id, merchant, description, mcc, priority, enabled)
VALUES ($1, $2, $3, $4, $5, $6, $7)
RETURNING *;

-- name: UpdateClassificationRule :one
UPDATE classification_rules
SET target_user_category_id = $3, merchant = $4, description = $5, mcc = $6,
    priority = $7, enabled = $8, revision = revision + 1
WHERE owner_id = $1 AND id = $2 AND revision = $9
RETURNING *;

-- name: DisableClassificationRule :one
UPDATE classification_rules SET enabled = false, revision = revision + 1
WHERE owner_id = $1 AND id = $2 AND revision = $3
RETURNING *;

-- name: MatchingRules :many
SELECT r.* FROM classification_rules r
JOIN user_categories c ON (c.owner_id, c.id) = (r.owner_id, r.target_user_category_id)
WHERE r.owner_id = $1 AND c.kind = $2 AND c.archived_at IS NULL AND r.enabled
  AND (r.merchant = '' OR r.merchant = $3)
  AND (r.description = '' OR r.description = $4)
  AND (r.mcc = '' OR r.mcc = $5)
ORDER BY r.id
FOR SHARE OF c, r;
