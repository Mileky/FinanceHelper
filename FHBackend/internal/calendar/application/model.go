package application

import (
	"FinanceHelperBackend/internal/calendar/domain"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
)

type RuleSpec struct {
	domain.Schedule
	Name       string            `json:"name"`
	Direction  string            `json:"direction"`
	AmountMode string            `json:"amount_mode"`
	Amount     money.Money       `json:"amount"`
	Timezone   string            `json:"timezone,omitempty"`
	AccountID  string            `json:"account_id"`
	Category   daily.CategoryRef `json:"category"`
}

type Rule struct {
	RuleSpec
	ID            string `json:"id"`
	Revision      int64  `json:"revision"`
	Status        string `json:"status"`
	EffectiveFrom string `json:"effective_from"`
}

type ChangeInput struct {
	ExpectedRevision int64  `json:"expected_revision"`
	EffectiveFrom    string `json:"effective_from"`
}

type UpdateInput struct {
	RuleSpec
	ChangeInput
}

type MatchInput struct {
	ExpectedRevision int64        `json:"expected_revision"`
	OperationID      string       `json:"operation_id"`
	AdjustedAmount   *money.Money `json:"adjusted_amount,omitempty"`
}

type ConfirmInput struct {
	ExpectedRevision int64              `json:"expected_revision"`
	AccountID        string             `json:"account_id"`
	BusinessDate     string             `json:"business_date"`
	Amount           money.Money        `json:"amount"`
	AdjustedAmount   *money.Money       `json:"adjusted_amount,omitempty"`
	Category         *daily.CategoryRef `json:"category,omitempty"`
}

type Match struct {
	OperationID string      `json:"operation_id"`
	Amount      money.Money `json:"amount"`
}

type Occurrence struct {
	ID                string             `json:"id"`
	Revision          int64              `json:"revision"`
	RecurrenceID      string             `json:"recurrence_id,omitempty"`
	RuleVersion       int64              `json:"rule_version,omitempty"`
	Kind              string             `json:"kind"`
	Direction         string             `json:"direction"`
	Name              string             `json:"name"`
	Timezone          string             `json:"timezone"`
	DueDate           string             `json:"due_date"`
	AmountMode        string             `json:"amount_mode"`
	PlannedAmount     money.Money        `json:"planned_amount"`
	PaidAmount        money.Money        `json:"paid_amount"`
	RemainingAmount   money.Money        `json:"remaining_amount"`
	Status            string             `json:"status"`
	AccountID         string             `json:"account_id,omitempty"`
	Category          *daily.CategoryRef `json:"category,omitempty"`
	DebtID            string             `json:"debt_id,omitempty"`
	DebtInstallmentID string             `json:"debt_installment_id,omitempty"`
	GoalID            string             `json:"goal_id,omitempty"`
	SavingsID         string             `json:"savings_id,omitempty"`
	Matches           []Match            `json:"matches"`
}

type Filter struct {
	Limit                                   int
	Cursor, From, To                        string
	Kind, Direction, Status                 string
	AccountID, RecurrenceID, DebtID, GoalID string
}

type ScheduleRow struct {
	OwnerID          string
	Rule             Rule
	GeneratedThrough string
}
