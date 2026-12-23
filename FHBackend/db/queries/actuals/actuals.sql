-- name: Monthly :many
SELECT date_trunc('month',v.business_date::timestamp)::date AS year_month,
       grouping(v.system_code)::integer AS group_level,
       coalesce(v.system_code,'')::text AS system_code,v.user_category_id,
       coalesce((array_agg(v.label ORDER BY v.business_date DESC,v.id DESC))[1],'')::text AS label,
       coalesce(sum(v.amount) FILTER (WHERE v.kind='INCOME'),0)::numeric AS income,
       coalesce(sum(v.amount) FILTER (WHERE v.kind='EXPENSE'),0)::numeric AS expenses,
       coalesce(sum(v.amount) FILTER (WHERE v.kind='REFUND'),0)::numeric AS refunds,
       coalesce(sum(CASE WHEN v.kind='REFUND' THEN -v.amount ELSE v.amount END)
                FILTER (WHERE v.necessity),0)::numeric AS necessary,
       coalesce(sum(v.amount) FILTER (WHERE v.kind='TRANSFER' AND
           (sqlc.narg(account_id)::uuid IS NULL OR v.target_account_id=sqlc.narg(account_id))),0)::numeric AS transfer_in,
       coalesce(sum(v.amount) FILTER (WHERE v.kind='TRANSFER' AND
           (sqlc.narg(account_id)::uuid IS NULL OR v.account_id=sqlc.narg(account_id))),0)::numeric AS transfer_out,
       coalesce(sum(v.amount) FILTER (WHERE v.on_credit AND v.kind='EXPENSE'),0)::numeric AS credit_purchases,
       coalesce(sum(v.amount) FILTER (WHERE v.on_credit AND v.kind='REFUND'),0)::numeric AS credit_refunds,
       coalesce(sum(v.amount) FILTER (WHERE v.kind='PRINCIPAL'),0)::numeric AS principal,
       coalesce(sum(v.interest),0)::numeric AS interest,
       coalesce(sum(v.fees),0)::numeric AS fees,
       coalesce(sum(v.penalties),0)::numeric AS penalties
FROM analytics_actual_parts v
WHERE v.owner_id=sqlc.arg(owner_id)::uuid
    AND v.business_date>=sqlc.arg(month_start)::date AND v.business_date<sqlc.arg(month_end)::date
    AND (sqlc.narg(account_id)::uuid IS NULL OR v.account_id=sqlc.narg(account_id) OR v.target_account_id=sqlc.narg(account_id))
    AND (sqlc.narg(system_code)::text IS NULL OR v.system_code=sqlc.narg(system_code))
    AND (sqlc.narg(user_category_id)::uuid IS NULL OR v.user_category_id=sqlc.narg(user_category_id))
    AND (sqlc.narg(necessity)::boolean IS NULL OR v.necessity=sqlc.narg(necessity))
GROUP BY year_month, GROUPING SETS ((),(v.system_code,v.user_category_id))
HAVING grouping(v.system_code)=1 OR bool_or(v.kind IN ('EXPENSE','REFUND'))
ORDER BY year_month,group_level DESC,v.system_code,v.user_category_id NULLS FIRST;
