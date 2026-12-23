-- +goose Up
CREATE INDEX debt_scenarios_page ON debt_scenarios(owner_id, created_at DESC, id DESC);

-- +goose Down
DROP INDEX debt_scenarios_page;
