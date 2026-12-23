package debts

import (
	"context"
	"slices"
	"time"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (d Debt) remainingSplit(row Item) *Breakdown {
	if row.Split == nil {
		return nil
	}
	left := *row.Split
	if row.Paid.IsZero() {
		return &left
	}
	if row.Remaining.IsZero() {
		return &Breakdown{}
	}
	for _, f := range d.Facts {
		if f.Kind != payment || f.InstallmentID != row.ID {
			continue
		}
		principal, _ := f.Split.Principal.Sub(f.EarlyAmount)
		for _, p := range []struct {
			value *money.Money
			paid  money.Money
		}{
			{&left.Principal, principal}, {&left.Interest, f.Split.Interest}, {&left.Fees, f.Split.Fees}, {&left.Penalties, f.Split.Penalties},
		} {
			if p.value.Compare(p.paid) < 0 {
				return nil
			}
			*p.value, _ = p.value.Sub(p.paid)
		}
	}
	return &left
}

func (d Debt) paymentTarget(in PaymentInput, debtToday, accountToday string) (*Item, error) {
	if err := d.checkDate(in.BusinessDate, min(debtToday, accountToday)); err != nil {
		return nil, err
	}
	switch {
	case !in.Amount.IsPositive():
		return nil, invalid("amount", validation.Positive)
	case in.EarlyAmount.Kopecks() < 0:
		return nil, invalid("early_amount", validation.NonNegative)
	case in.EarlyAmount.Compare(in.Amount) > 0:
		return nil, invalid("early_amount", validation.OutOfRange)
	case in.EarlyOption != "" && in.EarlyAmount.IsZero():
		return nil, invalid("early_option", validation.Unexpected)
	case d.Kind == "CARD" && in.EarlyAmount.IsPositive():
		return nil, invalid("early_amount", validation.Unexpected)
	}
	terms := d.latest().Terms
	allowed := in.EarlyOption == debtcalc.Lower && terms.AllowLower ||
		in.EarlyOption == debtcalc.Shorten && terms.AllowShorten
	if in.EarlyOption != "" && !allowed {
		return nil, invalid("early_option", validation.Invalid)
	}
	regular, _ := in.Amount.Sub(in.EarlyAmount)
	if in.InstallmentID != "" && !ledger.ValidID(in.InstallmentID) {
		return nil, invalid("installment_id", validation.InvalidID)
	}
	if in.InstallmentID != "" && regular.IsZero() {
		return nil, invalid("installment_id", validation.Unexpected)
	}
	v, err := d.progress(d.latest(), debtToday)
	if err != nil {
		return nil, err
	}
	for _, it := range v.Items {
		if it.Remaining.IsZero() {
			continue
		}
		if in.InstallmentID == "" && regular.IsPositive() {
			return nil, daily.ErrConflict
		}
		if it.ID != in.InstallmentID {
			continue
		}
		if d.Kind != "CARD" && regular.Compare(it.Remaining) > 0 {
			return nil, daily.ErrConflict
		}
		return &it, nil
	}
	if in.InstallmentID != "" {
		return nil, daily.ErrConflict
	}
	return nil, nil
}

func (s *Service) Propose(ctx context.Context, p identity.Principal, id string, in PaymentInput) (Proposal, error) {
	if in.ExpectedRevision < 1 {
		return Proposal{}, invalid("expected_revision", validation.Positive)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Proposal, error) {
		d, err := u.read(ctx, id, false)
		if err != nil {
			return Proposal{}, err
		}
		if d.Closed || d.Revision != in.ExpectedRevision {
			return Proposal{}, daily.ErrConflict
		}
		today, err := localDate(d.Timezone, u.At)
		if err != nil {
			return Proposal{}, err
		}
		row, err := d.paymentTarget(in, today, u.Today)
		if err != nil {
			return Proposal{}, err
		}
		result := Proposal{Amount: in.Amount, Source: estimated, Assumptions: []string{"REVIEW_REQUIRED"}}
		if in.EarlyAmount == in.Amount {
			result.Split = &Breakdown{Principal: in.Amount}
			return result, nil
		}
		var due *Breakdown
		if row != nil {
			due = d.remainingSplit(*row)
		}
		if due == nil {
			result.Source = "UNKNOWN"
			result.Assumptions = append(result.Assumptions, "UNKNOWN_ALLOCATION")
			return result, nil
		}
		rest, _ := in.Amount.Sub(in.EarlyAmount)
		split := Breakdown{}
		for _, part := range []struct {
			dst   *money.Money
			limit money.Money
		}{
			{&split.Penalties, due.Penalties}, {&split.Fees, due.Fees}, {&split.Interest, due.Interest},
		} {
			*part.dst = part.limit
			if rest.Compare(part.limit) < 0 {
				*part.dst = rest
			}
			rest, _ = rest.Sub(*part.dst)
		}
		split.Principal, _ = rest.Add(in.EarlyAmount)
		if row.Remaining != in.Amount {
			result.Assumptions = append(result.Assumptions, "CHARGES_FIRST")
		}
		result.Split = &split
		return result, nil
	})
}

func validatePayment(in PaymentInput) error {
	if !ledger.ValidID(in.AccountID) {
		return invalid("account_id", validation.InvalidID)
	}
	if in.Split == nil {
		return invalid("split", validation.Required)
	}
	if err := in.Split.validate(in.Amount); err != nil {
		return err
	}
	switch {
	case in.Split.Principal.Compare(in.EarlyAmount) < 0:
		return invalid("early_amount", validation.OutOfRange)
	case !slices.Contains([]string{"USER", verified, estimated}, in.Source):
		return invalid("source", validation.Invalid)
	case in.Source == verified && !validText(in.Reference, 200):
		return invalid("reference", validation.Invalid)
	case in.OperationID == "" && in.OperationRevision != 0:
		return invalid("operation_revision", validation.Unexpected)
	case in.ExpectedRevision < 1:
		return invalid("expected_revision", validation.Positive)
	}
	return nil
}

func (s *Service) Pay(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in PaymentInput) (View, error) {
	if err := validatePayment(in); err != nil {
		return View{}, err
	}
	return s.change(ctx, p, m, "payment", id, in, in.ExpectedRevision, paymentChange(in))
}

func ImportPayment(ctx context.Context, u daily.Session, store Store, m daily.Metadata, id string, in PaymentInput) (View, error) {
	if !ledger.ValidID(id) {
		return View{}, invalid("debt_id", validation.InvalidID)
	}
	if err := validatePayment(in); err != nil {
		return View{}, err
	}
	payload := struct {
		ID    string
		Input PaymentInput
	}{id, in}
	v, err := daily.ExecuteImport(ctx, u, m, "payment", payload, func(ctx context.Context, command daily.Session) (View, error) {
		s := session{Session: command, store: store}
		return s.change(ctx, id, in.ExpectedRevision, paymentChange(in))
	})
	return v, commandError(err)
}

func paymentChange(in PaymentInput) edit {
	return func(ctx context.Context, u session, d *Debt) error {
		if _, err := d.paymentTarget(in, u.debtToday, u.Today); err != nil {
			return err
		}
		f := Fact{
			ID: u.CommandID, Kind: payment, Revision: d.Revision, BusinessDate: in.BusinessDate,
			Amount: in.Amount, AccountID: in.AccountID, InstallmentID: in.InstallmentID,
			Split: in.Split, EarlyAmount: in.EarlyAmount, EarlyOption: in.EarlyOption,
			Source: in.Source, Reference: in.Reference, CreatedAt: u.At,
			OperationID: in.OperationID, ExternalID: in.ExternalID,
		}
		if in.OperationID != "" {
			if !ledger.ValidID(in.OperationID) {
				return invalid("operation_id", validation.InvalidID)
			}
			if in.OperationRevision < 1 {
				return invalid("operation_revision", validation.Positive)
			}
			if err := u.ReclassifyPayment(ctx, in.OperationID, in.OperationRevision, in.AccountID, in.BusinessDate, in.Amount); err != nil {
				return err
			}
		}
		if err := u.post(ctx, d, f); err != nil {
			return err
		}
		if in.EarlyAmount.IsPositive() {
			return d.reschedule(f, u.At)
		}
		return nil
	}
}

func installment(row Item, split *Breakdown) debtcalc.Installment {
	it := debtcalc.Installment{DueDate: row.DueDate, Amount: row.Remaining}
	if split != nil {
		it.Principal, it.Interest, it.Fees, it.Penalties = split.Principal, split.Interest, split.Fees, split.Penalties
	}
	if row.Balance != nil {
		it.Balance = *row.Balance
	}
	return it
}

func (d *Debt) reschedule(f Fact, at time.Time) error {
	prev := d.latest()
	if f.BusinessDate < prev.EffectiveFrom {
		return daily.ErrConflict
	}
	for _, old := range d.Facts {
		if old.BusinessDate > f.BusinessDate {
			return daily.ErrConflict
		}
	}
	prev, err := d.progress(prev, f.BusinessDate)
	if err != nil {
		return err
	}
	v := Version{Revision: d.Revision, Source: "EARLY", Terms: prev.Terms, EffectiveFrom: f.BusinessDate, CreatedAt: at, Items: []Item{}, Assumptions: []string{}}
	var remaining []debtcalc.Installment
	retain := false
	for _, row := range prev.Items {
		if row.DueDate <= f.BusinessDate || row.Paid.IsPositive() {
			v.Items = append(v.Items, row)
			if row.Remaining.IsPositive() || row.DueDate > f.BusinessDate {
				retain = true
			}
			if row.DueDate <= f.BusinessDate || row.Remaining.IsZero() {
				continue
			}
		}
		remaining = append(remaining, installment(row, d.remainingSplit(row)))
		if hasCreditorRows([]Item{row}) {
			retain = true
		}
	}
	if !retain && d.LedgerBalance == f.Split.Principal {
		v.Assumptions = []string{"VERIFY_FINAL_BALANCE"}
	} else if f.EarlyOption == "" || !prev.Terms.Calculated() {
		v.Items = prev.Items
		v.Reference, v.SourceDate = prev.Reference, prev.SourceDate
		v.Assumptions = []string{"AWAITING_CREDITOR_SCHEDULE"}
	} else {
		regular, _ := f.Split.Principal.Sub(f.EarlyAmount)
		base, err := d.LedgerBalance.Sub(regular)
		if err != nil {
			return err
		}
		after, err := base.Sub(f.EarlyAmount)
		if err != nil {
			return err
		}
		carry, err := d.openInterest(f.BusinessDate, after, v.Items)
		if err != nil {
			return err
		}
		plan, err := carry.RecalculateEarly(prev.Terms, base, f.EarlyAmount, f.BusinessDate, f.EarlyOption, remaining)
		if err != nil {
			return err
		}
		v.CalculatorVersion = debtcalc.ScheduleVersion
		if retain {
			v.Items = prev.Items
			v.Reference, v.SourceDate = prev.Reference, prev.SourceDate
			v.Alternative = &plan
			v.Assumptions = []string{"REVIEW_SCHEDULE_WITH_CREDITOR"}
		} else {
			v.Items = append(v.Items, planItems(plan, calculated)...)
			v.Assumptions = plan.Assumptions
		}
	}
	d.Versions = append(d.Versions, v)
	return nil
}
