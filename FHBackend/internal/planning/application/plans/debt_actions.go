package plans

import (
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/platform/validation"
)

type ConfirmAction struct {
	Confirm bool `json:"confirm"`
}

func confirmationRequired() error {
	return validation.Field(daily.ErrInvalid, "confirm", validation.Required)
}

type ApplyInput struct {
	Strategy    string       `json:"strategy,omitempty"`
	TargetID    string       `json:"target_id,omitempty"`
	Amount      *money.Money `json:"amount,omitempty"`
	Alternative string       `json:"alternative,omitempty"`
	Confirm     bool         `json:"confirm,omitempty"`
	Basis       string       `json:"basis,omitempty"`
}

type Application struct {
	ScenarioID  string       `json:"scenario_id,omitempty"`
	RedirectID  string       `json:"redirect_id,omitempty"`
	Strategy    string       `json:"strategy,omitempty"`
	TargetID    string       `json:"target_id,omitempty"`
	Basis       string       `json:"basis"`
	Alternative string       `json:"alternative"`
	Proposal    *Version     `json:"proposal,omitempty"`
	Options     []DebtOption `json:"options"`
	Warnings    []string     `json:"warnings"`
}

type DebtOption struct {
	Code          string       `json:"code"`
	Feasible      bool         `json:"feasible"`
	InterestSaved *money.Money `json:"interest_saved,omitempty"`
	Payoffs       []DebtPayoff `json:"debt_payoffs"`
	Months        []DebtImpact `json:"months"`
	Goals         []GoalImpact `json:"goals"`
}
type DebtImpact struct {
	Month               string      `json:"month"`
	Requested           money.Money `json:"requested"`
	Available           money.Money `json:"available"`
	AlreadyPlanned      money.Money `json:"already_planned"`
	Planned             money.Money `json:"planned"`
	Shortfall           money.Money `json:"shortfall"`
	DiscretionaryBefore money.Money `json:"discretionary_before"`
	DiscretionaryAfter  money.Money `json:"discretionary_after"`
	ClosingBefore       money.Money `json:"closing_before"`
	ClosingAfter        money.Money `json:"closing_after"`
}
type GoalImpact struct {
	GoalID     string      `json:"goal_id"`
	Before     money.Money `json:"before"`
	After      money.Money `json:"after"`
	BeforeDate string      `json:"before_date,omitempty"`
	AfterDate  string      `json:"after_date,omitempty"`
}
