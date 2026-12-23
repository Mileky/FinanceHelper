-- name: GoalForecastDay :one
SELECT (sqlc.arg(at_time)::timestamptz AT TIME ZONE coalesce(u.timezone,'UTC'))::date AS today
FROM users u
WHERE u.id=sqlc.arg(owner_id)::uuid AND EXISTS (
    SELECT 1 FROM financial_goals g WHERE g.owner_id=u.id AND g.status IN ('ACTIVE','ACHIEVED')
);

-- name: GoalForecastStates :many
SELECT goal_id,revision,state FROM goal_forecast_states WHERE owner_id=$1;

-- name: SaveGoalForecastState :exec
INSERT INTO goal_forecast_states(owner_id,goal_id,revision,state) VALUES($1,$2,$3,$4)
ON CONFLICT (owner_id,goal_id) DO UPDATE SET revision=EXCLUDED.revision,state=EXCLUDED.state;
