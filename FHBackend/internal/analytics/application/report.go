package analytics

import (
	"FinanceHelperBackend/internal/finance/domain/money"
	"time"

	"FinanceHelperBackend/internal/analytics/actuals"
	"FinanceHelperBackend/internal/analytics/indicators"
)

type Query struct {
	From, To, Cursor string
	Limit            int
	Filter           actuals.Filter
}

type Freshness struct {
	Source            string     `json:"source"`
	SourceVersion     int64      `json:"source_version"`
	ProjectionVersion int64      `json:"projection_version"`
	Status            string     `json:"status"`
	Stale             bool       `json:"stale"`
	UpdatedAt         *time.Time `json:"updated_at"`
	AsOf              time.Time  `json:"as_of"`
}

type Month struct {
	Period    string         `json:"period"`
	Actual    actuals.Report `json:"actual"`
	Freshness Freshness      `json:"freshness"`
}

type KPIs struct {
	Period    string            `json:"period"`
	KPIs      indicators.Report `json:"kpis"`
	Freshness Freshness         `json:"freshness"`
}

type ExpenseInterval struct {
	Lower money.Money `json:"lower"`
	Upper money.Money `json:"upper"`
}

type Forecast struct {
	ExpenseInterval *ExpenseInterval `json:"expense_interval,omitempty"`
	Status          string           `json:"status"`
	Reason          string           `json:"reason,omitempty"`
	Version         string           `json:"version,omitempty"`
	Generated       *time.Time       `json:"generated_at,omitempty"`
	Income          *money.Money     `json:"income,omitempty"`
	Expenses        *money.Money     `json:"expenses,omitempty"`
	IncomeDelta     *money.Money     `json:"income_delta,omitempty"`
	ExpenseDelta    *money.Money     `json:"expense_delta,omitempty"`
}

type Accuracy struct {
	Period string `json:"period"`
	Forecast
}

type Overview struct {
	Month    Month             `json:"month"`
	KPIs     indicators.Report `json:"kpis"`
	Forecast Forecast          `json:"forecast"`
}
