package debts

import (
	"context"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

type PaymentFilter struct {
	daily.Filter
	PaymentID, AccountID, BusinessDate string
	Amount                             money.Money
}

type PaymentMatch struct {
	ID           string      `json:"id"`
	DebtID       string      `json:"debt_id"`
	Name         string      `json:"name"`
	Creditor     string      `json:"creditor"`
	BusinessDate string      `json:"business_date"`
	Amount       money.Money `json:"amount"`
	Split        *Breakdown  `json:"split,omitempty"`
	Reversed     bool        `json:"reversed"`
}

func (f PaymentFilter) validate() error {
	if f.PaymentID != "" {
		if !ledger.ValidID(f.PaymentID) {
			return invalid("payment_id", validation.InvalidID)
		}
		if f.AccountID != "" || f.BusinessDate != "" || !f.Amount.IsZero() || f.Cursor != "" {
			return invalid("payment_id", validation.Unexpected)
		}
		return nil
	}
	if !ledger.ValidID(f.AccountID) {
		return invalid("account_id", validation.InvalidID)
	}
	if !ledger.ValidDate(f.BusinessDate) {
		return invalidBusinessDate(f.BusinessDate)
	}
	if !f.Amount.IsPositive() {
		return invalid("amount", validation.OutOfRange)
	}
	return nil
}

func (s *Service) FindPayments(ctx context.Context, p identity.Principal, f PaymentFilter) (daily.Page[PaymentMatch], error) {
	if err := f.validate(); err != nil {
		return daily.Page[PaymentMatch]{}, err
	}
	return inTransaction(ctx, s.work.WithinSnapshot, p, func(ctx context.Context, u session) (daily.Page[PaymentMatch], error) {
		return u.store.FindPayments(ctx, u.Owner, f)
	})
}
