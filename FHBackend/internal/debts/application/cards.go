package debts

import (
	"context"
	"strings"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (in PurchaseInput) validate() error {
	if !in.Amount.IsPositive() {
		return invalid("amount", validation.Positive)
	}
	if in.Allocations != nil && len(in.Allocations) == 0 {
		return invalid("allocations", validation.Required)
	}
	return nil
}

func (s *Service) Purchase(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in PurchaseInput) (View, error) {
	if err := in.validate(); err != nil {
		return View{}, err
	}
	return s.change(ctx, p, m, "purchase", id, in, in.ExpectedRevision, purchaseChange(in))
}

func purchaseChange(in PurchaseInput) edit {
	return func(ctx context.Context, u session, d *Debt) error {
		if d.Kind != "CARD" {
			return daily.ErrConflict
		}
		f := Fact{ID: u.CommandID, Kind: purchase, Revision: d.Revision, Amount: in.Amount, BusinessDate: in.BusinessDate,
			Description: strings.TrimSpace(in.Description), Merchant: strings.TrimSpace(in.Merchant), MCC: in.MCC,
			ExternalID: in.ExternalID, Source: "USER", Reference: in.Reference, CreatedAt: u.At}
		if err := daily.ValidateOperationText(f.Description, f.Merchant, f.MCC); err != nil {
			return err
		}
		parts := in.Allocations
		if parts == nil {
			parts = []daily.AllocationInput{{Category: in.Category, Amount: in.Amount, Necessity: in.Necessity}}
		} else if in.Category != (daily.CategoryRef{}) {
			return invalid("category", validation.Unexpected)
		} else if in.Necessity != nil {
			return invalid("necessity", validation.Unexpected)
		}
		resolved, err := u.ExpenseParts(ctx, in.Amount, parts)
		if err != nil {
			if path, reason, ok := validation.Details(err); ok && in.Allocations == nil && path == "allocations[0].category" {
				return validation.Field(err, "category", reason)
			}
			return err
		}
		if len(resolved) == 1 {
			f.Category, f.Necessity = &resolved[0].Category, resolved[0].Necessity
		} else {
			f.Allocations = resolved
		}
		return u.post(ctx, d, f)
	}
}

func (f Fact) cardParts() []daily.Allocation {
	if f.Category == nil {
		return f.Allocations
	}
	return []daily.Allocation{{ID: f.ID, Amount: f.Amount, Category: *f.Category,
		Necessity: f.Necessity, OriginalAllocationID: f.PurchaseID}}
}

func (in RefundInput) validate() error {
	switch {
	case !in.Amount.IsPositive():
		return invalid("amount", validation.Positive)
	case !ledger.ValidID(in.PurchaseID):
		return invalid("purchase_id", validation.InvalidID)
	case in.Allocations != nil && len(in.Allocations) == 0:
		return invalid("allocations", validation.Required)
	}
	return nil
}

func (s *Service) Refund(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in RefundInput) (View, error) {
	if err := in.validate(); err != nil {
		return View{}, err
	}
	return s.change(ctx, p, m, "refund", id, in, in.ExpectedRevision, refundChange(in))
}

func refundChange(in RefundInput) edit {
	return func(ctx context.Context, u session, d *Debt) error {
		if d.Kind != "CARD" {
			return daily.ErrConflict
		}
		if in.AccountID != "" && !ledger.ValidID(in.AccountID) {
			return invalid("account_id", validation.InvalidID)
		}
		if in.AccountID != "" && in.BusinessDate > u.Today {
			return invalidBusinessDate(in.BusinessDate)
		}
		var original *Fact
		used := make(map[string]money.Money)
		for _, f := range d.Facts {
			if f.ID == in.PurchaseID && f.Kind == purchase {
				original = &f
			}
			if f.PurchaseID == in.PurchaseID && f.Kind == refund {
				for _, p := range f.cardParts() {
					v, err := used[p.OriginalAllocationID].Add(p.Amount)
					if err != nil {
						return err
					}
					used[p.OriginalAllocationID] = v
				}
			}
		}
		if original == nil {
			return daily.ErrNotFound
		}
		if original.BusinessDate > in.BusinessDate {
			return invalidBusinessDate(in.BusinessDate)
		}
		parts, err := daily.RefundAllocations(original.cardParts(), used, daily.RefundInput{Amount: in.Amount, Allocations: in.Allocations})
		if err != nil {
			return err
		}
		f := Fact{ID: u.CommandID, Kind: refund, Revision: d.Revision, Amount: in.Amount, BusinessDate: in.BusinessDate,
			AccountID: in.AccountID, PurchaseID: in.PurchaseID, ExternalID: in.ExternalID, Source: "USER", Reference: in.Reference, CreatedAt: u.At}
		if original.Category != nil {
			f.Category, f.Necessity = original.Category, original.Necessity
		} else {
			f.Allocations = parts
		}
		return u.post(ctx, d, f)
	}
}

func (s *Service) PreviewStatement(
	ctx context.Context, p identity.Principal, id string, in StatementInput,
) (StatementPreview, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (StatementPreview, error) {
		d, err := u.read(ctx, id, false)
		if err != nil {
			return StatementPreview{}, err
		}
		today, err := localDate(d.Timezone, u.At)
		if err != nil {
			return StatementPreview{}, err
		}
		if d.Revision != in.ExpectedRevision {
			return StatementPreview{}, daily.ErrConflict
		}
		return d.previewStatement(in, today)
	})
}

func (s *Service) Statement(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in StatementInput) (View, error) {
	return s.change(ctx, p, m, "statement", id, in, in.ExpectedRevision, func(_ context.Context, u session, d *Debt) error {
		preview, err := d.previewStatement(in, u.debtToday)
		if err != nil {
			return err
		}
		if preview.RequiresSelection {
			return daily.ErrConflict
		}
		card := in.Statement
		f := Fact{ID: u.CommandID, Kind: statement, Revision: d.Revision, BusinessDate: in.BusinessDate,
			Source: verified, Reference: in.Reference, Statement: &card, ExternalID: in.ExternalID, CreatedAt: u.At}
		if card.MinimumPayment != nil && card.MinimumPayment.IsPositive() {
			prev := d.latest()
			v := Version{Revision: d.Revision, Terms: prev.Terms, Source: statement, Reference: in.Reference,
				SourceDate: in.BusinessDate, EffectiveFrom: in.BusinessDate, CreatedAt: u.At,
				Assumptions: []string{}, Items: append([]Item{}, prev.Items...)}
			row := Item{ID: newID(), Source: statement, DueDate: card.DueDate, Amount: *card.MinimumPayment}
			if len(preview.MatchedPaymentIDs) > 0 {
				f.MatchedPaymentIDs = preview.MatchedPaymentIDs
				f.MatchedInstallmentID = row.ID
			}
			v.Items = append(v.Items, row)
			d.Versions = append(d.Versions, v)
		}
		d.Facts = append(d.Facts, f)
		return nil
	})
}

func (in StatementInput) validate() error {
	if !validText(in.Reference, 200) {
		return invalid("reference", validation.Invalid)
	}
	for _, pair := range []struct {
		amount                 *money.Money
		date                   string
		amountField, dateField string
	}{
		{in.Statement.MinimumPayment, in.Statement.DueDate, "statement.minimum_payment", "statement.due_date"},
		{in.Statement.GraceAmount, in.Statement.GraceUntil, "statement.grace_amount", "statement.grace_until"},
	} {
		switch {
		case pair.amount == nil && pair.date == "":
			continue
		case pair.amount == nil:
			return invalid(pair.amountField, validation.Required)
		case pair.date == "":
			return invalid(pair.dateField, validation.Required)
		case !ledger.ValidDate(pair.date):
			return invalid(pair.dateField, validation.InvalidDate)
		case pair.date < in.BusinessDate:
			return invalid(pair.dateField, validation.OutOfRange)
		case pair.amount.Kopecks() < 0:
			return invalid(pair.amountField, validation.NonNegative)
		}
	}
	return nil
}

func (d Debt) previewStatement(in StatementInput, today string) (StatementPreview, error) {
	out := StatementPreview{Candidates: []string{}, MatchedPaymentIDs: []string{}}
	card := in.Statement
	if err := in.validate(); err != nil {
		return out, err
	}
	if d.Kind != "CARD" || d.Closed {
		return out, daily.ErrConflict
	}
	if err := d.checkFact(Fact{BusinessDate: in.BusinessDate, ExternalID: in.ExternalID}, today); err != nil {
		return out, err
	}
	for _, old := range d.Facts {
		if old.Kind == statement && old.BusinessDate >= in.BusinessDate {
			return out, daily.ErrConflict
		}
	}
	if card.MinimumPayment == nil || card.MinimumPayment.IsZero() {
		if in.PaymentIDs != nil && len(*in.PaymentIDs) > 0 {
			return out, invalid("payment_ids", validation.Unexpected)
		}
		return out, nil
	}
	prev := d.latest()
	if prev.EffectiveFrom > in.BusinessDate || len(prev.Items) > 0 && prev.Items[len(prev.Items)-1].DueDate >= card.DueDate {
		return out, daily.ErrConflict
	}
	out.Remaining = *card.MinimumPayment
	matched := d.statementLinks()
	available := make(map[string]Fact)
	for _, f := range d.Facts {
		if f.Kind != payment || f.InstallmentID != "" || matched[f.ID] != "" || f.BusinessDate < in.BusinessDate {
			continue
		}
		out.Candidates = append(out.Candidates, f.ID)
		available[f.ID] = f
	}
	selected := out.Candidates
	if in.PaymentIDs != nil {
		selected = *in.PaymentIDs
	} else if len(selected) > 1 || len(selected) == 1 && available[selected[0]].BusinessDate > card.DueDate {
		out.RequiresSelection = true
		return out, nil
	}
	for _, id := range selected {
		f, ok := available[id]
		if !ok || out.Remaining.IsZero() {
			return out, daily.ErrConflict
		}
		delete(available, id)
		out.MatchedPaymentIDs = append(out.MatchedPaymentIDs, id)
		if f.Amount.Compare(out.Remaining) >= 0 {
			out.Remaining = money.Money{}
		} else {
			out.Remaining, _ = out.Remaining.Sub(f.Amount)
		}
	}
	out.Applied, _ = card.MinimumPayment.Sub(out.Remaining)
	return out, nil
}

func (d Debt) statementLinks() map[string]string {
	links := make(map[string]string)
	for _, f := range d.Facts {
		for _, id := range f.MatchedPaymentIDs {
			links[id] = f.MatchedInstallmentID
		}
	}
	return links
}

func (d Debt) grace(today string) (*CardStatement, string) {
	card, _, status := d.statementProgress(today)
	return card, status
}

func (d Debt) statementProgress(today string) (*CardStatement, money.Money, string) {
	for i := len(d.Facts) - 1; i >= 0; i-- {
		f := d.Facts[i]
		if f.Kind != statement || f.BusinessDate > today {
			continue
		}
		c := f.Statement
		if c.GraceAmount == nil {
			return c, money.Money{}, "UNKNOWN"
		}
		left := *c.GraceAmount
		for _, p := range d.Facts {
			if p.Kind == payment && p.BusinessDate >= f.BusinessDate && p.BusinessDate <= c.GraceUntil && p.BusinessDate <= today {
				if p.Amount.Compare(left) >= 0 {
					return c, money.Money{}, "COVERED"
				}
				left, _ = left.Sub(p.Amount)
			}
		}
		if left.IsZero() {
			return c, left, "COVERED"
		}
		if today > c.GraceUntil {
			return c, left, "EXPIRED"
		}
		return c, left, "PENDING"
	}
	return nil, money.Money{}, "UNKNOWN"
}
