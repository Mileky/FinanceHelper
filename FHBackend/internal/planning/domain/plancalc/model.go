package plancalc

import (
	"errors"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/domain/money"
)

const (
	CalculatorVersion = "4"
	Income            = "INCOME"
	Essential         = "ESSENTIAL"
	Debt              = "DEBT"
	Discretionary     = "DISCRETIONARY"
)

var ErrInvalid = errors.New("invalid planning assumptions")

type Goal struct {
	ID           string      `json:"id"`
	Name         string      `json:"name"`
	TargetDate   string      `json:"target_date"`
	TargetAmount money.Money `json:"target_amount"`
	Allocated    money.Money `json:"allocated"`
	Priority     int         `json:"priority"`
}

type GoalMetrics struct {
	Missing         money.Money `json:"missing"`
	MonthlyRequired money.Money `json:"monthly_required"`
	ProgressPercent string      `json:"progress_percent"`
	Months          int         `json:"months"`
	Overdue         bool        `json:"overdue"`
}

type Reserve struct {
	Enabled          bool        `json:"enabled"`
	TargetAmount     money.Money `json:"target_amount"`
	Allocated        money.Money `json:"allocated"`
	EssentialMonthly money.Money `json:"essential_monthly"`
	Priority         int         `json:"priority"`
}

type Event struct {
	ID               string       `json:"id"`
	DebtID           string       `json:"debt_id,omitempty"`
	ScheduledBalance *money.Money `json:"scheduled_balance,omitempty"`
	Kind             string       `json:"kind"`
	Date             string       `json:"date"`
	Source           string       `json:"source"`
	SystemCode       string       `json:"system_code,omitempty"`
	UserCategoryID   string       `json:"user_category_id,omitempty"`
	Amount           money.Money  `json:"amount"`
	Charges          money.Money  `json:"charges"`
}

type DebtPeriod struct {
	UnknownAllocation bool         `json:"unknown_allocation,omitempty"`
	AllowExtra        bool         `json:"allow_extra"`
	Committed         money.Money  `json:"committed"`
	Unscheduled       bool         `json:"unscheduled"`
	Minimum           *money.Money `json:"minimum,omitempty"`
	ScenarioExtra     money.Money  `json:"scenario_extra"`
}

type DebtBasis struct {
	Pricing      *debtcalc.Terms   `json:"pricing,omitempty"`
	OpenInterest *debtcalc.Accrual `json:"open_interest,omitempty"`
	DebtID       string            `json:"debt_id"`
	Balance      money.Money       `json:"balance"`
	Periods      []DebtPeriod      `json:"periods"`
}

type DebtPayment struct {
	DebtID   string      `json:"debt_id"`
	Minimum  money.Money `json:"minimum"`
	Charges  money.Money `json:"charges"`
	Extra    money.Money `json:"extra"`
	Balance  money.Money `json:"balance"`
	Capacity money.Money `json:"capacity"`
}

type CategoryLimit struct {
	SystemCode     string      `json:"system_code"`
	UserCategoryID string      `json:"user_category_id,omitempty"`
	Limit          money.Money `json:"limit"`
	Actual         money.Money `json:"actual"`
	Estimate       money.Money `json:"estimate"`
}

func (c CategoryLimit) Subject() string {
	if c.UserCategoryID != "" {
		return c.UserCategoryID
	}
	return c.SystemCode
}

type CategoryCap struct {
	Subject string      `json:"subject"`
	Amount  money.Money `json:"amount"`
}

type MonthInput struct {
	Month                 string          `json:"month"`
	ActualIncome          money.Money     `json:"actual_income"`
	ActualExpenses        money.Money     `json:"actual_expenses"`
	ActualDebt            money.Money     `json:"actual_debt"`
	Events                []Event         `json:"events"`
	IncomeEstimate        *money.Money    `json:"income_estimate,omitempty"`
	EssentialEstimate     *money.Money    `json:"essential_estimate,omitempty"`
	DiscretionaryEstimate *money.Money    `json:"discretionary_estimate,omitempty"`
	ForecastSource        string          `json:"forecast_source,omitempty"`
	Budget                *money.Money    `json:"budget,omitempty"`
	Categories            []CategoryLimit `json:"categories"`
	DebtExtra             money.Money     `json:"debt_extra"`
	DebtCapacity          money.Money     `json:"debt_capacity"`
	Warnings              []string        `json:"warnings"`
}

type Input struct {
	Debts    []DebtBasis  `json:"debts,omitempty"`
	AsOf     string       `json:"as_of"`
	FreeCash money.Money  `json:"free_cash"`
	Goals    []Goal       `json:"goals"`
	Reserve  Reserve      `json:"reserve"`
	Months   []MonthInput `json:"months"`
}

type GoalContribution struct {
	GoalID string      `json:"goal_id"`
	Amount money.Money `json:"amount"`
}

type Override struct {
	DebtTargets   []DebtTarget       `json:"debt_targets,omitempty"`
	Month         string             `json:"month"`
	Income        *money.Money       `json:"income,omitempty"`
	Essential     *money.Money       `json:"essential,omitempty"`
	Discretionary *money.Money       `json:"discretionary,omitempty"`
	DebtExtra     *money.Money       `json:"debt_extra,omitempty"`
	Reserve       *money.Money       `json:"reserve,omitempty"`
	MinFree       *money.Money       `json:"min_free,omitempty"`
	Goals         []GoalContribution `json:"goals,omitempty"`
	CategoryCaps  []CategoryCap      `json:"category_caps,omitempty"`
}

type DebtTarget struct {
	DebtID string      `json:"debt_id"`
	Amount money.Money `json:"amount"`
}

type GoalOverride struct {
	GoalID       string       `json:"goal_id"`
	TargetAmount *money.Money `json:"target_amount,omitempty"`
	TargetDate   *string      `json:"target_date,omitempty"`
	Priority     *int         `json:"priority,omitempty"`
}

type Options struct {
	Horizon   int            `json:"horizon"`
	MinFree   money.Money    `json:"min_free"`
	Order     []string       `json:"order,omitempty"`
	Overrides []Override     `json:"overrides,omitempty"`
	Goals     []GoalOverride `json:"goals,omitempty"`
}

type CategoryExcess struct {
	SystemCode     string      `json:"system_code"`
	UserCategoryID string      `json:"user_category_id,omitempty"`
	Excess         money.Money `json:"excess"`
}

type AmountSource struct {
	Source    string       `json:"source"`
	Scheduled *money.Money `json:"scheduled,omitempty"`
	Requested *money.Money `json:"requested,omitempty"`
}

type MonthPlan struct {
	MinimumOpening *money.Money            `json:"minimum_opening,omitempty"`
	AmountSources  map[string]AmountSource `json:"amount_sources,omitempty"`
	DebtPayments   []DebtPayment           `json:"debt_payments,omitempty"`
	Month          string                  `json:"month"`
	Opening        money.Money             `json:"opening"`
	Income         money.Money             `json:"income"`
	Essential      money.Money             `json:"essential"`
	DebtMinimum    money.Money             `json:"debt_minimum"`
	Charges        money.Money             `json:"charges"`
	Discretionary  money.Money             `json:"discretionary"`
	Reserve        money.Money             `json:"reserve"`
	DebtExtra      money.Money             `json:"debt_extra"`
	GoalTotal      money.Money             `json:"goal_total"`
	Goals          []GoalContribution      `json:"goals"`
	MinFree        money.Money             `json:"min_free"`
	Protected      money.Money             `json:"protected"`
	Closing        money.Money             `json:"closing"`
	Deficit        money.Money             `json:"deficit"`
	TimingGap      money.Money             `json:"timing_gap"`
	BudgetExcess   money.Money             `json:"budget_excess"`
	CategoryExcess []CategoryExcess        `json:"category_excess"`
	ForecastSource string                  `json:"forecast_source"`
	Uncertainty    string                  `json:"uncertainty"`
	Warnings       []string                `json:"warnings"`
	Alternatives   []string                `json:"alternatives"`
}

type ContributionChange struct {
	Month  string      `json:"month"`
	Before money.Money `json:"before"`
	After  money.Money `json:"after"`
}

type GoalAlternative struct {
	Order               []string             `json:"order,omitempty"`
	Priorities          []GoalOverride       `json:"priorities,omitempty"`
	Contributions       []ContributionChange `json:"contributions,omitempty"`
	Action              string               `json:"action"`
	TargetAmount        money.Money          `json:"target_amount"`
	TargetDate          string               `json:"target_date,omitempty"`
	MonthlyContribution money.Money          `json:"monthly_contribution"`
	MonthlyFreeChange   money.Money          `json:"monthly_free_change"`
}

type GoalProjection struct {
	GoalID          string            `json:"goal_id"`
	TargetDate      string            `json:"target_date"`
	TargetAmount    money.Money       `json:"target_amount"`
	Allocated       money.Money       `json:"allocated"`
	MonthlyRequired money.Money       `json:"monthly_required"`
	ProjectedAmount money.Money       `json:"projected_amount"`
	ProjectedDate   string            `json:"projected_date,omitempty"`
	Shortfall       money.Money       `json:"shortfall"`
	Status          string            `json:"status"`
	Alternatives    []GoalAlternative `json:"alternatives"`
}

type Result struct {
	Months           []MonthPlan      `json:"months"`
	Goals            []GoalProjection `json:"goals"`
	Deficit          money.Money      `json:"deficit"`
	Closing          money.Money      `json:"closing"`
	ReserveRemaining money.Money      `json:"reserve_remaining"`
	Warnings         []string         `json:"warnings"`
}
