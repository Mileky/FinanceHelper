package debts

import (
	"context"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/platform/validation"
)

func ImportPurchase(ctx context.Context, u daily.Session, store Store, m daily.Metadata, id string, in PurchaseInput) (View, error) {
	if err := in.validate(); err != nil {
		return View{}, err
	}
	return importCard(ctx, u, store, m, id, "card-purchase", in.ExpectedRevision, in, purchaseChange(in))
}

func ImportRefund(ctx context.Context, u daily.Session, store Store, m daily.Metadata, id string, in RefundInput) (View, error) {
	if err := in.validate(); err != nil {
		return View{}, err
	}
	if in.AccountID != "" {
		return View{}, invalid("account_id", validation.Unexpected)
	}
	return importCard(ctx, u, store, m, id, "card-refund", in.ExpectedRevision, in, refundChange(in))
}

func importCard(ctx context.Context, u daily.Session, store Store, m daily.Metadata, id, scope string, revision int64, input any, fn edit) (View, error) {
	if !ledger.ValidID(id) {
		return View{}, invalid("card_id", validation.InvalidID)
	}
	if revision < 1 {
		return View{}, invalid("expected_revision", validation.Positive)
	}
	payload := struct {
		ID    string
		Input any
	}{id, input}
	v, err := daily.ExecuteImport(ctx, u, m, scope, payload, func(ctx context.Context, command daily.Session) (View, error) {
		s := session{Session: command, store: store}
		return s.change(ctx, id, revision, fn)
	})
	return v, commandError(err)
}
