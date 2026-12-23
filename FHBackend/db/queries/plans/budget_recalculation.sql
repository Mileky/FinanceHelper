-- name: BudgetPlanVariants :many
WITH candidates AS (
    SELECT DISTINCT ON ((p.details->'parameters')-'parent_id')
           p.id,p.details->'parameters' AS parameters,p.created_at
    FROM plan_versions p
    WHERE p.owner_id=sqlc.arg(owner_id)::uuid
        AND NOT EXISTS (SELECT FROM plan_cancellations x WHERE x.owner_id=p.owner_id AND x.proposal_id=p.id)
        AND ((p.status='APPROVED' AND p.revision=sqlc.arg(approved_revision)::bigint)
          OR (p.status IN ('DRAFT','PROPOSED','SCENARIO') AND p.revision=sqlc.arg(approved_revision)::bigint+1))
        AND p.details->'snapshot'->'input'->'months' @>
            jsonb_build_array(jsonb_build_object('month',sqlc.arg(budget_month)::text))
    ORDER BY (p.details->'parameters')-'parent_id',p.created_at DESC,p.id DESC
)
SELECT c.id,gen_random_uuid()::uuid AS proposal_id,c.parameters::jsonb AS parameters
FROM candidates c
ORDER BY c.created_at,c.id;
