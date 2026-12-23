-- +goose Up
CREATE TABLE financial_forecasts (
    id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    as_of date NOT NULL,
    generated_at timestamptz NOT NULL,
    fingerprint bytea NOT NULL CHECK(octet_length(fingerprint)=32),
    inputs jsonb NOT NULL,
    snapshot jsonb NOT NULL CHECK(jsonb_typeof(snapshot)='object'),
    UNIQUE(owner_id,fingerprint)
);
CREATE INDEX financial_forecasts_history ON financial_forecasts(owner_id,generated_at DESC,id DESC);

-- +goose Down
DROP TABLE financial_forecasts;
