-- +goose Up
ALTER TABLE in_app_notifications
    DROP CONSTRAINT in_app_notifications_entity_type_check,
    DROP CONSTRAINT in_app_notifications_target_check,
    ADD CONSTRAINT in_app_notifications_entity_type_check CHECK
        (entity_type IN ('OCCURRENCE','GOAL','PLAN','BUDGET','ALLOCATION','ACCOUNT','DEBT_REDIRECT','GOAL_FORECAST')),
    ADD CONSTRAINT in_app_notifications_target_check CHECK
        (target ~ '^/(calendar/occurrences|goals|plans|budgets|reserve|accounts|debt-redirects)(/[0-9a-f-]+)?$');

CREATE INDEX ledger_transaction_effects ON ledger_transactions (posting_xid,owner_id);
DROP TRIGGER fund_confirm_reductions ON ledger_balances;

-- +goose StatementBegin
CREATE FUNCTION cash_balance_review() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    command_fingerprint text:=current_setting('finance.command_hash',true);
    action text:=nullif(current_setting('finance.manual_action',true),'');
    submitted text:=nullif(current_setting('finance.allocation_confirmation',true),'');
    confirmation text;
    reductions jsonb;
    claim_versions jsonb;
    negatives jsonb;
    hints jsonb;
    reviewed text:='finance.reviewed_'||replace(NEW.owner_id::text,'-','');
BEGIN
    IF current_setting(reviewed,true)='yes' OR NOT EXISTS (
        SELECT 1 FROM financial_accounts WHERE owner_id=NEW.owner_id AND ledger_account_id=NEW.ledger_account_id
    ) THEN
        RETURN NULL;
    END IF;
    PERFORM set_config(reviewed,'yes',true);
    IF action IS NOT NULL AND action <> 'account.create' THEN
        WITH changes AS (
            SELECT e.ledger_account_id, min(t.business_date) AS on_date,
                sum(CASE WHEN e.side='DEBIT' THEN e.amount ELSE -e.amount END) AS delta
            FROM ledger_transactions t JOIN ledger_entries e
                ON e.owner_id=t.owner_id AND e.ledger_transaction_id=t.id
            WHERE t.owner_id=NEW.owner_id AND t.posting_xid=pg_current_xact_id()
            GROUP BY e.ledger_account_id
        ), affected AS (
            SELECT a.id, a.name, c.delta, c.on_date, b.normal_balance AS balance
            FROM changes c JOIN financial_accounts a
                ON a.owner_id=NEW.owner_id AND a.ledger_account_id=c.ledger_account_id
            JOIN ledger_balances b ON b.owner_id=a.owner_id AND b.ledger_account_id=a.ledger_account_id
            WHERE c.delta<0 AND b.normal_balance<0
        )
        SELECT jsonb_agg(jsonb_build_object('account_id',id,'name',name,'before',(balance-delta)::text,
                    'change',delta::text,'after',balance::text) ORDER BY id),
               CASE WHEN action IN ('operation.create','transfer.create','calendar.confirm','debt.payment') THEN
                   (SELECT jsonb_agg(jsonb_build_object('account_id',a.id,'name',a.name,
                              'balance',b.normal_balance::text) ORDER BY a.name,a.id)
                    FROM financial_accounts a JOIN ledger_balances b
                      ON b.owner_id=a.owner_id AND b.ledger_account_id=a.ledger_account_id
                    WHERE a.owner_id=NEW.owner_id AND a.archived_at IS NULL
                      AND NOT EXISTS (SELECT 1 FROM changes c WHERE c.ledger_account_id=a.ledger_account_id)
                      AND a.opening_date<=(SELECT min(on_date) FROM affected)
                      AND b.normal_balance - coalesce((SELECT sum(f.allocated_amount) FROM fund_allocations f
                            WHERE f.owner_id=a.owner_id AND f.financial_account_id=a.id),0) >=
                          (SELECT -sum(delta) FROM affected))
               END
        INTO negatives,hints FROM affected;
    END IF;
    IF negatives IS NULL AND submitted IS NULL AND NOT EXISTS (
        SELECT 1 FROM fund_allocations WHERE owner_id=NEW.owner_id AND allocated_amount>0
    ) THEN
        RETURN NULL;
    END IF;
    PERFORM pg_advisory_xact_lock(hashtextextended(NEW.owner_id::text,6));
    WITH claims AS (
        SELECT f.financial_account_id AS account_id,f.id AS allocation_id,f.goal_id,
               f.allocated_amount AS amount,f.revision,f.created_at,b.normal_balance,
               b.version AS ledger_version,a.revision AS account_revision,
               coalesce(g.revision,r.revision) AS destination_revision,coalesce(g.priority,r.priority) AS priority
        FROM fund_allocations f
        JOIN financial_accounts a ON a.owner_id=f.owner_id AND a.id=f.financial_account_id
        JOIN ledger_balances b ON b.owner_id=a.owner_id AND b.ledger_account_id=a.ledger_account_id
        LEFT JOIN financial_goals g ON g.owner_id=f.owner_id AND g.id=f.goal_id
        LEFT JOIN reserve_settings r ON r.owner_id=f.owner_id AND f.goal_id IS NULL
        WHERE f.owner_id=NEW.owner_id AND f.allocated_amount>0
    ), ranked AS (
        SELECT c.*,
            sum(amount) OVER (PARTITION BY account_id)-greatest(normal_balance,0) AS deficit,
            sum(amount) OVER (PARTITION BY account_id ORDER BY priority DESC,(goal_id IS NULL),created_at,allocation_id
                ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) AS running
        FROM claims c
    ), affected AS (
        SELECT row_number() OVER (ORDER BY account_id,priority DESC,(goal_id IS NULL),created_at,allocation_id) AS position,
            jsonb_strip_nulls(jsonb_build_object(
                'account_id',account_id,'allocation_id',allocation_id,'goal_id',goal_id,
                'balance_after',normal_balance::text,'before',amount::text,
                'after',greatest(running-deficit,0)::numeric(18,2)::text
            )) AS detail,
            jsonb_build_array(revision,ledger_version,account_revision,destination_revision) AS versions
        FROM ranked WHERE running-amount<deficit
    )
    SELECT jsonb_agg(detail ORDER BY position), jsonb_agg(jsonb_build_array(detail,versions) ORDER BY position)
    INTO reductions,claim_versions FROM affected;
    IF reductions IS NULL AND negatives IS NULL THEN
        IF submitted IS NOT NULL AND action IS NOT NULL THEN
            RAISE EXCEPTION 'Cash review changed' USING ERRCODE='PFA02';
        END IF;
        RETURN NULL;
    END IF;
    confirmation:=encode(sha256(convert_to(jsonb_build_array(NEW.owner_id,command_fingerprint,
        claim_versions,negatives)::text,'UTF8')),'hex');
    IF nullif(command_fingerprint,'') IS NULL OR submitted IS DISTINCT FROM confirmation THEN
        RAISE EXCEPTION 'Review cash and savings effects' USING ERRCODE='PFA01',
            DETAIL=jsonb_strip_nulls(jsonb_build_object('confirmation_token',confirmation,'reductions',reductions,
                'negative_balances',negatives,'alternative_accounts',hints))::text;
    END IF;
    UPDATE fund_allocations f SET allocated_amount=(x.value->>'after')::numeric,revision=f.revision+1
    FROM jsonb_array_elements(reductions) x
    WHERE f.owner_id=NEW.owner_id AND f.id=(x.value->>'allocation_id')::uuid;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE CONSTRAINT TRIGGER cash_balance_review AFTER UPDATE ON ledger_balances
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (OLD.normal_balance>NEW.normal_balance)
    EXECUTE FUNCTION cash_balance_review();

-- +goose StatementBegin
CREATE FUNCTION cash_balance_notice() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    account record;
BEGIN
    SELECT a.id,a.owner_id,a.name,b.normal_balance INTO account FROM financial_accounts a JOIN ledger_balances b
       ON a.owner_id=b.owner_id AND a.ledger_account_id=b.ledger_account_id
    WHERE a.owner_id=NEW.owner_id AND a.ledger_account_id=NEW.ledger_account_id;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;
    IF account.normal_balance>=0 THEN
        UPDATE in_app_notifications SET closed_at=clock_timestamp()
        WHERE owner_id=account.owner_id AND entity_type='ACCOUNT' AND entity_id=account.id
          AND kind='NEGATIVE_BALANCE' AND closed_at IS NULL;
    ELSIF NOT EXISTS (SELECT 1 FROM notification_settings WHERE owner_id=account.owner_id
        AND channels->'DEFICIT'->'in_app'='false'::jsonb) THEN
        INSERT INTO in_app_notifications(owner_id,category,kind,entity_type,entity_id,detail,target,message)
        VALUES(account.owner_id,'DEFICIT','NEGATIVE_BALANCE','ACCOUNT',account.id,'','/accounts/'||account.id,
            'Отрицательный остаток на счёте «'||account.name||'». Проверьте операции по счёту.')
        ON CONFLICT (owner_id,category,entity_type,entity_id,detail) WHERE closed_at IS NULL DO NOTHING;
    END IF;
    RETURN NULL;
END;
$$;
-- +goose StatementEnd
CREATE CONSTRAINT TRIGGER cash_balance_notice AFTER UPDATE ON ledger_balances
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (NEW.normal_balance<0 OR OLD.normal_balance<0)
    EXECUTE FUNCTION cash_balance_notice();

-- +goose Down
ALTER TABLE in_app_notifications
    DROP CONSTRAINT in_app_notifications_entity_type_check,
    DROP CONSTRAINT in_app_notifications_target_check,
    ADD CONSTRAINT in_app_notifications_entity_type_check CHECK
        (entity_type IN ('OCCURRENCE','GOAL','PLAN','BUDGET','ALLOCATION')),
    ADD CONSTRAINT in_app_notifications_target_check CHECK
        (target ~ '^/(calendar/occurrences|goals|plans|budgets|reserve)(/[0-9a-f-]+)?$');
DROP TRIGGER cash_balance_notice ON ledger_balances;
DROP FUNCTION cash_balance_notice();
DROP TRIGGER cash_balance_review ON ledger_balances;
DROP FUNCTION cash_balance_review();
DROP INDEX ledger_transaction_effects;
CREATE CONSTRAINT TRIGGER fund_confirm_reductions AFTER UPDATE ON ledger_balances
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW WHEN (OLD.normal_balance>NEW.normal_balance)
    EXECUTE FUNCTION fund_confirm_reductions();
