package debtcalc

import (
	"errors"

	"FinanceHelperBackend/internal/finance/domain/money"
)

const (
	CalculatorVersion = "3"
	Annuity           = "ANNUITY"
	Differentiated    = "DIFFERENTIATED"
	Manual            = "MANUAL"
	Shorten           = "SHORTEN"
	Lower             = "LOWER"
	Avalanche         = "AVALANCHE"
	Snowball          = "SNOWBALL"
	Personalized      = "PERSONALIZED"
	MaxPeriods        = 600
)

var ErrInvalid = errors.New("invalid or insufficient debt calculation inputs")

type RateChange struct {
	EffectiveFrom string        `json:"effective_from"`
	AnnualRate    money.Decimal `json:"annual_rate"`
}

type Terms struct {
	Method         string         `json:"method,omitempty"`
	AnnualRate     *money.Decimal `json:"annual_rate,omitempty"`
	DayCount       string         `json:"day_count,omitempty"`
	Rounding       string         `json:"rounding,omitempty"`
	Timing         string         `json:"timing,omitempty"`
	Periods        int            `json:"periods,omitempty"`
	FirstDueDate   string         `json:"first_due_date,omitempty"`
	DueDates       []string       `json:"due_dates,omitempty"`
	RateChanges    []RateChange   `json:"rate_changes,omitempty"`
	MinimumPayment *money.Money   `json:"minimum_payment,omitempty"`
	AllowShorten   bool           `json:"allow_shorten,omitempty"`
	AllowLower     bool           `json:"allow_lower,omitempty"`
}

type Installment struct {
	Contractual bool        `json:"contractual,omitempty"`
	DueDate     string      `json:"due_date"`
	Principal   money.Money `json:"principal"`
	Interest    money.Money `json:"interest"`
	Fees        money.Money `json:"fees"`
	Penalties   money.Money `json:"penalties"`
	Amount      money.Money `json:"amount"`
	Balance     money.Money `json:"balance"`
}

type Plan struct {
	Installments  []Installment `json:"installments"`
	Assumptions   []string      `json:"assumptions"`
	TotalInterest money.Money   `json:"total_interest"`
	TotalAmount   money.Money   `json:"total_amount"`
}

type ScenarioInput struct {
	AsOf            string        `json:"as_of"`
	Months          int           `json:"months"`
	MonthlyBudget   money.Money   `json:"monthly_budget"`
	Budgets         []money.Money `json:"budgets,omitempty"`
	Extra           *money.Money  `json:"extra,omitempty"`
	Extras          []money.Money `json:"extras,omitempty"`
	Reserve         money.Money   `json:"reserve"`
	Goals           money.Money   `json:"goals"`
	Uncertainty     money.Money   `json:"uncertainty"`
	Redirect        bool          `json:"redirect"`
	ForecastVersion string        `json:"forecast_version,omitempty"`
}

type DebtSnapshot struct {
	OpenInterest *Accrual      `json:"open_interest,omitempty"`
	ID           string        `json:"id"`
	Kind         string        `json:"kind"`
	Revision     int64         `json:"revision"`
	Balance      money.Money   `json:"balance"`
	Terms        Terms         `json:"terms"`
	Installments []Installment `json:"installments"`
	FirstMinimum *money.Money  `json:"first_minimum,omitempty"`
	GraceUntil   string        `json:"grace_until,omitempty"`
	GraceAmount  *money.Money  `json:"grace_amount,omitempty"`
}

type ScenarioPayment struct {
	Unallocated *money.Money `json:"unallocated,omitempty"`
	DebtID      string       `json:"debt_id"`
	Minimum     money.Money  `json:"minimum"`
	Extra       money.Money  `json:"extra"`
	Interest    money.Money  `json:"interest"`
	Fees        money.Money  `json:"fees"`
	Balance     money.Money  `json:"balance"`
}

type ScenarioMonth struct {
	Month     string            `json:"month"`
	Available money.Money       `json:"available"`
	Minimum   money.Money       `json:"minimum"`
	Extra     money.Money       `json:"extra"`
	Shortfall money.Money       `json:"shortfall"`
	Payments  []ScenarioPayment `json:"payments"`
}

type ScenarioResult struct {
	Strategy      string          `json:"strategy"`
	Feasible      bool            `json:"feasible"`
	Months        []ScenarioMonth `json:"months"`
	PayoffMonth   string          `json:"payoff_month,omitempty"`
	TotalInterest money.Money     `json:"total_interest"`
	TotalFees     money.Money     `json:"total_fees"`
	TotalPaid     money.Money     `json:"total_paid"`
	Remaining     money.Money     `json:"remaining"`
	Assumptions   []string        `json:"assumptions"`
	Warnings      []string        `json:"warnings"`
}
