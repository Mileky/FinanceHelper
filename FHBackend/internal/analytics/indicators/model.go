package indicators

import (
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/budgets"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

type Report struct {
	Month          string   `json:"month"`
	AsOf           string   `json:"as_of"`
	LedgerSequence int64    `json:"ledger_sequence"`
	Position       Position `json:"position"`
	CashFlow       Flow     `json:"cash_flow"`
	DebtBurden     Burden   `json:"debt_burden"`
	Coverage       Coverage `json:"coverage"`
	Budget         Budget   `json:"budget"`
	Goals          []Goal   `json:"goals"`
	DeficitRisk    Risk     `json:"deficit_risk"`
	Warnings       []string `json:"warnings"`
}

type Position struct {
	Scope       string       `json:"scope"`
	Assets      money.Money  `json:"assets"`
	Liabilities money.Money  `json:"liabilities"`
	Net         *money.Money `json:"net"`
}

type Flow struct {
	Actual             Movements   `json:"actual"`
	Consumption        money.Money `json:"consumption"`
	CreditConsumption  money.Money `json:"credit_consumption"`
	ScheduledRemaining Movements   `json:"scheduled_remaining"`
	PlanRemaining      *Movements  `json:"plan_remaining"`
}

type Movements struct {
	Inflow       money.Money `json:"inflow"`
	Outflow      money.Money `json:"outflow"`
	DebtPayments money.Money `json:"debt_payments"`
	Net          money.Money `json:"net"`
}

type Burden struct {
	Official     bool        `json:"official"`
	Obligatory   money.Money `json:"obligatory"`
	Income       money.Money `json:"income"`
	IncomeSource string      `json:"income_source"`
	Percent      *string     `json:"percent"`
	Status       string      `json:"status"`
}

type Coverage struct {
	Basis            string      `json:"basis"`
	EssentialMonthly money.Money `json:"essential_monthly"`
	ReserveEnabled   bool        `json:"reserve_enabled"`
	ReserveAmount    money.Money `json:"reserve_amount"`
	ReserveMonths    *string     `json:"reserve_months"`
	FreeAmount       money.Money `json:"free_amount"`
	FreeMonths       *string     `json:"free_months"`
}

type Budget struct {
	ApprovedRevision *int64           `json:"approved_revision"`
	Total            budgets.Progress `json:"total"`
	Excess           money.Money      `json:"excess"`
}

type Goal struct {
	Priority        int                      `json:"priority"`
	ID              string                   `json:"id"`
	Name            string                   `json:"name"`
	Revision        int64                    `json:"revision"`
	Status          string                   `json:"status"`
	TargetDate      string                   `json:"target_date"`
	TargetAmount    money.Money              `json:"target_amount"`
	Allocated       money.Money              `json:"allocated"`
	Missing         money.Money              `json:"missing"`
	ProgressPercent string                   `json:"progress_percent"`
	MonthlyRequired money.Money              `json:"monthly_required"`
	Overdue         bool                     `json:"overdue"`
	PlanProjection  *plancalc.GoalProjection `json:"plan_projection,omitempty"`
	PlanComparison  *GoalComparison          `json:"plan_comparison,omitempty"`
	Forecast        GoalForecast             `json:"current_forecast"`
	Conditions      GoalConditions           `json:"-"`
}

type Risk struct {
	Status            string      `json:"status"`
	PlanID            string      `json:"plan_id,omitempty"`
	Revision          int64       `json:"revision,omitempty"`
	AsOf              string      `json:"as_of,omitempty"`
	LedgerSequence    *int64      `json:"ledger_sequence,omitempty"`
	CalculatorVersion string      `json:"calculator_version,omitempty"`
	ForecastVersions  []string    `json:"forecast_versions"`
	Months            []RiskMonth `json:"months"`
}

type RiskMonth struct {
	Month          string      `json:"month"`
	Closing        money.Money `json:"closing"`
	Deficit        money.Money `json:"deficit"`
	TimingGap      money.Money `json:"timing_gap"`
	ForecastSource string      `json:"forecast_source"`
	Uncertainty    string      `json:"uncertainty"`
	Warnings       []string    `json:"warnings"`
}
