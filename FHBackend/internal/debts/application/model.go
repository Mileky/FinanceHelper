package debts

import (
	"time"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
)

type Debt struct {
	ID               string       `json:"id"`
	Kind             string       `json:"kind"`
	Name             string       `json:"name"`
	Creditor         string       `json:"creditor"`
	Timezone         string       `json:"timezone"`
	OpeningDate      string       `json:"opening_date"`
	OpeningBalance   money.Money  `json:"opening_balance"`
	OpeningSource    string       `json:"opening_source"`
	CreditLimit      *money.Money `json:"credit_limit,omitempty"`
	LedgerBalance    money.Money  `json:"ledger_balance"`
	Revision         int64        `json:"revision"`
	Closed           bool         `json:"closed"`
	Versions         []Version    `json:"versions"`
	Facts            []Fact       `json:"facts"`
	ReversedPayments []Fact       `json:"-"`
}

type Breakdown struct {
	Principal money.Money `json:"principal"`
	Interest  money.Money `json:"interest"`
	Fees      money.Money `json:"fees"`
	Penalties money.Money `json:"penalties"`
}

type Item struct {
	ID        string       `json:"id"`
	DueDate   string       `json:"due_date"`
	Amount    money.Money  `json:"amount"`
	Split     *Breakdown   `json:"split,omitempty"`
	Balance   *money.Money `json:"balance,omitempty"`
	Source    string       `json:"source"`
	Paid      money.Money  `json:"paid"`
	Remaining money.Money  `json:"remaining"`
	Status    string       `json:"status"`
}

type Version struct {
	Revision          int64          `json:"revision"`
	CalculatorVersion string         `json:"calculator_version,omitempty"`
	EffectiveFrom     string         `json:"effective_from"`
	Source            string         `json:"source"`
	Reference         string         `json:"reference,omitempty"`
	SourceDate        string         `json:"source_date,omitempty"`
	Terms             debtcalc.Terms `json:"terms"`
	Items             []Item         `json:"items"`
	Assumptions       []string       `json:"assumptions"`
	Difference        *money.Money   `json:"difference,omitempty"`
	Alternative       *debtcalc.Plan `json:"alternative,omitempty"`
	CreatedAt         time.Time      `json:"created_at"`
}

type CardStatement struct {
	DueDate        string       `json:"due_date,omitempty"`
	MinimumPayment *money.Money `json:"minimum_payment,omitempty"`
	GraceUntil     string       `json:"grace_until,omitempty"`
	GraceAmount    *money.Money `json:"grace_amount,omitempty"`
}

type Fact struct {
	Reversal             *PaymentReversal        `json:"reversal,omitempty"`
	ReplacesPaymentID    string                  `json:"replaces_payment_id,omitempty"`
	MatchedPaymentIDs    []string                `json:"matched_payment_ids,omitempty"`
	MatchedInstallmentID string                  `json:"matched_installment_id,omitempty"`
	ID                   string                  `json:"id"`
	Kind                 string                  `json:"kind"`
	Revision             int64                   `json:"revision"`
	BusinessDate         string                  `json:"business_date"`
	Amount               money.Money             `json:"amount"`
	Split                *Breakdown              `json:"split,omitempty"`
	EarlyAmount          money.Money             `json:"early_amount"`
	EarlyOption          string                  `json:"early_option,omitempty"`
	AccountID            string                  `json:"account_id,omitempty"`
	InstallmentID        string                  `json:"installment_id,omitempty"`
	PurchaseID           string                  `json:"purchase_id,omitempty"`
	Category             *daily.CategorySnapshot `json:"category,omitempty"`
	Allocations          []daily.Allocation      `json:"allocations,omitempty"`
	Description          string                  `json:"description,omitempty"`
	Merchant             string                  `json:"merchant,omitempty"`
	MCC                  string                  `json:"mcc,omitempty"`
	Necessity            bool                    `json:"necessity"`
	LedgerTransactionID  string                  `json:"ledger_transaction_id,omitempty"`
	ExternalID           string                  `json:"external_id,omitempty"`
	OperationID          string                  `json:"operation_id,omitempty"`
	Source               string                  `json:"source"`
	Reference            string                  `json:"reference,omitempty"`
	Statement            *CardStatement          `json:"statement,omitempty"`
	ConfirmedBalance     *money.Money            `json:"confirmed_balance,omitempty"`
	CreatedAt            time.Time               `json:"created_at"`
}

type Scenario struct {
	PlanBasis         string                    `json:"plan_basis,omitempty"`
	PlanResource      *PlanResource             `json:"plan_resource,omitempty"`
	ID                string                    `json:"id,omitempty"`
	ParentID          string                    `json:"parent_id,omitempty"`
	Name              string                    `json:"name"`
	CalculatorVersion string                    `json:"calculator_version"`
	Assumptions       debtcalc.ScenarioInput    `json:"assumptions"`
	Debts             []debtcalc.DebtSnapshot   `json:"debts"`
	Results           []debtcalc.ScenarioResult `json:"results"`
	AcceptedStrategy  string                    `json:"accepted_strategy,omitempty"`
	CreatedAt         time.Time                 `json:"created_at"`
}
