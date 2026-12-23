-- +goose Up
ALTER TABLE debt_redirects ADD CONSTRAINT debt_redirects_user_fk
    FOREIGN KEY (owner_id) REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE debt_plan_applications ADD CONSTRAINT debt_plan_applications_user_fk
    FOREIGN KEY (owner_id) REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE debt_redirect_decisions ADD CONSTRAINT debt_redirect_decisions_user_fk
    FOREIGN KEY (owner_id) REFERENCES users(id) ON DELETE CASCADE;
ALTER TABLE plan_cancellations ADD CONSTRAINT plan_cancellations_user_fk
    FOREIGN KEY (owner_id) REFERENCES users(id) ON DELETE CASCADE;

-- +goose Down
ALTER TABLE plan_cancellations DROP CONSTRAINT plan_cancellations_user_fk;
ALTER TABLE debt_redirect_decisions DROP CONSTRAINT debt_redirect_decisions_user_fk;
ALTER TABLE debt_plan_applications DROP CONSTRAINT debt_plan_applications_user_fk;
ALTER TABLE debt_redirects DROP CONSTRAINT debt_redirects_user_fk;
