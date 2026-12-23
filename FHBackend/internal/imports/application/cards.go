package imports

import (
	"context"
	"errors"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/platform/validation"
)

type CardSource struct {
	Revision    int64
	OpeningDate string
}

func (d Decision) sourceKey() string {
	if d.CardID != "" {
		return "card:" + d.CardID
	}
	return d.AccountID
}

func (u session) card(ctx context.Context, id string) (CardSource, error) {
	if !ledger.ValidID(id) {
		return CardSource{}, validation.Field(daily.ErrInvalid, "card_id", validation.InvalidID)
	}
	return u.store.Card(ctx, u.Owner, id)
}

func (u session) validateCard(ctx context.Context, r *Row) error {
	d, x := &r.Decision, r.Original
	if d.TargetAccountID != "" || d.PairNumber < 0 || d.PairNumber != 0 && (d.Kind != DebtPayment || d.Action != Create) ||
		d.OccurrenceID != "" || d.OccurrenceRevision != 0 || d.DebtID != "" ||
		d.Kind != CardRefund && (d.PurchaseID != "" || d.PurchaseNumber != 0 || d.RefundParts != nil) ||
		d.Kind != DebtPayment && (d.AccountID != "" || d.Split != nil || d.InstallmentID != "" || d.AllocationConfirmation != "") ||
		d.Kind != CardPurchase && d.Category != nil {
		return validation.Field(daily.ErrInvalid, "kind", validation.Mismatch)
	}
	switch d.Kind {
	case CardPurchase:
		if x.Direction != daily.Expense {
			return validation.Field(daily.ErrInvalid, "kind", validation.Mismatch)
		}
	case CardRefund, DebtPayment:
		if x.Direction != daily.Income {
			return validation.Field(daily.ErrInvalid, "kind", validation.Mismatch)
		}
	default:
		return validation.Field(daily.ErrInvalid, "kind", validation.Invalid)
	}
	card, err := u.card(ctx, d.CardID)
	if err != nil {
		return err
	}
	if d.Date < card.OpeningDate {
		return daily.ErrBeforeOpening
	}
	if d.DebtRevision != 0 && d.DebtRevision != card.Revision {
		return daily.ErrConflict
	}
	d.DebtRevision = card.Revision
	if d.Action == Link {
		if !ledger.ValidID(d.FactID) || d.AccountID != "" || d.Category != nil || d.PurchaseID != "" || d.PurchaseNumber != 0 ||
			d.RefundParts != nil || d.InstallmentID != "" || d.Split != nil || d.AllocationConfirmation != "" {
			return validation.Field(daily.ErrInvalid, "fact_id", validation.Invalid)
		}
		return u.store.ValidateLink(ctx, u.Owner, *r)
	}
	if d.FactID != "" {
		return validation.Field(daily.ErrInvalid, "fact_id", validation.Unexpected)
	}
	switch d.Kind {
	case CardPurchase:
		if d.Category == nil {
			return validation.Field(daily.ErrInvalid, "category", validation.Required)
		}
		_, err := u.Snapshot(ctx, daily.Expense, *d.Category)
		if errors.Is(err, daily.ErrInvalid) {
			return validation.Field(err, "category", validation.Invalid)
		}
		return err
	case CardRefund:
		if d.PurchaseNumber != 0 {
			if d.PurchaseNumber < 1 || d.PurchaseNumber >= d.Number || d.PurchaseID != "" {
				return validation.Field(daily.ErrInvalid, "purchase_number", validation.Invalid)
			}
		} else if !ledger.ValidID(d.PurchaseID) {
			return validation.Field(daily.ErrInvalid, "purchase_id", validation.InvalidID)
		}
	case DebtPayment:
		switch {
		case d.AccountID == "":
			return validation.Field(daily.ErrInvalid, "account_id", validation.Required)
		case d.Split == nil:
			return validation.Field(daily.ErrInvalid, "split", validation.Required)
		case !d.Split.Valid(x.Amount):
			return validation.Field(daily.ErrInvalid, "split", validation.Mismatch)
		case d.InstallmentID != "" && !ledger.ValidID(d.InstallmentID):
			return validation.Field(daily.ErrInvalid, "installment_id", validation.InvalidID)
		}
	}
	return nil
}

func checkCardReferences(rows map[int]*Row) error {
	for _, r := range rows {
		d := r.Decision
		if r.Status != Ready || d.PurchaseNumber == 0 {
			continue
		}
		original := rows[d.PurchaseNumber]
		if original == nil || original.Decision.CardID != d.CardID || original.Original.Direction != daily.Expense ||
			original.Decision.Date > d.Date || original.Original.Amount.Compare(r.Original.Amount) < 0 ||
			original.FactID == "" && (original.Status != Ready || original.Decision.Kind != CardPurchase) {
			return daily.ErrInvalid
		}
	}
	return nil
}

func postCard(ctx context.Context, p Ports, u daily.Session, m daily.Metadata, b Batch, r Row) (string, error) {
	d, x := r.Decision, r.Original
	revision, err := p.Store.CardPostingRevision(ctx, b, d)
	if err != nil {
		return "", err
	}
	var v debts.View
	switch d.Kind {
	case CardPurchase:
		if d.Category == nil {
			return "", daily.ErrInvalid
		}
		v, err = debts.ImportPurchase(ctx, u, p.Debts, m, d.CardID, debts.PurchaseInput{
			ExpectedRevision: revision, BusinessDate: d.Date, Amount: x.Amount, Category: *d.Category,
			Description: x.Description, Merchant: x.Merchant, MCC: x.MCC,
		})
	case CardRefund:
		if d.PurchaseNumber != 0 {
			d.PurchaseID, err = p.Store.CardPurchaseID(ctx, b, d)
			if err != nil {
				return "", err
			}
		}
		v, err = debts.ImportRefund(ctx, u, p.Debts, m, d.CardID, debts.RefundInput{
			ExpectedRevision: revision, BusinessDate: d.Date, Amount: x.Amount, PurchaseID: d.PurchaseID, Allocations: d.RefundParts,
		})
	case DebtPayment:
		v, err = debts.ImportPayment(ctx, u, p.Debts, m, d.CardID, debts.PaymentInput{
			ExpectedRevision: revision, BusinessDate: d.Date, AccountID: d.AccountID,
			Amount: x.Amount, InstallmentID: d.InstallmentID, Split: d.Split, Source: "USER",
		})
	default:
		return "", daily.ErrInvalid
	}
	if err != nil {
		return "", err
	}
	if v.LastFact == nil {
		return "", daily.ErrConflict
	}
	return v.LastFact.ID, nil
}
