-- +goose Up
CREATE TABLE recommendation_plans (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    recommendation_id uuid NOT NULL,
    plan_id uuid NOT NULL,
    PRIMARY KEY (owner_id,recommendation_id,plan_id),
    FOREIGN KEY (owner_id,recommendation_id) REFERENCES recommendations(owner_id,id),
    FOREIGN KEY (owner_id,plan_id) REFERENCES plan_versions(owner_id,id)
);
CREATE INDEX recommendation_by_proposal ON recommendation_plans(owner_id,plan_id);
CREATE TRIGGER recommendation_plans_immutable BEFORE UPDATE OR DELETE ON recommendation_plans
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();
CREATE TRIGGER recommendation_plans_truncate BEFORE TRUNCATE ON recommendation_plans
    FOR EACH STATEMENT EXECUTE FUNCTION ledger_guard();

-- +goose Down
-- +goose StatementBegin
DO $$
BEGIN
    LOCK TABLE recommendations, recommendation_plans IN ACCESS EXCLUSIVE MODE;
    IF EXISTS (SELECT FROM recommendation_plans b
        JOIN recommendations r ON r.owner_id=b.owner_id AND r.id=b.recommendation_id
        WHERE b.plan_id<>r.plan_id OR r.details->>'reason'='DEBT_BURDEN_CHANGED') THEN
        RAISE EXCEPTION 'Previous version cannot preserve repeated recommendation bindings or burden changes';
    END IF;
END;
$$;
-- +goose StatementEnd
DROP TABLE recommendation_plans;
