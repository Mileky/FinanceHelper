package daily

import (
	"context"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

const (
	Income     = "INCOME"
	Expense    = "EXPENSE"
	Transfer   = "TRANSFER"
	Refund     = "REFUND"
	Adjustment = "ADJUSTMENT"
)

type OperationInput struct {
	Kind            string            `json:"kind"`
	AccountID       string            `json:"account_id"`
	TargetAccountID string            `json:"target_account_id,omitempty"`
	BusinessDate    string            `json:"business_date"`
	Amount          money.Money       `json:"amount"`
	Description     string            `json:"description,omitempty"`
	Merchant        string            `json:"merchant,omitempty"`
	MCC             string            `json:"mcc,omitempty"`
	Category        *CategoryRef      `json:"category,omitempty"`
	Allocations     []AllocationInput `json:"allocations,omitempty"`
}

type AllocationInput struct {
	Category  CategoryRef `json:"category"`
	Amount    money.Money `json:"amount"`
	Necessity *bool       `json:"necessity,omitempty"`
}

type OperationPatch struct {
	ExpectedRevision int64              `json:"expected_revision"`
	AccountID        *string            `json:"account_id,omitempty"`
	TargetAccountID  *string            `json:"target_account_id,omitempty"`
	BusinessDate     *string            `json:"business_date,omitempty"`
	Amount           *money.Money       `json:"amount,omitempty"`
	Description      *string            `json:"description,omitempty"`
	Merchant         *string            `json:"merchant,omitempty"`
	MCC              *string            `json:"mcc,omitempty"`
	Category         *CategoryRef       `json:"category,omitempty"`
	Allocations      *[]AllocationInput `json:"allocations,omitempty"`
}

type RefundInput struct {
	AccountID    string       `json:"account_id"`
	BusinessDate string       `json:"business_date"`
	Amount       money.Money  `json:"amount"`
	Description  string       `json:"description,omitempty"`
	Allocations  []RefundPart `json:"allocations,omitempty"`
}

type RefundPart struct {
	AllocationID string      `json:"allocation_id"`
	Amount       money.Money `json:"amount"`
}

type Allocation struct {
	ID                   string           `json:"id"`
	Category             CategorySnapshot `json:"category"`
	Amount               money.Money      `json:"amount"`
	Necessity            bool             `json:"necessity"`
	OriginalAllocationID string           `json:"original_allocation_id,omitempty"`
	Refunded             *money.Money     `json:"refunded,omitempty"`
}

type Operation struct {
	ID              string       `json:"id"`
	DebtID          string       `json:"debt_id,omitempty"`
	Kind            string       `json:"kind"`
	AccountID       string       `json:"account_id"`
	TargetAccountID string       `json:"target_account_id,omitempty"`
	BusinessDate    string       `json:"business_date"`
	Amount          money.Money  `json:"amount"`
	Description     string       `json:"description,omitempty"`
	Merchant        string       `json:"merchant,omitempty"`
	MCC             string       `json:"mcc,omitempty"`
	Source          string       `json:"source"`
	OccurrenceID    string       `json:"occurrence_id,omitempty"`
	PurchaseID      string       `json:"purchase_id,omitempty"`
	Allocations     []Allocation `json:"allocations"`
	Revision        int64        `json:"revision"`
	Deleted         bool         `json:"deleted"`
	Balances        []Balance    `json:"balances,omitempty"`
	TransactionID   string       `json:"-"`
}

type Balance struct {
	AccountID string      `json:"account_id"`
	Balance   money.Money `json:"balance"`
	Negative  bool        `json:"negative"`
}

type Revision struct {
	Revision  int64      `json:"revision"`
	Action    string     `json:"action"`
	ActorID   string     `json:"actor_id"`
	ChangedAt time.Time  `json:"changed_at"`
	Before    *Operation `json:"before,omitempty"`
	After     Operation  `json:"after"`
}

type OperationFilter struct {
	Filter
	From, To, AccountID, PurchaseID, SystemCode, UserCategoryID, Query string
	Necessity                                                          *bool
}

type Totals struct {
	Income      money.Money `json:"income"`
	Expenses    money.Money `json:"expenses"`
	Refunds     money.Money `json:"refunds"`
	NetExpenses money.Money `json:"net_expenses"`
}

type OperationStore interface {
	Details(ctx context.Context, owner, id string) (Operation, error)
	GetOperation(ctx context.Context, owner, id string, lock bool) (Operation, error)
	SaveOperation(ctx context.Context, owner, commandID, action string, before *Operation, after Operation) error
	Refunded(ctx context.Context, owner, purchaseID string) (map[string]money.Money, error)
	ListOperations(context.Context, string, OperationFilter) (Page[Operation], error)
	Revisions(context.Context, string, string, Filter) (Page[Revision], error)
	Summary(context.Context, string, OperationFilter) (Totals, error)
}
