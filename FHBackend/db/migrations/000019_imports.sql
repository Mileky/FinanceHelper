-- +goose Up
ALTER TABLE async_delivery_stats DROP CONSTRAINT async_delivery_stats_component_check,
 ADD CHECK(component IN ('outbox','analytics','scheduler','imports'));
ALTER TABLE async_replay_audit DROP CONSTRAINT async_replay_audit_queue_check,
 ADD CHECK(queue IN ('outbox','analytics','scheduler','imports'));
CREATE TABLE import_templates (
    id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    revision bigint NOT NULL CHECK (revision>0),
    deleted boolean NOT NULL,
    details jsonb NOT NULL,
    UNIQUE (owner_id,id)
);
CREATE UNIQUE INDEX import_template_names ON import_templates(owner_id, lower(details->>'name')) WHERE NOT deleted;

CREATE TABLE import_batches (
    id uuid PRIMARY KEY,
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    source_hash text NOT NULL CHECK (source_hash ~ '^[0-9a-f]{64}$'),
    template_id uuid,
    status text NOT NULL CHECK (status IN ('PREVIEW','PROCESSING','COMPLETED','PARTIAL','CANCELLED')),
    revision bigint NOT NULL CHECK (revision>0),
    created_at timestamptz NOT NULL,
    confirmed_at timestamptz,
    details jsonb NOT NULL,
    UNIQUE(owner_id,id),
    FOREIGN KEY(owner_id,template_id) REFERENCES import_templates(owner_id,id),
    CHECK(status NOT IN ('PROCESSING','COMPLETED','PARTIAL') OR confirmed_at IS NOT NULL)
);
ALTER TABLE account_opening_revisions ADD CONSTRAINT opening_batch_fk
    FOREIGN KEY(owner_id,batch_id) REFERENCES import_batches(owner_id,id);
CREATE INDEX imports_history ON import_batches(owner_id,created_at DESC,id DESC);

CREATE TABLE import_rows (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    batch_id uuid NOT NULL,
    line_no integer NOT NULL CHECK(line_no>0),
    action_version bigint NOT NULL CHECK(action_version>0),
    status text NOT NULL CHECK(status IN ('READY','NEEDS_REVIEW','QUEUED','SKIPPED','CREATED','LINKED','FAILED')),
    group_no integer NOT NULL CHECK(group_no>=0),
    details jsonb NOT NULL,
    PRIMARY KEY(owner_id,batch_id,line_no),
    FOREIGN KEY(owner_id,batch_id) REFERENCES import_batches(owner_id,id),
    CHECK((details->'original'->>'number')::integer=line_no),
    CHECK(status NOT IN ('CREATED','LINKED') OR details ? 'fact_id')
);
CREATE INDEX import_work ON import_rows(owner_id,batch_id,group_no,line_no) WHERE status='QUEUED';
CREATE INDEX import_status ON import_rows(owner_id,batch_id,status,line_no);

CREATE TABLE import_references (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    batch_id uuid NOT NULL,
    line_no integer NOT NULL,
    account_id uuid NOT NULL,
    external_id text,
    source_hash text NOT NULL,
    sheet text NOT NULL,
    fact_id uuid NOT NULL,
    PRIMARY KEY(owner_id,batch_id,line_no),
    FOREIGN KEY(owner_id,batch_id,line_no) REFERENCES import_rows(owner_id,batch_id,line_no),
    FOREIGN KEY(owner_id,account_id) REFERENCES financial_accounts(owner_id,id),
    UNIQUE(owner_id,source_hash,sheet,line_no)
);
CREATE UNIQUE INDEX import_external ON import_references(owner_id,account_id,external_id) WHERE external_id IS NOT NULL;
CREATE INDEX import_linked_fact ON import_references(owner_id,batch_id,fact_id);
-- +goose StatementBegin
CREATE FUNCTION import_check_payment() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF EXISTS (SELECT FROM import_references WHERE owner_id=NEW.owner_id
        AND account_id=NEW.account_id AND external_id=NEW.external_id) THEN
        RAISE EXCEPTION 'Payment external ID already imported' USING ERRCODE='23505';
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER import_check_payment AFTER INSERT ON debt_facts FOR EACH ROW
    WHEN (NEW.kind='PAYMENT' AND NEW.external_id IS NOT NULL) EXECUTE FUNCTION import_check_payment();
CREATE TRIGGER import_ref_immutable BEFORE UPDATE OR DELETE ON import_references
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();

CREATE TABLE import_audit (
    owner_id uuid NOT NULL REFERENCES users(id) ON DELETE CASCADE,
    batch_id uuid NOT NULL,
    line_no integer NOT NULL,
    revision bigint NOT NULL,
    status text NOT NULL,
    decision jsonb NOT NULL,
    changed_at timestamptz NOT NULL DEFAULT clock_timestamp(),
    PRIMARY KEY(owner_id,batch_id,line_no,revision,status),
    FOREIGN KEY(owner_id,batch_id) REFERENCES import_batches(owner_id,id)
);
CREATE TRIGGER import_audit_immutable BEFORE UPDATE OR DELETE ON import_audit
    FOR EACH ROW EXECUTE FUNCTION ledger_guard();

-- +goose StatementBegin
CREATE FUNCTION import_record_transition() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF TG_TABLE_NAME='import_rows' THEN
        IF TG_OP='UPDATE' AND (OLD.status IN ('CREATED','LINKED','SKIPPED')
           OR NEW.details->'original' IS DISTINCT FROM OLD.details->'original'
           OR NEW.action_version<OLD.action_version
           OR (OLD.status='QUEUED' AND NEW.status NOT IN ('CREATED','LINKED','SKIPPED','FAILED','NEEDS_REVIEW'))) THEN
            RAISE EXCEPTION 'Invalid import transition' USING ERRCODE='23514';
        END IF;
        INSERT INTO import_audit(owner_id,batch_id,line_no,revision,status,decision)
        VALUES(NEW.owner_id,NEW.batch_id,NEW.line_no,NEW.action_version,NEW.status,
               jsonb_strip_nulls(jsonb_build_object('decision',(NEW.details->'decision')-'allocation_confirmation',
                 'fact_id',NEW.details->'fact_id','error',NEW.details->'error',
                 'category_source',NEW.details->'category_source','model_version',NEW.details->'model_version')));
    ELSE
        IF TG_OP='UPDATE' AND (OLD.status IN ('COMPLETED','CANCELLED') OR NEW.revision<>OLD.revision+1
           OR OLD.source_hash<>NEW.source_hash OR OLD.owner_id<>NEW.owner_id
           OR (OLD.status='PROCESSING' AND NEW.status NOT IN ('CANCELLED','COMPLETED','PARTIAL'))) THEN
            RAISE EXCEPTION 'Invalid batch transition' USING ERRCODE='23514';
        END IF;
        INSERT INTO import_audit(owner_id,batch_id,line_no,revision,status,decision)
        VALUES(NEW.owner_id,NEW.id,0,NEW.revision,NEW.status,NEW.details);
    END IF;
    RETURN NEW;
END;
$$;
-- +goose StatementEnd
CREATE TRIGGER import_row_history AFTER INSERT OR UPDATE ON import_rows
    FOR EACH ROW EXECUTE FUNCTION import_record_transition();
CREATE TRIGGER import_batch_history AFTER INSERT OR UPDATE ON import_batches
    FOR EACH ROW EXECUTE FUNCTION import_record_transition();

-- +goose Down
ALTER TABLE async_delivery_stats DROP CONSTRAINT async_delivery_stats_component_check,
 ADD CHECK(component IN ('outbox','analytics','scheduler'));
ALTER TABLE async_replay_audit DROP CONSTRAINT async_replay_audit_queue_check,
 ADD CHECK(queue IN ('outbox','analytics','scheduler'));
-- +goose StatementBegin
DO $$
BEGIN
    IF EXISTS (SELECT FROM import_templates) OR EXISTS (SELECT FROM import_batches) THEN
        RAISE EXCEPTION 'Cannot remove imports with history';
    END IF;
END;
$$;
-- +goose StatementEnd
ALTER TABLE account_opening_revisions DROP CONSTRAINT opening_batch_fk;
DROP TRIGGER import_check_payment ON debt_facts;
DROP FUNCTION import_check_payment();
DROP TABLE import_references,import_audit,import_rows,import_batches,import_templates;
DROP FUNCTION import_record_transition();
