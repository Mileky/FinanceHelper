package debts

import (
	"time"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
)

type CreateInput struct {
	Name           string         `json:"name"`
	Kind           string         `json:"kind"`
	Creditor       string         `json:"creditor"`
	Timezone       string         `json:"timezone,omitempty"`
	OpeningDate    string         `json:"opening_date"`
	OpeningBalance money.Money    `json:"opening_balance"`
	OpeningSource  string         `json:"opening_source"`
	Terms          debtcalc.Terms `json:"terms"`
	CreditLimit    *money.Money   `json:"credit_limit,omitempty"`
}

type TermsInput struct {
	ExpectedRevision int64          `json:"expected_revision"`
	EffectiveFrom    string         `json:"effective_from"`
	Terms            debtcalc.Terms `json:"terms"`
}

type ScheduledInput struct {
	DueDate string      `json:"due_date"`
	Amount  money.Money `json:"amount"`
	Split   *Breakdown  `json:"split,omitempty"`
}

type ImportInput struct {
	ExpectedRevision int64            `json:"expected_revision"`
	EffectiveFrom    string           `json:"effective_from"`
	Source           string           `json:"source"`
	SourceDate       string           `json:"source_date"`
	Reference        string           `json:"reference"`
	Items            []ScheduledInput `json:"items"`
	Confirm          bool             `json:"confirm"`
}

type PaymentInput struct {
	ExpectedRevision  int64       `json:"expected_revision"`
	BusinessDate      string      `json:"business_date"`
	AccountID         string      `json:"account_id,omitempty"`
	Amount            money.Money `json:"amount"`
	InstallmentID     string      `json:"installment_id,omitempty"`
	EarlyAmount       money.Money `json:"early_amount,omitempty"`
	EarlyOption       string      `json:"early_option,omitempty"`
	Split             *Breakdown  `json:"split,omitempty"`
	Source            string      `json:"source,omitempty"`
	Reference         string      `json:"reference,omitempty"`
	ExternalID        string      `json:"external_id,omitempty"`
	OperationID       string      `json:"operation_id,omitempty"`
	OperationRevision int64       `json:"operation_revision,omitempty"`
}

type RevisionInput struct {
	ExpectedRevision int64 `json:"expected_revision"`
}

type ReconciliationPreview struct {
	Difference     money.Money `json:"difference"`
	Schedule       *Version    `json:"schedule,omitempty"`
	ReviewCreditor bool        `json:"review_creditor"`
}

type ReconcileInput struct {
	ExpectedRevision int64       `json:"expected_revision"`
	BusinessDate     string      `json:"business_date"`
	ConfirmedBalance money.Money `json:"confirmed_balance"`
	Reference        string      `json:"reference"`
}

type StatementPreview struct {
	Candidates        []string    `json:"candidates"`
	MatchedPaymentIDs []string    `json:"matched_payment_ids"`
	RequiresSelection bool        `json:"requires_selection"`
	Applied           money.Money `json:"applied"`
	Remaining         money.Money `json:"remaining"`
}

type StatementInput struct {
	PaymentIDs       *[]string     `json:"payment_ids,omitempty"`
	ExpectedRevision int64         `json:"expected_revision"`
	BusinessDate     string        `json:"business_date"`
	Reference        string        `json:"reference"`
	Statement        CardStatement `json:"statement"`
	ExternalID       string        `json:"external_id,omitempty"`
}

type PurchaseInput struct {
	ExpectedRevision int64                   `json:"expected_revision"`
	BusinessDate     string                  `json:"business_date"`
	Amount           money.Money             `json:"amount"`
	Category         daily.CategoryRef       `json:"category,omitzero"`
	Necessity        *bool                   `json:"necessity,omitempty"`
	Reference        string                  `json:"reference,omitempty"`
	ExternalID       string                  `json:"external_id,omitempty"`
	Allocations      []daily.AllocationInput `json:"allocations,omitempty"`
	Description      string                  `json:"description,omitempty"`
	Merchant         string                  `json:"merchant,omitempty"`
	MCC              string                  `json:"mcc,omitempty"`
}

type RefundInput struct {
	ExpectedRevision int64              `json:"expected_revision"`
	BusinessDate     string             `json:"business_date"`
	Amount           money.Money        `json:"amount"`
	PurchaseID       string             `json:"purchase_id"`
	Reference        string             `json:"reference,omitempty"`
	ExternalID       string             `json:"external_id,omitempty"`
	AccountID        string             `json:"account_id,omitempty"`
	Allocations      []daily.RefundPart `json:"allocations,omitempty"`
}

type ScenarioInput struct {
	Name       string                 `json:"name,omitempty"`
	Parameters debtcalc.ScenarioInput `json:"parameters"`
	DebtIDs    []string               `json:"debt_ids"`
	ParentID   string                 `json:"parent_id,omitempty"`
	PlanID     string                 `json:"plan_id,omitempty"`
}

type AcceptInput struct {
	Strategy string `json:"strategy"`
	Confirm  bool   `json:"confirm"`
}

type Proposal struct {
	Amount      money.Money `json:"amount"`
	Split       *Breakdown  `json:"split,omitempty"`
	Source      string      `json:"source"`
	Assumptions []string    `json:"assumptions"`
}

type Balance struct {
	AsOf            string       `json:"as_of"`
	LedgerAccounted money.Money  `json:"ledger_accounted"`
	Calculated      money.Money  `json:"calculated"`
	BankConfirmed   *money.Money `json:"bank_confirmed,omitempty"`
	ConfirmedAt     string       `json:"confirmed_at,omitempty"`
	Planned         *money.Money `json:"planned,omitempty"`
	Drift           *money.Money `json:"drift,omitempty"`
}

type View struct {
	ID             string         `json:"id"`
	Kind           string         `json:"kind"`
	Name           string         `json:"name"`
	Creditor       string         `json:"creditor"`
	Timezone       string         `json:"timezone"`
	OpeningDate    string         `json:"opening_date"`
	OpeningBalance money.Money    `json:"opening_balance"`
	OpeningSource  string         `json:"opening_source"`
	CreditLimit    *money.Money   `json:"credit_limit,omitempty"`
	Revision       int64          `json:"revision"`
	Status         string         `json:"status"`
	Balance        Balance        `json:"balance"`
	Schedule       Version        `json:"schedule"`
	Next           *Item          `json:"next,omitempty"`
	Overdue        money.Money    `json:"overdue"`
	InterestPaid   money.Money    `json:"interest_paid"`
	FeesPaid       money.Money    `json:"fees_paid"`
	PenaltiesPaid  money.Money    `json:"penalties_paid"`
	PlannedCharges money.Money    `json:"planned_charges"`
	LastFact       *Fact          `json:"last_fact,omitempty"`
	Statement      *CardStatement `json:"statement,omitempty"`
	GraceStatus    string         `json:"grace_status,omitempty"`
	Warnings       []string       `json:"warnings"`
	CreatedAt      time.Time      `json:"created_at"`
}

type MonthlyObligations struct {
	Due            money.Money `json:"due"`
	Unpaid         money.Money `json:"unpaid"`
	Income         money.Money `json:"income"`
	IncomeSource   string      `json:"income_source"`
	BurdenStatus   string      `json:"burden_status"`
	BurdenPercent  *string     `json:"burden_percent"`
	UnknownMinimum bool        `json:"unknown_minimum"`
}

type Dashboard struct {
	PlannedChargesComplete bool `json:"planned_charges_complete"`
	MonthlyObligations
	Month          string      `json:"month"`
	TotalDebt      money.Money `json:"total_debt"`
	Payments       money.Money `json:"payments"`
	Principal      money.Money `json:"principal"`
	Interest       money.Money `json:"interest"`
	Fees           money.Money `json:"fees"`
	Penalties      money.Money `json:"penalties"`
	Overdue        money.Money `json:"overdue"`
	PlannedCharges money.Money `json:"planned_charges"`
	Next           *Item       `json:"next,omitempty"`
	NextDebtID     string      `json:"next_debt_id,omitempty"`
}

type Comparison struct {
	Left      Scenario `json:"left"`
	Right     Scenario `json:"right"`
	SameBasis bool     `json:"same_basis"`
}
