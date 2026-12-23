-- +goose Up
CREATE TABLE notification_deadline_clocks (
    owner_id uuid PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
    evaluated_at timestamptz NOT NULL
);

-- +goose Down
DROP TABLE notification_deadline_clocks;
