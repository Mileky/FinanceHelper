SET LOCAL search_path = pg_catalog, public;
DO $guard$
BEGIN
    IF (SELECT count(*) FROM pg_trigger
        WHERE tgname='immutable_lock_key' AND tgenabled IN ('O','A')
          AND tgfoid='public.reject_lock_key_update()'::regprocedure
          AND tgrelid IN ('public.users'::regclass, 'public.user_categories'::regclass,
                          'public.classification_rules'::regclass)) <> 3 THEN
        RAISE EXCEPTION 'Missing immutable lock keys, run migration 24 before applying grants';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_trigger
        WHERE tgname='calendar_last_release' AND tgenabled IN ('O','A')
          AND tgfoid=to_regprocedure('public.calendar_last_release()')
          AND tgrelid='public.scheduled_occurrences'::regclass) THEN
        RAISE EXCEPTION 'Missing calendar release trigger, run migration 25 before applying grants';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_trigger
        WHERE tgname='debt_statement_minimum' AND tgenabled IN ('O','A')
          AND tgfoid=to_regprocedure('public.debt_statement_minimum()')
          AND tgrelid='public.scheduled_occurrences'::regclass) THEN
        RAISE EXCEPTION 'Missing statement matching trigger, run migration 30 before applying grants';
    END IF;
    IF (SELECT count(*) FROM pg_trigger WHERE tgrelid='public.ledger_balances'::regclass
        AND tgname IN ('cash_balance_review','cash_balance_notice') AND tgenabled IN ('O','A')) <> 2 THEN
        RAISE EXCEPTION 'Missing cash confirmation triggers, run migration 40 before applying grants';
    END IF;
    IF to_regclass('public.notification_deadline_clocks') IS NULL
       OR to_regclass('public.scheduler_hourly_jobs') IS NULL
       OR to_regclass('public.daily_reconciliation_runs') IS NULL
       OR to_regclass('public.daily_reconciliation_months') IS NULL THEN
        RAISE EXCEPTION 'Missing background job tables, run migrations through 28 before applying grants';
    END IF;
END
$guard$;
REVOKE ALL ON ALL TABLES IN SCHEMA public
    FROM PUBLIC, finance_api, finance_worker, finance_scheduler, finance_outbox, finance_backup;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public
    FROM PUBLIC, finance_api, finance_worker, finance_scheduler, finance_outbox, finance_backup;

ALTER DEFAULT PRIVILEGES FOR ROLE finance_migrator REVOKE EXECUTE ON FUNCTIONS FROM PUBLIC;
DO $acl$
DECLARE
    routine regprocedure;
BEGIN
    FOR routine IN
        SELECT p.oid::regprocedure
        FROM pg_proc p
        WHERE p.pronamespace = 'public'::regnamespace
          AND NOT EXISTS (
              SELECT 1 FROM pg_depend d
              WHERE d.classid = 'pg_proc'::regclass AND d.objid = p.oid AND d.deptype = 'e'
          )
    LOOP
        EXECUTE format('REVOKE ALL ON ROUTINE %s FROM PUBLIC, finance_api, finance_worker,
                        finance_scheduler, finance_outbox, finance_backup', routine);
    END LOOP;
END
$acl$;

GRANT SELECT ON ALL TABLES IN SCHEMA public TO finance_backup;
GRANT SELECT ON ALL SEQUENCES IN SCHEMA public TO finance_backup;

GRANT SELECT, INSERT (email, password_hash, email_verified_at),
    UPDATE (display_name, region_code, timezone, version, email, email_verified_at, password_hash),
    DELETE ON users TO finance_api;
GRANT SELECT, INSERT, UPDATE (refresh_token_hash, last_seen_at, expires_at, revoked_at), DELETE
    ON auth_sessions TO finance_api;
GRANT SELECT, INSERT, UPDATE (token_hash, expires_at, created_at, used_at)
    ON auth_one_time_tokens TO finance_api;
GRANT SELECT, INSERT, DELETE ON auth_email_changes TO finance_api;

GRANT SELECT (id), UPDATE (id) ON users TO finance_scheduler, finance_worker;
GRANT SELECT (status, timezone, email_verified_at) ON users TO finance_worker;

GRANT SELECT, INSERT ON ledger_accounts, ledger_transactions, ledger_entries,
    ledger_commands, ledger_audit, ledger_outbox TO finance_api, finance_worker;
GRANT UPDATE (id) ON ledger_transactions TO finance_api, finance_worker;
GRANT SELECT, INSERT (owner_id, ledger_account_id),
    UPDATE (normal_balance, last_ledger_sequence, version)
    ON ledger_balances TO finance_api, finance_worker;
GRANT SELECT ON async_ledger_source, async_operation_source TO finance_api, finance_worker;
GRANT SELECT, INSERT ON daily_commands, daily_outbox, operation_revisions,
    operation_allocations TO finance_api, finance_worker;
GRANT SELECT, INSERT, UPDATE (account_id, target_account_id, business_date, amount,
    description, merchant, mcc, ledger_transaction_id, revision, deleted_at)
    ON financial_operations TO finance_api, finance_worker;
GRANT SELECT, INSERT, UPDATE (name, kind, archived_at, revision) ON financial_accounts TO finance_api;
GRANT SELECT, UPDATE (opening_date, opening_balance, revision) ON financial_accounts TO finance_worker;
GRANT SELECT ON system_categories, user_categories, classification_rules TO finance_api, finance_worker;
GRANT INSERT, UPDATE (name, kind, system_category_code, default_necessity, archived_at, revision)
    ON user_categories TO finance_api;
GRANT INSERT, UPDATE (target_user_category_id, merchant, description, mcc, priority, enabled, revision)
    ON classification_rules TO finance_api;
GRANT UPDATE (id) ON user_categories, classification_rules TO finance_worker;

GRANT SELECT, INSERT ON recurrence_rules TO finance_api;
GRANT SELECT ON recurrence_rules TO finance_scheduler, finance_worker;
GRANT SELECT, INSERT, UPDATE (paid_amount, superseded_at, revision)
    ON scheduled_occurrences TO finance_api, finance_worker;
GRANT UPDATE (status_override) ON scheduled_occurrences TO finance_api, finance_worker;
GRANT UPDATE (planned_amount) ON scheduled_occurrences TO finance_api;
GRANT SELECT, INSERT, UPDATE (released_at) ON occurrence_matches TO finance_api, finance_worker;
GRANT SELECT, UPDATE (revision, closed) ON debts TO finance_api, finance_worker;
GRANT INSERT ON debts TO finance_api;
GRANT SELECT, INSERT ON debt_facts, debt_terms_versions, debt_schedule_installments
    TO finance_api, finance_worker;
GRANT SELECT, INSERT ON debt_scenarios, debt_payment_reversals TO finance_api;
GRANT SELECT, INSERT ON debt_redirects, debt_redirect_decisions, debt_plan_applications, plan_cancellations TO finance_api;
GRANT SELECT, INSERT, UPDATE (state, revision) ON goal_forecast_states TO finance_api, finance_worker;
GRANT SELECT ON budget_version_details, debt_consumption TO finance_worker;
GRANT SELECT ON debt_payment_reversals TO finance_worker;
GRANT SELECT, INSERT ON debt_card_parts TO finance_api, finance_worker;
GRANT SELECT ON active_debt_facts TO finance_api, finance_worker;
GRANT SELECT ON debt_consumption, debt_operation_details TO finance_api;

GRANT SELECT ON monthly_budgets, budget_versions, budget_version_details, combined_consumption
    TO finance_api, finance_scheduler;
GRANT INSERT ON monthly_budgets, budget_versions TO finance_api;
GRANT SELECT, INSERT ON category_budget_limits TO finance_api;
GRANT SELECT, INSERT, UPDATE (revision, levels, checked_at)
    ON budget_thresholds TO finance_api, finance_scheduler;
GRANT SELECT, INSERT ON scheduler_slots TO finance_scheduler;
GRANT SELECT, INSERT (owner_id, recurrence_rule_id, rule_version, kind, direction, name,
    timezone, due_date, amount_mode, planned_amount, account_id, system_code, user_category_id),
    UPDATE (id) ON scheduled_occurrences TO finance_scheduler;
GRANT SELECT (owner_id, lead_days) ON notification_settings TO finance_scheduler;
GRANT SELECT (event_type, aggregate_id) ON outbox_events TO finance_scheduler;

GRANT SELECT, UPDATE (revision, status) ON financial_goals TO finance_api, finance_worker;
GRANT INSERT, UPDATE (name, target_amount, target_date, priority) ON financial_goals TO finance_api;
GRANT SELECT, UPDATE (revision) ON reserve_settings TO finance_api, finance_worker;
GRANT INSERT, UPDATE (enabled, months_target, custom_target_amount, essential_monthly, priority)
    ON reserve_settings TO finance_api;
GRANT SELECT, UPDATE (allocated_amount, revision) ON fund_allocations TO finance_api, finance_worker;
GRANT INSERT ON fund_allocations TO finance_api;
GRANT SELECT, INSERT ON fund_allocation_revisions, fund_audit TO finance_api, finance_worker;
GRANT SELECT, INSERT ON financial_forecasts TO finance_api;
GRANT SELECT, INSERT ON plan_versions, recommendations, recommendation_decisions, recommendation_plans TO finance_api;
GRANT SELECT ON plan_versions TO finance_worker;

GRANT SELECT, INSERT, UPDATE (revision, deleted, details) ON import_templates TO finance_api;
GRANT SELECT, INSERT, UPDATE (status, revision, confirmed_at, details)
    ON import_batches TO finance_api, finance_worker;
GRANT SELECT, INSERT, UPDATE (revision, event_id, phase, changed_at)
    ON import_deliveries TO finance_api, finance_worker;
GRANT SELECT (event_id, failed_at) ON outbox_events TO finance_api;
GRANT SELECT, INSERT, UPDATE (action_version, status, group_no, details)
    ON import_rows TO finance_api, finance_worker;
GRANT INSERT ON import_audit TO finance_api, finance_worker;
GRANT SELECT ON import_references TO finance_api, finance_worker;
GRANT INSERT ON import_references, account_opening_revisions TO finance_worker;

GRANT SELECT ON notification_settings TO finance_api, finance_worker;
GRANT SELECT, INSERT, UPDATE (evaluated_at) ON notification_deadline_clocks TO finance_api, finance_worker;
GRANT INSERT, UPDATE (revision, lead_days, channels) ON notification_settings TO finance_api;
GRANT SELECT, INSERT, UPDATE (closed_at) ON in_app_notifications TO finance_api, finance_worker;
GRANT UPDATE (read_at) ON in_app_notifications TO finance_api;
GRANT SELECT, INSERT, UPDATE (platform, revoked_at) ON push_devices TO finance_api;
GRANT SELECT (owner_id, id, revoked_at), UPDATE (revoked_at) ON push_devices TO finance_worker;
GRANT INSERT ON push_delivery_attempts TO finance_api, finance_worker;
GRANT SELECT, UPDATE (state, processed_at) ON push_delivery_attempts TO finance_worker;
GRANT SELECT ON monthly_budgets, budget_thresholds TO finance_worker;
GRANT SELECT (owner_id, budget_id, revision, system_code, user_category_id, label)
    ON category_budget_limits TO finance_worker;

GRANT SELECT ON analytics_actual_parts TO finance_api, finance_worker;
GRANT SELECT, INSERT (owner_id, year_month), UPDATE (source_version, failed, refresh_until)
    ON analytics_months TO finance_api, finance_worker;
GRANT INSERT (projection_version, snapshot, refreshed_at), UPDATE (projection_version, snapshot, refreshed_at)
    ON analytics_months TO finance_worker;
GRANT SELECT ON analytics_source_months, scheduler_slots TO finance_worker;
GRANT INSERT ON analytics_reconciliations, analytics_ledger_facts, analytics_debt_payments,
    analytics_plan_approvals, scheduler_occurrences, processed_inbox_events TO finance_worker;
GRANT SELECT (job, slot, event_id) ON scheduler_occurrences TO finance_worker;
GRANT SELECT, INSERT, UPDATE (attempts, last_attempt_at, last_error, completed_at)
    ON daily_reconciliation_runs TO finance_worker;
GRANT SELECT, INSERT, UPDATE (attempts, last_error, completed_at)
    ON daily_reconciliation_months TO finance_worker;
GRANT SELECT, INSERT, UPDATE (attempts, last_attempt_at, last_error, completed_at)
    ON scheduler_hourly_jobs TO finance_scheduler;
GRANT SELECT (slot_id, kind, attempts, last_attempt_at, completed_at, last_error)
    ON scheduler_hourly_jobs TO finance_outbox;
GRANT SELECT (completed_at, last_error, attempts) ON scheduler_hourly_jobs TO finance_worker;
GRANT SELECT (event_id, attempts, completed_at, last_error) ON daily_reconciliation_runs TO finance_outbox;
GRANT SELECT (completed_at, last_error) ON daily_reconciliation_months TO finance_outbox;
GRANT SELECT (owner_id) ON daily_reconciliation_months, scheduler_hourly_jobs TO finance_api;
GRANT SELECT, INSERT, UPDATE (revision, business_date, kind, amount, active, event_id)
    ON analytics_operations TO finance_worker;

GRANT INSERT (event_type, aggregate_id, owner_id, correlation_id, occurred_at, payload)
    ON outbox_events TO finance_api, finance_worker;
GRANT INSERT (event_type, aggregate_id, owner_id, correlation_id, payload)
    ON outbox_events TO finance_scheduler;
GRANT SELECT ON outbox_events TO finance_worker, finance_outbox;
GRANT UPDATE (lease_token, locked_until, attempts, published_at, last_error, failed_at, available_at)
    ON outbox_events TO finance_outbox;
GRANT SELECT, INSERT, UPDATE (count, duration_ms, last_seen_at)
    ON async_delivery_stats TO finance_worker, finance_outbox;
GRANT SELECT (consumer, event_id) ON processed_inbox_events TO finance_worker, finance_outbox;
GRANT SELECT (completed_at) ON async_replay_audit TO finance_outbox;
GRANT SELECT (source_version, projection_version, failed, refresh_until) ON analytics_months TO finance_outbox;
GRANT SELECT (status) ON import_rows TO finance_outbox;
GRANT SELECT (state) ON push_delivery_attempts TO finance_outbox;
GRANT SELECT (id, completed_at, event_id, requested_at, action, queue), INSERT, UPDATE (completed_at)
    ON async_replay_audit TO finance_worker;
GRANT UPDATE (failed_at, last_error, attempts, available_at) ON outbox_events TO finance_worker;

GRANT SELECT (owner_id) ON import_audit, account_opening_revisions, outbox_events,
    processed_inbox_events, analytics_operations, analytics_ledger_facts, analytics_debt_payments,
    analytics_plan_approvals, analytics_reconciliations TO finance_api;

GRANT SELECT ON model_registry TO finance_api, finance_worker;
GRANT INSERT, SELECT ON ml_forecast_jobs TO finance_api;
GRANT SELECT, UPDATE(attempts, status, response, finished_at) ON ml_forecast_jobs TO finance_worker;
GRANT SELECT (owner_id, id, inputs, as_of) ON financial_forecasts TO finance_worker;
