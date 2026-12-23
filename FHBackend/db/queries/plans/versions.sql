-- name: LockPlanOwner :exec
SELECT id FROM users WHERE id=$1 FOR NO KEY UPDATE;

-- name: LatestPlan :one
SELECT details FROM plan_versions WHERE owner_id=$1 AND status='APPROVED' ORDER BY revision DESC LIMIT 1;

-- name: ApprovedRevision :one
SELECT coalesce(max(revision),0)::bigint FROM plan_versions WHERE owner_id=$1 AND status='APPROVED';

-- name: AppendPlan :execrows
INSERT INTO plan_versions (owner_id,id,parent_id,status,revision,details,created_at)
SELECT sqlc.arg(owner_id)::uuid, (j->>'id')::uuid,(j->'parameters'->>'parent_id')::uuid,
       j->>'status',(j->>'revision')::bigint,j,(j->>'created_at')::timestamptz
FROM (SELECT sqlc.arg(details)::jsonb AS j) v
WHERE j->>'status'<>'APPROVED' OR EXISTS (
    SELECT 1 FROM plan_versions p WHERE p.owner_id=sqlc.arg(owner_id) AND p.status='PROPOSED'
      AND p.id=(j->'parameters'->>'parent_id')::uuid AND p.revision=(j->>'revision')::bigint
      AND NOT EXISTS (SELECT FROM plan_cancellations c WHERE c.owner_id=p.owner_id AND c.proposal_id=p.id)
      AND p.details->'snapshot'=j->'snapshot' AND p.details->'result'=j->'result'
      AND (p.details->'parameters')-'parent_id'=(j->'parameters')-'parent_id'
);

-- name: RetireSavings :exec
UPDATE scheduled_occurrences SET superseded_at=clock_timestamp(),revision=revision+1
WHERE owner_id=sqlc.arg(owner_id) AND plan_id IS NOT NULL AND superseded_at IS NULL
    AND due_date>=sqlc.arg(month_start)::date;

-- name: ProjectSavings :exec
INSERT INTO scheduled_occurrences(owner_id,plan_id,kind,direction,name,timezone,due_date,amount_mode,
                                  planned_amount,goal_id,savings_id)
SELECT sqlc.arg(owner_id)::uuid,sqlc.arg(plan_id)::uuid,
       CASE WHEN s.goal_id IS NULL THEN 'SAVINGS' ELSE 'GOAL' END,
       'EXPENSE',s.name,sqlc.arg(zone)::text,s.due_date,'FIXED',s.amount,s.goal_id,
       CASE WHEN s.goal_id IS NULL THEN sqlc.arg(plan_id)::uuid END
FROM jsonb_to_recordset(sqlc.arg(items)::jsonb) s(goal_id uuid,name text,due_date date,amount numeric);

-- name: EmitApproval :exec
INSERT INTO outbox_events(event_type,aggregate_id,owner_id,correlation_id,payload)
VALUES ('planning.plan.approved',sqlc.arg(plan_id),sqlc.arg(owner_id),sqlc.arg(correlation_id),
        jsonb_build_object('revision',sqlc.arg(revision)::bigint));

-- name: FindPlan :one
SELECT CASE WHEN x.proposal_id IS NULL THEN p.details ELSE p.details || '{"status":"CANCELLED","stale":true}'::jsonb END::jsonb AS details
FROM plan_versions p LEFT JOIN plan_cancellations x ON x.owner_id=p.owner_id AND x.proposal_id=p.id
WHERE p.owner_id=$1 AND p.id=$2;

-- name: Plans :many
SELECT CASE WHEN x.proposal_id IS NULL THEN p.details ELSE p.details || '{"status":"CANCELLED","stale":true}'::jsonb END::jsonb AS details
FROM plan_versions p LEFT JOIN plan_cancellations x ON x.owner_id=p.owner_id AND x.proposal_id=p.id
WHERE p.owner_id=sqlc.arg(owner_id) AND (p.status='SCENARIO')=sqlc.arg(scenario)::boolean
  AND (sqlc.narg(cursor_id)::uuid IS NULL OR (p.created_at,p.id)<(
      SELECT c.created_at,c.id FROM plan_versions c WHERE c.owner_id=p.owner_id AND c.id=sqlc.narg(cursor_id)
      AND (c.status='SCENARIO')=sqlc.arg(scenario)::boolean))
ORDER BY p.created_at DESC,p.id DESC LIMIT sqlc.arg(max_rows);

-- name: AddAdvice :execrows
WITH inserted AS (
    INSERT INTO recommendations(owner_id,plan_id,fingerprint,details,created_at)
    VALUES (sqlc.arg(owner_id),sqlc.arg(plan_id),sqlc.arg(fingerprint),sqlc.arg(details),sqlc.arg(created_at))
    ON CONFLICT (owner_id,fingerprint) DO NOTHING RETURNING id
), matching AS (
    SELECT id FROM inserted
    UNION ALL
    SELECT a.id FROM recommendations a WHERE a.owner_id=sqlc.arg(owner_id) AND a.fingerprint=sqlc.arg(fingerprint)
)
INSERT INTO recommendation_plans(owner_id,recommendation_id,plan_id)
SELECT sqlc.arg(owner_id),m.id,sqlc.arg(plan_id) FROM matching m;

-- name: Advice :many
SELECT r.id,r.details,d.proposal_id,d.status,d.decided_at,
    coalesce((SELECT CASE WHEN p.revision=s.revision AND p.details->'snapshot'=s.details->'snapshot'
                              AND p.details->'parameters'->'options'=s.details->'parameters'->'options'
                          THEN s.id ELSE p.id END
              FROM recommendation_plans b JOIN plan_versions p ON p.owner_id=b.owner_id AND p.id=b.plan_id
              LEFT JOIN plan_versions approved ON approved.owner_id=p.owner_id
                  AND approved.parent_id=p.id AND approved.status='APPROVED'
              WHERE b.owner_id=r.owner_id AND b.recommendation_id=r.id
                  AND NOT EXISTS (SELECT FROM plan_cancellations c WHERE c.owner_id=p.owner_id AND c.proposal_id=p.id)
              ORDER BY p.revision DESC,(approved.id IS NOT NULL) DESC,p.created_at DESC,p.id DESC LIMIT 1),r.plan_id)::uuid AS bound_plan_id
FROM recommendations r LEFT JOIN recommendation_decisions d
ON d.owner_id=r.owner_id AND d.recommendation_id=r.id
JOIN plan_versions s ON s.owner_id=r.owner_id AND s.id=r.plan_id
WHERE r.owner_id=sqlc.arg(owner_id)
 AND (sqlc.narg(id)::uuid IS NULL OR r.id=sqlc.narg(id))
 AND (sqlc.narg(cursor_id)::uuid IS NULL OR (r.created_at,r.id)<(
     SELECT c.created_at,c.id FROM recommendations c WHERE c.owner_id=r.owner_id AND c.id=sqlc.narg(cursor_id)))
ORDER BY r.created_at DESC,r.id DESC LIMIT sqlc.arg(max_rows);

-- name: Decide :exec
INSERT INTO recommendation_decisions(owner_id,recommendation_id,status,proposal_id,decided_at)
VALUES ($1,$2,$3,$4,$5);

-- name: PlanDataPresent :one
SELECT (EXISTS (SELECT FROM plan_versions p WHERE p.owner_id=$1)
    OR EXISTS (SELECT FROM financial_forecasts f WHERE f.owner_id=$1)
    OR EXISTS (SELECT FROM recommendations a WHERE a.owner_id=$1)
    OR EXISTS (SELECT FROM recommendation_plans b WHERE b.owner_id=$1)
    OR EXISTS (SELECT FROM recommendation_decisions a WHERE a.owner_id=$1)
    OR EXISTS (SELECT FROM analytics_plan_approvals a WHERE a.owner_id=$1))::boolean AS present;
