-- name: LockOwner :exec
SELECT id FROM users WHERE id=$1 FOR NO KEY UPDATE;

-- name: RecentCount :one
SELECT count(*)::int FROM import_batches WHERE owner_id=$1 AND created_at>=clock_timestamp()-interval '1 minute';

-- name: SaveTemplate :execrows
INSERT INTO import_templates (owner_id,id,revision,deleted,details)
SELECT sqlc.arg(owner_id)::uuid,(j->>'id')::uuid,(j->>'revision')::bigint,(j->>'deleted')::boolean,j
FROM (SELECT sqlc.arg(doc)::jsonb AS j) src
ON CONFLICT(owner_id,id) DO UPDATE SET revision=excluded.revision,deleted=excluded.deleted,details=excluded.details
WHERE NOT import_templates.deleted AND import_templates.revision+1=excluded.revision;

-- name: Template :one
SELECT details FROM import_templates WHERE owner_id=$1 AND id=$2 AND NOT deleted;

-- name: Templates :many
SELECT details FROM import_templates WHERE owner_id=$1 AND NOT deleted AND id>sqlc.arg(after_id)::uuid
ORDER BY id LIMIT sqlc.arg(max_rows)::integer;

-- name: SaveBatch :execrows
INSERT INTO import_batches(owner_id,id,source_hash,template_id,status,revision,created_at,confirmed_at,details)
SELECT (j->>'owner_id')::uuid,(j->>'id')::uuid,j->>'source_hash',(j->'parameters'->>'template_id')::uuid,
       j->>'status',(j->>'revision')::bigint,(j->>'created_at')::timestamptz,(j->>'confirmed_at')::timestamptz,j
FROM (SELECT sqlc.arg(doc)::jsonb AS j) src
ON CONFLICT(owner_id,id) DO UPDATE SET status=excluded.status,revision=excluded.revision,
    confirmed_at=excluded.confirmed_at,details=excluded.details
WHERE import_batches.revision+1=excluded.revision;

-- name: Batch :one
SELECT details FROM import_batches WHERE owner_id=$1 AND id=$2 FOR UPDATE;

-- name: Batches :many
SELECT b.details FROM import_batches b
WHERE b.owner_id=sqlc.arg(owner_id) AND (sqlc.narg(cursor_id)::uuid IS NULL OR (b.created_at,b.id)<(
    SELECT c.created_at,c.id FROM import_batches c WHERE c.owner_id=b.owner_id AND c.id=sqlc.narg(cursor_id)))
ORDER BY b.created_at DESC,b.id DESC LIMIT sqlc.arg(max_rows)::integer;

-- name: Counts :one
SELECT jsonb_build_object('total',count(*),'ready',count(*) FILTER(WHERE status='READY'),
    'needs_review',count(*) FILTER(WHERE status='NEEDS_REVIEW'),'queued',count(*) FILTER(WHERE status='QUEUED'),
    'failed',count(*) FILTER(WHERE status='FAILED'),'created',count(*) FILTER(WHERE status='CREATED'),
    'linked',count(*) FILTER(WHERE status='LINKED'),'skipped',count(*) FILTER(WHERE status='SKIPPED'))::jsonb AS counts
FROM import_rows WHERE owner_id=$1 AND batch_id=$2;

-- name: SaveRows :execrows
INSERT INTO import_rows(owner_id,batch_id,line_no,action_version,status,group_no,details)
SELECT sqlc.arg(owner_id)::uuid,sqlc.arg(batch_id)::uuid,(x.item->'original'->>'number')::integer,
       (x.item->>'revision')::bigint,x.item->>'status',x.grp,x.item
FROM jsonb_to_recordset(sqlc.arg(rows_json)::jsonb) AS x(grp integer,item jsonb)
ON CONFLICT(owner_id,batch_id,line_no) DO UPDATE SET action_version=excluded.action_version,
    status=excluded.status,group_no=excluded.group_no,details=excluded.details;

-- name: Rows :many
SELECT details FROM import_rows WHERE owner_id=$1 AND batch_id=$2 AND line_no>sqlc.arg(after_no)::integer
 AND (sqlc.arg(filter)::text='' OR status=sqlc.arg(filter))
ORDER BY line_no LIMIT sqlc.arg(max_rows)::integer;

-- name: NextGroup :many
SELECT details FROM import_rows r WHERE r.owner_id=sqlc.arg(owner_id) AND r.batch_id=sqlc.arg(batch_id)
    AND r.status='QUEUED' AND r.group_no=(SELECT min(x.group_no) FROM import_rows x
       WHERE x.owner_id=sqlc.arg(owner_id) AND x.batch_id=sqlc.arg(batch_id) AND x.status='QUEUED')
ORDER BY r.line_no FOR UPDATE;

-- name: RecordFact :execrows
INSERT INTO import_references(owner_id,batch_id,line_no,account_id,card_id,external_id,source_hash,sheet,fact_id)
SELECT b.owner_id,b.id,r.line_no,
    CASE WHEN r.details->'decision'->>'card_id' IS NULL THEN (r.details->'decision'->>'account_id')::uuid END,
    (r.details->'decision'->>'card_id')::uuid,
    r.details->'original'->>'external_id',b.source_hash,coalesce(b.details->'parameters'->'options'->>'sheet',''),
    sqlc.arg(fact_id)::uuid
FROM import_batches b JOIN import_rows r ON r.owner_id=b.owner_id AND r.batch_id=b.id
WHERE b.owner_id=sqlc.arg(owner_id) AND b.id=sqlc.arg(batch_id) AND r.line_no=sqlc.arg(line_no) AND r.status='QUEUED'
ON CONFLICT DO NOTHING;

-- name: Enqueue :exec
WITH queued AS (
    INSERT INTO outbox_events(event_type,aggregate_id,owner_id,correlation_id,payload)
    VALUES (sqlc.arg(event_type),sqlc.arg(batch_id),sqlc.arg(owner_id),sqlc.arg(correlation_id),
        jsonb_build_object('revision',sqlc.arg(revision)::bigint))
    RETURNING event_id
)
INSERT INTO import_deliveries(owner_id,batch_id,revision,event_id)
SELECT sqlc.arg(owner_id),sqlc.arg(batch_id),sqlc.arg(revision),q.event_id
FROM queued q WHERE sqlc.arg(event_type)='imports.batch.confirmed'
ON CONFLICT (owner_id,batch_id) DO UPDATE SET revision=excluded.revision,
    event_id=excluded.event_id,phase='WAITING',changed_at=clock_timestamp();

-- name: DeliveryPhase :one
SELECT CASE WHEN d.phase='DEAD_LETTERED' THEN d.phase
    WHEN e.event_id IS NULL THEN 'SOURCE_UNAVAILABLE'
    WHEN e.failed_at IS NOT NULL THEN 'PUBLISH_FAILED'
    ELSE d.phase END::text AS phase
FROM import_deliveries d
LEFT JOIN outbox_events e ON e.owner_id=d.owner_id AND e.event_id=d.event_id
WHERE d.owner_id=$1 AND d.batch_id=$2 AND d.revision=$3;

-- name: Processable :one
SELECT EXISTS(SELECT FROM outbox_events e WHERE e.event_id=sqlc.arg(event_id)
 AND e.owner_id=sqlc.arg(owner_id) AND e.aggregate_id=sqlc.arg(batch_id) AND e.event_type=sqlc.arg(event_type)
 AND e.correlation_id=sqlc.arg(correlation_id) AND e.occurred_at=sqlc.arg(occurred_at) AND e.event_version=1
 AND e.payload=jsonb_build_object('revision',sqlc.arg(revision)::bigint)
 AND NOT EXISTS(SELECT FROM processed_inbox_events p WHERE p.consumer='imports' AND p.event_id=e.event_id))::boolean AS ok;

-- name: Remember :exec
INSERT INTO processed_inbox_events(consumer,event_id,owner_id)
SELECT 'imports',e.event_id,e.owner_id FROM outbox_events e WHERE e.event_id=$1 AND e.owner_id=$2
ON CONFLICT DO NOTHING;

-- name: DataPresent :one
SELECT (EXISTS (SELECT FROM import_templates v WHERE v.owner_id=$1)
    OR EXISTS (SELECT FROM import_batches v WHERE v.owner_id=$1)
    OR EXISTS (SELECT FROM import_rows v WHERE v.owner_id=$1)
    OR EXISTS (SELECT FROM import_references v WHERE v.owner_id=$1)
    OR EXISTS (SELECT FROM import_audit v WHERE v.owner_id=$1))::boolean AS present;
