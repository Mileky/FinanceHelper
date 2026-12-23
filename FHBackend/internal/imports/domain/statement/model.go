package statement

import (
	"errors"

	"FinanceHelperBackend/internal/finance/domain/money"
)

const (
	MaxBytes    = 20 << 20
	MaxRows     = 10_000
	MaxColumns  = 256
	PreviewSize = 100
)

var (
	ErrLimit   = errors.New("statement exceeds limits")
	ErrFormat  = errors.New("invalid or unsafe statement")
	ErrMapping = errors.New("invalid statement options or mapping")
)

type Options struct {
	Sheet     string `json:"sheet,omitempty"`
	Delimiter string `json:"delimiter,omitempty"`
	Encoding  string `json:"encoding,omitempty"`
	HeaderRow int    `json:"header_row,omitempty"`
}

type Mapping struct {
	Date            int  `json:"date"`
	Amount          int  `json:"amount,omitempty"`
	Income          int  `json:"income,omitempty"`
	Expense         int  `json:"expense,omitempty"`
	Description     int  `json:"description,omitempty"`
	Merchant        int  `json:"merchant,omitempty"`
	MCC             int  `json:"mcc,omitempty"`
	ExternalID      int  `json:"external_id,omitempty"`
	Account         int  `json:"account,omitempty"`
	Currency        int  `json:"currency,omitempty"`
	PositiveExpense bool `json:"positive_expense,omitempty"`
}

type Inspection struct {
	Format   string   `json:"format"`
	Options  Options  `json:"options"`
	Sheets   []string `json:"sheets"`
	Headers  []string `json:"headers"`
	RowCount int      `json:"row_count"`
}

type Row struct {
	Number      int         `json:"number"`
	Date        string      `json:"date"`
	Amount      money.Money `json:"amount"`
	Direction   string      `json:"direction"`
	Description string      `json:"description,omitempty"`
	Merchant    string      `json:"merchant,omitempty"`
	MCC         string      `json:"mcc,omitempty"`
	ExternalID  string      `json:"external_id,omitempty"`
	Account     string      `json:"account,omitempty"`
	Errors      []string    `json:"errors"`
}
