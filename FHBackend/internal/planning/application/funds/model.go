package funds

import (
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

const (
	Active   = "ACTIVE"
	Achieved = "ACHIEVED"
	Archived = "ARCHIVED"
)

type Goal struct {
	ID              string       `json:"id"`
	Name            string       `json:"name"`
	TargetAmount    money.Money  `json:"target_amount"`
	TargetDate      string       `json:"target_date"`
	Priority        int          `json:"priority"`
	Status          string       `json:"status"`
	Revision        int64        `json:"revision"`
	Allocated       money.Money  `json:"allocated"`
	Missing         money.Money  `json:"missing"`
	ProgressPercent string       `json:"progress_percent"`
	MonthlyRequired money.Money  `json:"monthly_required"`
	Overdue         bool         `json:"overdue"`
	Allocations     []Allocation `json:"allocations"`
}

type Reserve struct {
	Enabled            bool         `json:"enabled"`
	MonthsTarget       int          `json:"months_target"`
	Priority           int          `json:"priority"`
	CustomTargetAmount *money.Money `json:"custom_target_amount,omitempty"`
	EssentialMonthly   money.Money  `json:"essential_monthly"`
	Basis              string       `json:"basis"`
	TargetAmount       money.Money  `json:"target_amount"`
	Allocated          money.Money  `json:"allocated"`
	Missing            money.Money  `json:"missing"`
	CoverageMonths     *string      `json:"coverage_months,omitempty"`
	FreeCoverageMonths *string      `json:"free_coverage_months,omitempty"`
	Revision           int64        `json:"revision"`
	Allocations        []Allocation `json:"allocations"`
}

type Allocation struct {
	ID        string      `json:"id"`
	AccountID string      `json:"account_id"`
	Amount    money.Money `json:"amount"`
	Revision  int64       `json:"revision"`
}

type Revision struct {
	Revision  int64       `json:"revision"`
	Before    money.Money `json:"before"`
	After     money.Money `json:"after"`
	Reason    string      `json:"reason"`
	ChangedAt time.Time   `json:"changed_at"`
}

type State struct {
	Goals    []Goal
	Reserve  Reserve
	Reserved map[string]money.Money
}

type InitialAllocation struct {
	AccountID string      `json:"account_id"`
	Amount    money.Money `json:"amount"`
}

type CreateInput struct {
	Name         string              `json:"name"`
	TargetAmount money.Money         `json:"target_amount"`
	TargetDate   string              `json:"target_date"`
	Priority     int                 `json:"priority"`
	Allocations  []InitialAllocation `json:"allocations,omitempty"`
}

type UpdateInput struct {
	ExpectedRevision   int64        `json:"expected_revision"`
	Name               *string      `json:"name,omitempty"`
	TargetAmount       *money.Money `json:"target_amount,omitempty"`
	TargetDate         *string      `json:"target_date,omitempty"`
	Priority           *int         `json:"priority,omitempty"`
	Status             *string      `json:"status,omitempty"`
	ReleaseAllocations bool         `json:"release_allocations,omitempty"`
}

type ReserveInput struct {
	ExpectedRevision   int64        `json:"expected_revision"`
	Enabled            *bool        `json:"enabled,omitempty"`
	MonthsTarget       *int         `json:"months_target,omitempty"`
	Priority           *int         `json:"priority,omitempty"`
	EssentialMonthly   *money.Money `json:"essential_monthly,omitempty"`
	CustomTargetAmount *money.Money `json:"custom_target_amount,omitempty"`
	ReleaseAllocations bool         `json:"release_allocations,omitempty"`
}

type AllocationInput struct {
	ExpectedRevision int64        `json:"expected_revision"`
	AccountID        string       `json:"account_id"`
	Amount           *money.Money `json:"amount"`
}
