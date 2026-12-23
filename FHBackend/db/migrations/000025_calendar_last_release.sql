-- +goose Up
-- +goose StatementBegin
CREATE FUNCTION calendar_last_release() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    r recurrence_rules%ROWTYPE;
    month_offset integer;
BEGIN
    SELECT * INTO r FROM recurrence_rules
    WHERE owner_id=NEW.owner_id AND id=NEW.recurrence_rule_id
      AND version>NEW.rule_version AND effective_from<=NEW.due_date
    ORDER BY version DESC LIMIT 1;
    IF NOT FOUND THEN
        RETURN NULL;
    END IF;

    IF r.status='CANCELLED' THEN
        UPDATE scheduled_occurrences SET status_override='CANCELLED'
        WHERE owner_id=NEW.owner_id AND id=NEW.id;
        RETURN NULL;
    END IF;
    UPDATE scheduled_occurrences SET superseded_at=clock_timestamp()
    WHERE owner_id=NEW.owner_id AND id=NEW.id;
    IF r.status<>'ACTIVE' OR NEW.due_date<r.start_date OR NEW.due_date>r.end_date THEN
        RETURN NULL;
    END IF;

    IF NEW.due_date>greatest(r.start_date,
        ((clock_timestamp() AT TIME ZONE r.timezone)::date + interval '1 year')::date) THEN
        RETURN NULL;
    END IF;
    IF r.frequency IN ('DAY','WEEK') THEN
        IF (NEW.due_date-r.start_date) %
            (r.interval_count::bigint * CASE r.frequency WHEN 'WEEK' THEN 7 ELSE 1 END) <> 0 THEN
            RETURN NULL;
        END IF;
    ELSE
        month_offset := (extract(year FROM NEW.due_date)-extract(year FROM r.start_date))*12
                        + extract(month FROM NEW.due_date)-extract(month FROM r.start_date);
        IF month_offset % (r.interval_count::bigint * CASE r.frequency WHEN 'YEAR' THEN 12 ELSE 1 END) <> 0
            OR (r.start_date + make_interval(months => month_offset))::date <> NEW.due_date THEN
            RETURN NULL;
        END IF;
    END IF;

    INSERT INTO scheduled_occurrences(owner_id, recurrence_rule_id, rule_version, kind, direction, name,
        timezone, due_date, amount_mode, planned_amount, account_id, system_code, user_category_id)
    VALUES (r.owner_id, r.id, r.version, 'RECURRING', r.direction, r.name, r.timezone, NEW.due_date,
        r.amount_mode, r.amount, r.account_id, r.system_code, r.user_category_id);
    RETURN NULL;
END;
$$;
-- +goose StatementEnd

CREATE TRIGGER calendar_last_release AFTER UPDATE OF paid_amount ON scheduled_occurrences
    FOR EACH ROW WHEN (NEW.kind='RECURRING' AND NEW.paid_amount=0
        AND NEW.status_override IS NULL AND NEW.superseded_at IS NULL)
    EXECUTE FUNCTION calendar_last_release();

UPDATE scheduled_occurrences o SET paid_amount=0, revision=revision+1
WHERE o.kind='RECURRING' AND o.paid_amount=0 AND o.status_override IS NULL AND o.superseded_at IS NULL
  AND EXISTS (SELECT 1 FROM occurrence_matches m WHERE m.owner_id=o.owner_id
              AND m.occurrence_id=o.id AND m.released_at IS NOT NULL)
  AND EXISTS (SELECT 1 FROM recurrence_rules r WHERE r.owner_id=o.owner_id AND r.id=o.recurrence_rule_id
              AND r.version>o.rule_version AND r.effective_from<=o.due_date);

-- +goose Down
DROP TRIGGER calendar_last_release ON scheduled_occurrences;
DROP FUNCTION calendar_last_release();
