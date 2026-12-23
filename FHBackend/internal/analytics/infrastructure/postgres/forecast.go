package analyticsdb

import (
	"context"
	"encoding/json"
	"errors"
	"time"

	"FinanceHelperBackend/internal/analytics/application"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/platform/postgres"
	"github.com/jackc/pgx/v5"
)

func (r *reader) SavedForecast(ctx context.Context, m analytics.Month) (analytics.Forecast, error) {
	unavailable := analytics.Forecast{Status: "UNAVAILABLE", Reason: "NO_FORECAST"}
	closed := m.Period < r.today.Format("2006-01")
	var raw []byte
	var generated, asOf time.Time
	var changed bool
	var method string
	err := r.tx.QueryRow(ctx, `SELECT f.generated_at,f.as_of,f.snapshot->>'method',item,
 (f.inputs->>'Ledger')::bigint IS DISTINCT FROM
 (SELECT coalesce(max(sequence),0) FROM ledger_transactions WHERE owner_id=$1)
 FROM financial_forecasts f CROSS JOIN LATERAL jsonb_array_elements(f.snapshot->'months') item
 WHERE f.owner_id=$1 AND f.as_of BETWEEN (to_date($2,'YYYY-MM')-interval '1 month')::date
   AND (to_date($2,'YYYY-MM')+interval '1 month - 1 day')::date AND item->>'month'=$2
 ORDER BY CASE WHEN $3::boolean THEN f.generated_at END, f.generated_at DESC,f.id DESC LIMIT 1`,
		postgres.UUID(r.owner), m.Period, closed).Scan(&generated, &asOf, &method, &raw, &changed)
	if errors.Is(err, pgx.ErrNoRows) {
		return unavailable, nil
	}
	if err != nil {
		return unavailable, err
	}
	var v struct {
		ExpenseInterval *analytics.ExpenseInterval `json:"expense_interval"`
		Income          money.Money                `json:"income"`
		Expenses        money.Money                `json:"expenses"`
		IncomeSource    string                     `json:"income_source"`
		ExpenseSource   string                     `json:"expense_source"`
	}
	if err = json.Unmarshal(raw, &v); err != nil {
		return unavailable, err
	}
	f := analytics.Forecast{Status: "AVAILABLE", Version: method, Generated: &generated}
	if v.IncomeSource != "INSUFFICIENT" {
		f.Income = &v.Income
	}
	if v.ExpenseSource != "INSUFFICIENT" {
		f.Expenses = &v.Expenses
		f.ExpenseInterval = v.ExpenseInterval
	}
	if f.Income == nil && f.Expenses == nil {
		return unavailable, nil
	}
	if closed {
		f.Status = "CLOSED"
		if f.Income != nil {
			d, err := m.Actual.Income.Sub(v.Income)
			if err != nil {
				return unavailable, err
			}
			f.IncomeDelta = &d
		}
		if f.Expenses != nil {
			d, err := m.Actual.Consumption.Sub(v.Expenses)
			if err != nil {
				return unavailable, err
			}
			f.ExpenseDelta = &d
		}
	} else if changed || !asOf.Equal(r.today) {
		f.Status = "STALE"
	}
	return f, nil
}
