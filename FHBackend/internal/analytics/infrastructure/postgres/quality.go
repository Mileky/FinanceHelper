package analyticsdb

import (
	"context"
	"encoding/json"
	"slices"
	"time"

	"github.com/jackc/pgx/v5/pgxpool"

	"FinanceHelperBackend/internal/analytics/application"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/intelligence/forecast"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

const qualitySQL = `
WITH candidates AS (
 SELECT f.id,f.owner_id,f.generated_at,step,
   (date_trunc('month',f.as_of::timestamp)+step*interval '1 month')::date AS target,
   date_trunc('month',timezone(coalesce(nullif(u.timezone,''),'UTC'),$1::timestamptz))::date AS current_month
 FROM financial_forecasts f JOIN users u ON u.id=f.owner_id
 CROSS JOIN generate_series(0,1) step
 WHERE u.status='active' AND f.as_of>=($1::timestamptz AT TIME ZONE 'UTC')::date-430
   AND (step=1 OR f.as_of+1 < date_trunc('month',f.as_of::timestamp)+interval '1 month')
   AND f.snapshot->'months'->step->>'month'=to_char(f.as_of+step*interval '1 month','YYYY-MM')
), first_runs AS MATERIALIZED (
 SELECT DISTINCT ON(owner_id,target,step) owner_id,id,target,step FROM candidates
 WHERE target<current_month AND target>=current_month-interval '12 months'
 ORDER BY owner_id,target,step,generated_at,id
), actuals AS (
 SELECT k.owner_id,k.target,
   coalesce(sum(CASE WHEN p.kind='REFUND' THEN -p.amount ELSE p.amount END),0.00) AS actual
 FROM (SELECT DISTINCT owner_id,target FROM first_runs) k
 LEFT JOIN analytics_actual_parts p ON p.owner_id=k.owner_id AND p.business_date>=k.target
   AND p.business_date<k.target+interval '1 month' AND p.kind IN ('EXPENSE','REFUND')
 GROUP BY k.owner_id,k.target
)
SELECT k.step, (a.actual*100)::bigint, f.snapshot->'months'->k.step,
 CASE WHEN f.inputs->'Prediction' IS NOT NULL THEN f.inputs END
FROM first_runs k JOIN actuals a USING (owner_id,target)
JOIN financial_forecasts f ON f.owner_id=k.owner_id AND f.id=k.id
ORDER BY k.target,k.step,k.id`

func ForecastQuality(ctx context.Context, pool *pgxpool.Pool, at time.Time) (analytics.QualityReport, error) {
	var stats analytics.QualityStats
	rows, err := pool.Query(ctx, qualitySQL, at)
	if err != nil {
		return analytics.QualityReport{}, err
	}
	defer rows.Close()
	for rows.Next() {
		var i int
		var actualKopecks int64
		var raw, inputs []byte
		if err := rows.Scan(&i, &actualKopecks, &raw, &inputs); err != nil {
			return analytics.QualityReport{}, err
		}
		actual, err := money.FromKopecks(actualKopecks)
		if err != nil {
			return analytics.QualityReport{}, err
		}
		var m plans.Estimate
		if err := json.Unmarshal(raw, &m); err != nil {
			return analytics.QualityReport{}, err
		}
		v := analytics.Observation{Month: m.Month, Horizon: []string{"current", "next"}[i], Method: "local", Actual: actual}
		if m.ExpenseSource != "" && m.ExpenseSource != "INSUFFICIENT" {
			v.Estimate = &m.Expenses
		}
		if inputs != nil {
			if err := attachComparison(&v, inputs, i); err != nil {
				return analytics.QualityReport{}, err
			}
		}
		if b := m.ExpenseInterval; b != nil {
			v.Interval = &analytics.ExpenseInterval{Lower: b.Lower, Upper: b.Upper}
		}
		stats.Add(v)
	}
	if err := rows.Err(); err != nil {
		return analytics.QualityReport{}, err
	}
	return stats.Report(at), nil
}

func attachComparison(v *analytics.Observation, inputs []byte, i int) error {
	var frozen struct {
		Data       plancalc.Input
		History    []plans.Flow
		Prediction struct {
			LocalMonths []string
			Forecasts   []forecast.Estimate
		}
	}
	if err := json.Unmarshal(inputs, &frozen); err != nil {
		return err
	}
	v.Method = "model"
	offers := []forecast.Estimate{}
	if slices.Contains(frozen.Prediction.LocalMonths, v.Month) {
		v.Method = "selected_local"
		offers = frozen.Prediction.Forecasts
		if len(offers) == 0 {
			return nil
		}
	}
	other, err := plans.ReplayOutlook(frozen.Data, frozen.History, offers)
	if err != nil {
		return nil
	}
	row := other.Months[i]
	if row.Month == v.Month && row.ExpenseSource != "INSUFFICIENT" {
		v.Alternative = &row.Expenses
	}
	return nil
}
