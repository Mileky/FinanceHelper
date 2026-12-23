-- name: CheckReadiness :one
SELECT (to_regtype('citext') IS NOT NULL
    AND to_regclass('public.users') IS NOT NULL
    AND to_regclass('public.financial_forecasts') IS NOT NULL
    AND to_regclass('public.auth_sessions') IS NOT NULL
    AND to_regclass('public.auth_one_time_tokens') IS NOT NULL
    AND to_regclass('public.auth_email_changes') IS NOT NULL
    AND to_regclass('public.ledger_accounts') IS NOT NULL
    AND to_regclass('public.ledger_transactions') IS NOT NULL
    AND to_regclass('public.ledger_entries') IS NOT NULL
    AND to_regclass('public.ledger_balances') IS NOT NULL
    AND to_regclass('public.ledger_commands') IS NOT NULL
    AND to_regclass('public.ledger_audit') IS NOT NULL
    AND to_regclass('public.ledger_outbox') IS NOT NULL
    AND to_regclass('public.system_categories') IS NOT NULL
    AND to_regclass('public.user_categories') IS NOT NULL
    AND to_regclass('public.classification_rules') IS NOT NULL
    AND to_regclass('public.financial_accounts') IS NOT NULL
    AND to_regclass('public.financial_operations') IS NOT NULL
    AND to_regclass('public.operation_revisions') IS NOT NULL
    AND to_regclass('public.operation_allocations') IS NOT NULL
    AND to_regclass('public.daily_outbox') IS NOT NULL
    AND to_regclass('public.daily_commands') IS NOT NULL
    AND to_regclass('public.outbox_events') IS NOT NULL
    AND to_regclass('public.notification_deadline_clocks') IS NOT NULL
    AND to_regclass('public.scheduler_hourly_jobs') IS NOT NULL
    AND to_regclass('public.daily_reconciliation_runs') IS NOT NULL
    AND to_regclass('public.daily_reconciliation_months') IS NOT NULL
    AND to_regclass('public.recurrence_rules') IS NOT NULL
    AND to_regclass('public.scheduled_occurrences') IS NOT NULL
    AND to_regclass('public.occurrence_matches') IS NOT NULL
    AND EXISTS (SELECT 1 FROM pg_catalog.pg_trigger
        WHERE tgrelid=to_regclass('public.scheduled_occurrences')
          AND tgname='calendar_last_release' AND tgenabled IN ('O','A'))
    AND to_regclass('public.monthly_budgets') IS NOT NULL
    AND to_regclass('public.budget_versions') IS NOT NULL
    AND to_regclass('public.category_budget_limits') IS NOT NULL
    AND to_regclass('public.budget_thresholds') IS NOT NULL
    AND to_regclass('public.budget_consumption') IS NOT NULL
    AND to_regclass('public.budget_version_details') IS NOT NULL
    AND to_regclass('public.debts') IS NOT NULL
    AND to_regclass('public.debt_terms_versions') IS NOT NULL
    AND to_regclass('public.debt_schedule_installments') IS NOT NULL
    AND to_regclass('public.debt_facts') IS NOT NULL
    AND to_regclass('public.debt_payment_reversals') IS NOT NULL
    AND to_regclass('public.active_debt_facts') IS NOT NULL
    AND to_regclass('public.debt_card_parts') IS NOT NULL
    AND to_regclass('public.import_card_external') IS NOT NULL
    AND EXISTS (SELECT 1 FROM pg_catalog.pg_trigger
        WHERE tgrelid=to_regclass('public.scheduled_occurrences')
          AND tgname='debt_statement_minimum' AND tgenabled IN ('O','A')
          AND tgfoid=to_regprocedure('public.debt_statement_minimum()'))
    AND to_regclass('public.goal_forecast_states') IS NOT NULL
    AND to_regclass('public.debt_redirects') IS NOT NULL
    AND to_regclass('public.debt_redirect_decisions') IS NOT NULL
    AND to_regclass('public.debt_plan_applications') IS NOT NULL
    AND to_regclass('public.plan_cancellations') IS NOT NULL
    AND EXISTS (SELECT 1 FROM pg_catalog.pg_trigger
        WHERE tgrelid=to_regclass('public.ledger_balances')
          AND tgname='cash_balance_review' AND tgenabled IN ('O','A'))
    AND to_regclass('public.debt_scenarios') IS NOT NULL
    AND to_regclass('public.combined_consumption') IS NOT NULL
    AND to_regclass('public.debt_operation_details') IS NOT NULL
    AND to_regclass('public.analytics_debt_payments') IS NOT NULL
    AND to_regclass('public.financial_goals') IS NOT NULL
    AND to_regclass('public.reserve_settings') IS NOT NULL
    AND to_regclass('public.fund_allocations') IS NOT NULL
    AND to_regclass('public.fund_allocation_revisions') IS NOT NULL
    AND to_regclass('public.fund_audit') IS NOT NULL
    AND to_regclass('public.plan_versions') IS NOT NULL
    AND to_regclass('public.recommendations') IS NOT NULL
    AND to_regclass('public.recommendation_plans') IS NOT NULL
    AND to_regclass('public.recommendation_decisions') IS NOT NULL
    AND to_regclass('public.analytics_plan_approvals') IS NOT NULL
    AND to_regclass('public.import_templates') IS NOT NULL
    AND to_regclass('public.import_batches') IS NOT NULL
    AND to_regclass('public.import_deliveries') IS NOT NULL
    AND to_regclass('public.import_rows') IS NOT NULL
    AND to_regclass('public.import_references') IS NOT NULL
    AND to_regclass('public.import_audit') IS NOT NULL
    AND to_regclass('public.account_opening_revisions') IS NOT NULL
    AND to_regclass('public.analytics_months') IS NOT NULL
    AND to_regclass('public.analytics_reconciliations') IS NOT NULL
    AND to_regclass('public.in_app_notifications') IS NOT NULL
    AND to_regclass('public.notification_settings') IS NOT NULL
    AND to_regclass('public.push_devices') IS NOT NULL
    AND to_regclass('public.push_delivery_attempts') IS NOT NULL
    AND (SELECT count(*) FROM pg_catalog.pg_trigger
         WHERE tgname='immutable_lock_key' AND tgenabled IN ('O','A')
           AND tgrelid IN (to_regclass('public.users'), to_regclass('public.user_categories'),
                           to_regclass('public.classification_rules'))) = 3
    AND EXISTS (
        SELECT 1 FROM pg_catalog.pg_attribute
        WHERE attrelid = to_regclass('public.users')
            AND attname = 'display_name' AND NOT attisdropped
    ))::boolean AS ready;
