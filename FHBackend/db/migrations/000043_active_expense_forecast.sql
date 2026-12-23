-- +goose Up
UPDATE model_registry SET status='ACTIVE'
 WHERE task='expense_forecast' AND version='expense-calendar-v2.1'
 AND schema_version='expense-total-v1' AND status='STAGING'
 AND artifact_sha256='cd29cec47c75de714289335ca0db8811fcc7f514aad32759b67221f1581e6dd4'
 AND NOT EXISTS (SELECT FROM model_registry WHERE task='expense_forecast' AND status='ACTIVE');

-- +goose Down
UPDATE model_registry SET status='STAGING'
 WHERE task='expense_forecast' AND version='expense-calendar-v2.1' AND status='ACTIVE';
