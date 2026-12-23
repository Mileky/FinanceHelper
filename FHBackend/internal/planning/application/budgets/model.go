package budgets

import (
	"time"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
)

const (
	Draft    = "DRAFT"
	Approved = "APPROVED"
)

type LimitInput struct {
	Category daily.CategoryRef `json:"category"`
	Amount   money.Money       `json:"amount"`
}

type SaveInput struct {
	ExpectedRevision int64        `json:"expected_revision"`
	TotalLimit       money.Money  `json:"total_limit"`
	Limits           []LimitInput `json:"limits"`
}

type ConfirmInput struct {
	ExpectedRevision int64 `json:"expected_revision"`
}

type Limit struct {
	Category daily.CategorySnapshot `json:"category"`
	Amount   money.Money            `json:"amount"`
}

type Version struct {
	Month          string              `json:"month"`
	Revision       int64               `json:"revision"`
	Status         string              `json:"status"`
	TotalLimit     money.Money         `json:"total_limit"`
	Limits         []Limit             `json:"limits"`
	Warnings       []string            `json:"warnings"`
	CreatedAt      time.Time           `json:"created_at"`
	Recalculations []PlanRecalculation `json:"recalculations,omitempty"`
}

type PlanRecalculation struct {
	SourceID   string `json:"source_id"`
	Status     string `json:"status"`
	ProposalID string `json:"proposal_id,omitempty"`
	Reason     string `json:"reason,omitempty"`
}

type Progress struct {
	Limit        *money.Money `json:"limit"`
	Actual       money.Money  `json:"actual"`
	Remaining    *money.Money `json:"remaining"`
	UsagePercent *string      `json:"usage_percent"`
	Status       string       `json:"status"`
}

type CategoryProgress struct {
	Category daily.CategorySnapshot `json:"category"`
	Progress Progress               `json:"progress"`
}

type Summary struct {
	Month      string             `json:"month"`
	Revision   int64              `json:"revision"`
	Approved   *Version           `json:"approved"`
	Draft      *Version           `json:"draft"`
	Total      Progress           `json:"total"`
	Categories []CategoryProgress `json:"categories"`
	UpdatedAt  time.Time          `json:"updated_at"`
}

type Proposal struct {
	Month       string            `json:"month"`
	Available   bool              `json:"available"`
	TotalLimit  *money.Money      `json:"total_limit"`
	Limits      []LimitInput      `json:"limits"`
	Explanation string            `json:"explanation"`
	Forecast    *ProposalForecast `json:"forecast,omitempty"`
}

type ProposalForecast struct {
	ExpenseSource string      `json:"expense_source"`
	Basis         string      `json:"basis"`
	Method        string      `json:"method"`
	AsOf          string      `json:"as_of"`
	Actual        money.Money `json:"actual_expenses"`
	Remaining     money.Money `json:"remaining_expenses"`
}

type State struct {
	Latest, Approved *Version
}

type Actuals struct {
	Total        money.Money
	System, User map[string]money.Money
}

type MonthRef struct {
	Owner, Month string
}
