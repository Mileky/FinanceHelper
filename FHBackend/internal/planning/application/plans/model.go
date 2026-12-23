package plans

import (
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

const (
	Draft      = "DRAFT"
	Proposed   = "PROPOSED"
	Cancelled  = "CANCELLED"
	Approved   = "APPROVED"
	Superseded = "SUPERSEDED"
	Scenario   = "SCENARIO"
)

type PlanInput struct {
	Name           string           `json:"name,omitempty"`
	ParentID       string           `json:"parent_id,omitempty"`
	DebtScenarioID string           `json:"debt_scenario_id,omitempty"`
	Options        plancalc.Options `json:"options"`
}

type DecisionInput struct {
	ExpectedRevision int64 `json:"expected_revision"`
	Confirm          bool  `json:"confirm"`
}

type Account struct {
	ID        string      `json:"id"`
	Balance   money.Money `json:"balance"`
	Reserved  money.Money `json:"reserved"`
	Available money.Money `json:"available"`
}

type Source struct {
	Kind     string `json:"kind"`
	Key      string `json:"key"`
	Revision int64  `json:"revision"`
}

type Projection struct {
	DebtID              string      `json:"debt_id"`
	Balance             money.Money `json:"balance"`
	LastDue             string      `json:"last_due,omitempty"`
	ScenarioPayoffMonth string      `json:"scenario_payoff_month,omitempty"`
}

type Snapshot struct {
	LedgerSequence   int64          `json:"ledger_sequence"`
	Accounts         []Account      `json:"accounts"`
	Debts            []Projection   `json:"debts"`
	Sources          []Source       `json:"sources"`
	ForecastVersions []string       `json:"forecast_versions"`
	Input            plancalc.Input `json:"input"`
}

type Version struct {
	ID                string          `json:"id,omitempty"`
	Revision          int64           `json:"revision"`
	Status            string          `json:"status"`
	Stale             bool            `json:"stale"`
	CalculatorVersion string          `json:"calculator_version"`
	Parameters        PlanInput       `json:"parameters"`
	Snapshot          Snapshot        `json:"snapshot"`
	Result            plancalc.Result `json:"result"`
	CreatedAt         time.Time       `json:"created_at"`
}

type Difference struct {
	Month        string      `json:"month"`
	Income       money.Money `json:"income"`
	Consumption  money.Money `json:"consumption"`
	DebtPayments money.Money `json:"debt_payments"`
	Reserve      money.Money `json:"reserve"`
	Goals        money.Money `json:"goals"`
	Closing      money.Money `json:"closing"`
	Deficit      money.Money `json:"deficit"`
}

type PayoffEstimate struct {
	Month             string `json:"month,omitempty"`
	UnavailableReason string `json:"unavailable_reason,omitempty"`
}

type DebtPayoff struct {
	DebtID string         `json:"debt_id"`
	Left   PayoffEstimate `json:"left"`
	Right  PayoffEstimate `json:"right"`
}

type Comparison struct {
	DebtPayoffs []DebtPayoff `json:"debt_payoffs"`
	Left        Version      `json:"left"`
	Right       Version      `json:"right"`
	SameBasis   bool         `json:"same_basis"`
	Changes     []Difference `json:"changes"`
}

type Execution struct {
	PeriodStatus       string      `json:"period_status"`
	Month              string      `json:"month"`
	PlannedIncome      money.Money `json:"planned_income"`
	Income             money.Money `json:"income"`
	PlannedConsumption money.Money `json:"planned_consumption"`
	Consumption        money.Money `json:"consumption"`
	PlannedDebt        money.Money `json:"planned_debt"`
	DebtPayments       money.Money `json:"debt_payments"`
	PlannedGoals       money.Money `json:"planned_goals"`
	Goals              money.Money `json:"goals"`
	PlannedReserve     money.Money `json:"planned_reserve"`
	Reserve            money.Money `json:"reserve"`
	Reasons            []string    `json:"reasons"`
}

type Progress struct {
	PlanID string      `json:"plan_id"`
	AsOf   string      `json:"as_of"`
	Months []Execution `json:"months"`
}

type Recommendation struct {
	ClosingAfterPayment *money.Money      `json:"closing_after_payment,omitempty"`
	EffectivePlanID     string            `json:"effective_plan_id,omitempty"`
	BasisPlanID         string            `json:"basis_plan_id,omitempty"`
	DebtBurdenChange    *DebtBurdenChange `json:"debt_burden_change,omitempty"`
	ID                  string            `json:"id"`
	PlanID              string            `json:"plan_id"`
	ProposalID          string            `json:"proposal_id,omitempty"`
	Revision            int64             `json:"revision"`
	Status              string            `json:"status"`
	Kind                string            `json:"kind"`
	Month               string            `json:"month"`
	Subject             string            `json:"subject,omitempty"`
	Reason              string            `json:"reason"`
	Action              string            `json:"action"`
	Metric              string            `json:"metric"`
	Baseline            money.Money       `json:"baseline"`
	Target              money.Money       `json:"target"`
	Actual              money.Money       `json:"actual"`
	Outcome             string            `json:"outcome,omitempty"`
	CreatedAt           time.Time         `json:"created_at"`
	DecidedAt           *time.Time        `json:"decided_at,omitempty"`
}
