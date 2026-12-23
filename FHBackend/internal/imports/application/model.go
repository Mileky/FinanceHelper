package imports

import (
	"errors"
	"time"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/imports/domain/statement"
)

var ErrRateLimit = errors.New("too many imports")

const (
	Preview      = "PREVIEW"
	Processing   = "PROCESSING"
	Partial      = "PARTIAL"
	Completed    = "COMPLETED"
	Cancelled    = "CANCELLED"
	Ready        = "READY"
	Review       = "NEEDS_REVIEW"
	Queued       = "QUEUED"
	Failed       = "FAILED"
	Created      = "CREATED"
	Linked       = "LINKED"
	Skipped      = "SKIPPED"
	Create       = "CREATE"
	Link         = "LINK_EXISTING"
	Skip         = "SKIP"
	Fix          = "NEEDS_FIX"
	DebtPayment  = "DEBT_PAYMENT"
	CardPurchase = "CARD_PURCHASE"
	CardRefund   = "CARD_REFUND"
)

type TemplateInput struct {
	ExpectedRevision int64             `json:"expected_revision,omitempty"`
	Name             string            `json:"name"`
	Format           string            `json:"format"`
	Options          statement.Options `json:"options"`
	Headers          []string          `json:"headers"`
	Mapping          statement.Mapping `json:"mapping"`
}

type Template struct {
	ID       string            `json:"id"`
	Revision int64             `json:"revision"`
	Name     string            `json:"name"`
	Format   string            `json:"format"`
	Options  statement.Options `json:"options"`
	Headers  []string          `json:"headers"`
	Mapping  statement.Mapping `json:"mapping"`
	Deleted  bool              `json:"deleted"`
}

type DeleteInput struct {
	ExpectedRevision int64 `json:"expected_revision"`
}

type Inspection struct {
	File      statement.Inspection `json:"file"`
	Templates []Template           `json:"templates"`
}

type AccountMapping struct {
	Label     string `json:"label"`
	AccountID string `json:"account_id,omitempty"`
	CardID    string `json:"card_id,omitempty"`
}

type UploadInput struct {
	AccountID        string             `json:"account_id,omitempty"`
	CardID           string             `json:"card_id,omitempty"`
	Accounts         []AccountMapping   `json:"accounts,omitempty"`
	Options          statement.Options  `json:"options,omitempty"`
	Mapping          *statement.Mapping `json:"mapping,omitempty"`
	TemplateID       string             `json:"template_id,omitempty"`
	TemplateRevision int64              `json:"template_revision,omitempty"`
	IncomeCategory   *daily.CategoryRef `json:"income_category,omitempty"`
	ExpenseCategory  *daily.CategoryRef `json:"expense_category,omitempty"`
}

type Decision struct {
	Number                 int                `json:"number"`
	Action                 string             `json:"action"`
	Kind                   string             `json:"kind,omitempty"`
	AccountID              string             `json:"account_id,omitempty"`
	CardID                 string             `json:"card_id,omitempty"`
	Date                   string             `json:"date,omitempty"`
	Category               *daily.CategoryRef `json:"category,omitempty"`
	TargetAccountID        string             `json:"target_account_id,omitempty"`
	PairNumber             int                `json:"pair_number,omitempty"`
	TransferFee            *money.Money       `json:"transfer_fee,omitempty"`
	FactID                 string             `json:"fact_id,omitempty"`
	PurchaseID             string             `json:"purchase_id,omitempty"`
	PurchaseNumber         int                `json:"purchase_number,omitempty"`
	RefundParts            []daily.RefundPart `json:"refund_parts,omitempty"`
	DebtID                 string             `json:"debt_id,omitempty"`
	DebtRevision           int64              `json:"debt_revision,omitempty"`
	InstallmentID          string             `json:"installment_id,omitempty"`
	Split                  *debts.Breakdown   `json:"split,omitempty"`
	OccurrenceID           string             `json:"occurrence_id,omitempty"`
	OccurrenceRevision     int64              `json:"occurrence_revision,omitempty"`
	AllocationConfirmation string             `json:"allocation_confirmation,omitempty"`
}

type Decisions struct {
	ExpectedRevision int64      `json:"expected_revision"`
	Items            []Decision `json:"items"`
}

type Confirmation struct {
	PreviewToken     string `json:"preview_token,omitempty"`
	ExpectedRevision int64  `json:"expected_revision"`
	Confirm          bool   `json:"confirm"`
	ConfirmRebase    bool   `json:"confirm_rebase,omitempty"`
	Numbers          []int  `json:"numbers,omitempty"`
}

type Candidate struct {
	Kind     string `json:"kind"`
	ID       string `json:"id,omitempty"`
	Revision int64  `json:"revision,omitempty"`
	Number   int    `json:"number,omitempty"`
}

type Row struct {
	Original       statement.Row   `json:"original"`
	Decision       Decision        `json:"decision"`
	Revision       int64           `json:"revision"`
	Status         string          `json:"status"`
	Fingerprint    string          `json:"fingerprint"`
	Warnings       []string        `json:"warnings"`
	Candidates     []Candidate     `json:"candidates"`
	CategorySource string          `json:"category_source,omitempty"`
	ModelVersion   string          `json:"model_version,omitempty"`
	UserEdited     bool            `json:"user_edited"`
	FactID         string          `json:"fact_id,omitempty"`
	FeeFactID      string          `json:"fee_fact_id,omitempty"`
	Transfer       *TransferReview `json:"transfer,omitempty"`
	Error          string          `json:"error,omitempty"`
	Reduction      *Reduction      `json:"reduction,omitempty"`
}

type Reduction struct {
	Token string   `json:"confirmation_token"`
	Items []Change `json:"reductions"`
}
type Change struct {
	AccountID    string      `json:"account_id"`
	AllocationID string      `json:"allocation_id"`
	GoalID       string      `json:"goal_id,omitempty"`
	BalanceAfter money.Money `json:"balance_after"`
	Before       money.Money `json:"before"`
	After        money.Money `json:"after"`
}

type Rebase struct {
	AccountID  string      `json:"account_id"`
	Revision   int64       `json:"revision"`
	OldDate    string      `json:"old_date"`
	NewDate    string      `json:"new_date"`
	OldOpening money.Money `json:"old_opening"`
	NewOpening money.Money `json:"new_opening"`
}

type Counts struct {
	Total       int `json:"total"`
	Ready       int `json:"ready"`
	NeedsReview int `json:"needs_review"`
	Queued      int `json:"queued"`
	Failed      int `json:"failed"`
	Created     int `json:"created"`
	Linked      int `json:"linked"`
	Skipped     int `json:"skipped"`
}

type Delivery struct {
	State  string `json:"state"`
	Reason string `json:"reason,omitempty"`
}

type Batch struct {
	ID             string      `json:"id"`
	OwnerID        string      `json:"owner_id"`
	Name           string      `json:"name"`
	SourceHash     string      `json:"source_hash"`
	Format         string      `json:"format"`
	Parameters     UploadInput `json:"parameters"`
	CreatedAt      time.Time   `json:"created_at"`
	ConfirmedAt    *time.Time  `json:"confirmed_at,omitempty"`
	Revision       int64       `json:"revision"`
	Status         string      `json:"status"`
	Delivery       *Delivery   `json:"delivery,omitempty"`
	Counts         Counts      `json:"counts"`
	Rebases        []Rebase    `json:"rebases"`
	Preview        *Impact     `json:"preview,omitempty"`
	Actual         *Impact     `json:"actual,omitempty"`
	Differences    []string    `json:"differences,omitempty"`
	PreviewChanged bool        `json:"preview_changed,omitempty"`
}
