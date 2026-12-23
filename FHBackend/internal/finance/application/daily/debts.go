package daily

import (
	"context"

	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
)

func (u Session) DebtOffset(ctx context.Context, code string) (ledger.Account, error) {
	if !ledger.ValidID(u.CommandID) {
		return ledger.Account{}, ErrInvalid
	}
	return u.technical(ctx, code)
}

func (u Session) ReclassifyPayment(ctx context.Context, id string, revision int64, account, date string, amount money.Money) error {
	if !ledger.ValidID(u.CommandID) || !ledger.ValidID(id) || revision < 1 {
		return ErrInvalid
	}
	op, err := u.lockRevision(ctx, id, revision)
	if err != nil {
		return err
	}
	if op.Kind != Expense || op.AccountID != account || op.BusinessDate != date || op.Amount != amount {
		return ErrConflict
	}
	if err := u.requireNoRefunds(ctx, id); err != nil {
		return err
	}
	after := op
	after.Deleted = true
	after.Revision++
	_, err = u.apply(ctx, &op, after, "DELETED")
	return err
}
