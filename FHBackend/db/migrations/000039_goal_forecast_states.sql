-- +goose Up
CREATE TABLE goal_forecast_states (
    owner_id uuid NOT NULL,
    goal_id uuid NOT NULL,
    revision bigint NOT NULL CHECK (revision > 0),
    state jsonb NOT NULL CHECK (jsonb_typeof(state) = 'object'),
    PRIMARY KEY (owner_id, goal_id),
    FOREIGN KEY (owner_id, goal_id) REFERENCES financial_goals(owner_id, id) ON DELETE CASCADE
);

-- +goose Down
DROP TABLE goal_forecast_states;
