package debts

import (
	"context"
	"slices"
	"time"

	finance "FinanceHelperBackend/internal/finance/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

type PaymentReversal struct {
	Revision              int64     `json:"revision"`
	ReversalTransactionID string    `json:"reversal_transaction_id"`
	Reason                string    `json:"reason"`
	ReplacementID         string    `json:"replacement_id,omitempty"`
	CreatedAt             time.Time `json:"created_at"`
}

type ReversePaymentInput struct {
	ExpectedRevision int64  `json:"expected_revision"`
	Reason           string `json:"reason"`
	Confirm          bool   `json:"confirm"`
}

type CorrectPaymentInput struct {
	PaymentInput
	Reason  string `json:"reason"`
	Confirm bool   `json:"confirm"`
}

func (s *Service) ReversePayment(ctx context.Context, p identity.Principal, m daily.Metadata, id, paymentID string, in ReversePaymentInput) (View, error) {
	return s.revisePayment(ctx, p, m, id, paymentID, in, nil)
}

func (s *Service) CorrectPayment(ctx context.Context, p identity.Principal, m daily.Metadata, id, paymentID string, in CorrectPaymentInput) (View, error) {
	if err := validatePayment(in.PaymentInput); err != nil {
		return View{}, err
	}
	if in.OperationID != "" {
		return View{}, invalid("operation_id", validation.Unexpected)
	}
	reversal := ReversePaymentInput{ExpectedRevision: in.ExpectedRevision, Reason: in.Reason, Confirm: in.Confirm}
	return s.revisePayment(ctx, p, m, id, paymentID, reversal, &in.PaymentInput)
}

func (s *Service) revisePayment(ctx context.Context, p identity.Principal, m daily.Metadata, id, paymentID string, in ReversePaymentInput, next *PaymentInput) (View, error) {
	switch {
	case !ledger.ValidID(id):
		return View{}, invalid("id", validation.InvalidID)
	case !ledger.ValidID(paymentID):
		return View{}, invalid("payment_id", validation.InvalidID)
	case !in.Confirm:
		return View{}, invalid("confirm", validation.Invalid)
	case !validText(in.Reason, 500):
		return View{}, invalid("reason", validation.Invalid)
	case in.ExpectedRevision < 1:
		return View{}, invalid("expected_revision", validation.Positive)
	}
	scope := "reverse_payment"
	if next != nil {
		scope = "correct_payment"
	}
	payload := struct {
		PaymentID string
		Reversal  ReversePaymentInput
		Next      *PaymentInput
	}{paymentID, in, next}
	return mutate(ctx, s, p, m, scope, id, payload, func(ctx context.Context, u session) (View, error) {
		var replacement *PaymentInput
		if next != nil {
			attempt := *next
			replacement = &attempt
		}
		reverse := func(ctx context.Context, u session, d *Debt) error {
			return u.reversePayment(ctx, d, paymentID, in.Reason, replacement)
		}
		v, err := u.change(ctx, id, in.ExpectedRevision, reverse)
		if err != nil || replacement == nil {
			return v, err
		}
		return u.change(ctx, id, v.Revision, paymentChange(*replacement))
	})
}

func (d Debt) reversiblePayment(id string) (Fact, error) {
	idx := slices.IndexFunc(d.Facts, func(f Fact) bool { return f.ID == id && f.Kind == payment })
	if idx < 0 {
		if slices.ContainsFunc(d.ReversedPayments, func(f Fact) bool { return f.ID == id }) {
			return Fact{}, daily.ErrConflict
		}
		return Fact{}, daily.ErrNotFound
	}
	f := d.Facts[idx]
	if idx != len(d.Facts)-1 || d.scheduleChangedAfter(f.Revision) {
		return Fact{}, daily.ErrConflict
	}
	return f, nil
}

func (d Debt) scheduleChangedAfter(revision int64) bool {
	if d.latest().Revision <= revision {
		return false
	}
	void := make(map[int64]bool)
	for _, f := range d.ReversedPayments {
		if f.EarlyAmount.IsPositive() {
			void[f.Revision], void[f.Reversal.Revision] = true, true
		}
	}
	for _, v := range slices.Backward(d.Versions) {
		if v.Revision <= revision {
			break
		}
		if !void[v.Revision] {
			return true
		}
	}
	return false
}

func (u session) reversePayment(ctx context.Context, d *Debt, id, reason string, next *PaymentInput) error {
	f, err := d.reversiblePayment(id)
	if err != nil {
		return err
	}
	ids := []string{f.AccountID}
	if next != nil && next.AccountID != f.AccountID {
		ids = append(ids, next.AccountID)
	}
	accounts, err := u.Accounts.LockAccounts(ctx, u.Owner, ids)
	if err != nil {
		return err
	}
	for _, id := range ids {
		a, ok := accounts[id]
		if !ok {
			return daily.ErrNotFound
		}
		if a.Archived {
			return daily.ErrArchived
		}
	}
	res, err := u.Ledger.Apply(ctx, u.Actor, finance.Command{Kind: finance.Reverse,
		Meta: u.metadata("debt.payment.reverse"), OriginalID: f.LedgerTransactionID})
	if err != nil {
		return err
	}
	f.Reversal = &PaymentReversal{Revision: d.Revision, Reason: reason, CreatedAt: u.At, ReversalTransactionID: res.ReversalID}
	if next != nil {
		f.Reversal.ReplacementID = u.CommandID
	}
	d.ReversedPayments = append(d.ReversedPayments, f)
	d.Facts = d.Facts[:len(d.Facts)-1]
	if f.EarlyAmount.IsPositive() {
		return d.restoreSchedule(f, u.At, next)
	}
	return nil
}

func (d *Debt) restoreSchedule(f Fact, at time.Time, next *PaymentInput) error {
	current := d.latest()
	idx := slices.IndexFunc(d.Versions, func(v Version) bool { return v.Revision == f.Revision })
	if idx < 1 || d.Versions[idx].Source != "EARLY" {
		return daily.ErrConflict
	}
	active := make(map[string]bool, len(current.Items))
	for _, row := range current.Items {
		active[row.ID] = true
	}
	v := d.Versions[idx-1]
	v.Revision, v.CreatedAt = d.Revision, at
	v.Items = slices.Clone(v.Items)
	for i := range v.Items {
		id := v.Items[i].ID
		if !active[id] {
			v.Items[i].ID = newID()
			if next != nil && next.InstallmentID == id {
				next.InstallmentID = v.Items[i].ID
			}
		}
	}
	d.Versions = append(d.Versions, v)
	return nil
}
