package debts

import (
	"context"
	"errors"
	"slices"
	"strings"
	"time"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (s *Service) Create(ctx context.Context, p identity.Principal, m daily.Metadata, in CreateInput) (View, error) {
	switch {
	case !validText(in.Name, 120):
		return View{}, invalid("name", validation.Invalid)
	case !validText(in.Creditor, 120):
		return View{}, invalid("creditor", validation.Invalid)
	case !ledger.ValidDate(in.OpeningDate):
		return View{}, invalid("opening_date", validation.InvalidDate)
	case in.Kind != "CARD" && !in.OpeningBalance.IsPositive():
		return View{}, invalid("opening_balance", validation.Positive)
	case in.OpeningBalance.Kopecks() < 0:
		return View{}, invalid("opening_balance", validation.NonNegative)
	case in.CreditLimit != nil && in.Kind != "CARD":
		return View{}, invalid("credit_limit", validation.Unexpected)
	case in.CreditLimit != nil && !in.CreditLimit.IsPositive():
		return View{}, invalid("credit_limit", validation.Positive)
	case in.OpeningSource != "USER" && in.OpeningSource != verified:
		return View{}, invalid("opening_source", validation.Invalid)
	}
	return mutate(ctx, s, p, m, "create", "", in, func(ctx context.Context, u session) (View, error) {
		zone := in.Timezone
		if zone == "" {
			zone = u.BusinessTimezone()
		}
		today, err := localDate(zone, u.At)
		if err != nil {
			return View{}, validation.Field(err, "timezone", validation.Invalid)
		}
		if in.OpeningDate > today {
			return View{}, invalid("opening_date", validation.OutOfRange)
		}
		d := Debt{
			ID: u.CommandID, Kind: in.Kind, Revision: 1, Timezone: zone,
			Name: strings.TrimSpace(in.Name), Creditor: strings.TrimSpace(in.Creditor),
			OpeningDate: in.OpeningDate, OpeningSource: in.OpeningSource,
			OpeningBalance: in.OpeningBalance, LedgerBalance: in.OpeningBalance, CreditLimit: in.CreditLimit,
		}
		v, err := buildVersion(d, in.Terms, d.OpeningDate, u.At)
		if err != nil {
			return View{}, err
		}
		d.Versions = []Version{v}
		if err := u.openLiability(ctx, d); err != nil {
			return View{}, err
		}
		if err := u.store.Create(ctx, u.Owner, d); err != nil {
			return View{}, err
		}
		return u.view(ctx, d.ID)
	})
}

func (s *Service) Close(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in RevisionInput) (View, error) {
	if in.ExpectedRevision < 1 {
		return View{}, invalid("expected_revision", validation.Positive)
	}
	return mutateIn(ctx, s.scenarioWork(p, true), p, m, "close", id, in, func(ctx context.Context, u session) (View, error) {
		return u.change(ctx, id, in.ExpectedRevision, func(ctx context.Context, u session, d *Debt) error {
			if !d.LedgerBalance.IsZero() {
				return daily.ErrConflict
			}
			d.Closed = true
			if u.plans == nil {
				return nil
			}
			return u.plans.OfferRedirect(ctx, u.Session, *d, d.releasedPayment(u.debtToday))
		})
	})
}

func (d Debt) releasedPayment(today string) money.Money {
	var last *Fact
	for i := range d.Facts {
		f := &d.Facts[i]
		if f.Kind == payment && (last == nil || f.Revision > last.Revision) {
			last = f
		}
	}
	if last == nil {
		return money.Money{}
	}
	for _, v := range slices.Backward(d.Versions) {
		if v.Revision >= last.Revision {
			continue
		}
		for _, row := range v.Items {
			if row.ID == last.InstallmentID || last.EarlyAmount.IsPositive() && row.DueDate >= last.BusinessDate {
				return row.Amount
			}
		}
		break
	}
	if minimum := d.PlanningTerms(today).MinimumPayment; minimum != nil {
		return *minimum
	}
	return money.Money{}
}

func (s *Service) ChangeTerms(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in TermsInput) (View, error) {
	return s.change(ctx, p, m, "terms", id, in, in.ExpectedRevision, func(_ context.Context, u session, d *Debt) error {
		v, err := buildVersion(*d, in.Terms, in.EffectiveFrom, u.At)
		if err != nil {
			return err
		}
		d.Versions = append(d.Versions, v)
		return nil
	})
}

func planItems(plan debtcalc.Plan, source string) []Item {
	rows := make([]Item, 0, len(plan.Installments))
	for _, r := range plan.Installments {
		rows = append(rows, Item{ID: newID(), DueDate: r.DueDate, Amount: r.Amount, Source: source, Balance: &r.Balance,
			Split: &Breakdown{Principal: r.Principal, Interest: r.Interest, Fees: r.Fees, Penalties: r.Penalties}})
	}
	return rows
}

func (d Debt) carry(from string, recalculating bool) ([]Item, []Item, money.Money, error) {
	if !ledger.ValidDate(from) {
		return nil, nil, money.Money{}, invalid("effective_from", validation.InvalidDate)
	}
	if from < d.OpeningDate {
		return nil, nil, money.Money{}, invalid("effective_from", validation.OutOfRange)
	}
	kept, rest := []Item{}, []Item{}
	base := d.LedgerBalance
	if len(d.Versions) == 0 {
		return kept, rest, base, nil
	}
	for _, v := range slices.Backward(d.Versions) {
		if from >= v.EffectiveFrom {
			break
		}
		if !recalculating || !slices.Contains(v.Assumptions, "BALANCE_RECONCILED") {
			return nil, nil, base, daily.ErrConflict
		}
	}
	v, err := d.progress(d.latest(), from)
	if err != nil {
		return nil, nil, base, err
	}
	for _, it := range v.Items {
		if it.DueDate < from || it.Paid.IsPositive() || recalculating && it.DueDate == from {
			kept = append(kept, it)
			if recalculating && it.DueDate > from {
				continue
			}
			if left := d.remainingSplit(it); left != nil {
				base, err = base.Sub(left.Principal)
				if err != nil {
					return nil, nil, base, err
				}
			}
		} else {
			rest = append(rest, it)
		}
	}
	return kept, rest, base, nil
}

func buildVersion(d Debt, t debtcalc.Terms, from string, at time.Time) (Version, error) {
	if err := t.Validate(d.Kind, from); err != nil {
		return Version{}, err
	}
	kept, rest, base, err := d.carry(from, t.Calculated())
	if err != nil {
		return Version{}, err
	}
	v := Version{Revision: d.Revision, Source: manual, Terms: t, EffectiveFrom: from, CreatedAt: at, Items: kept, Assumptions: []string{}}
	if !t.Calculated() {
		v.Items = append(v.Items, rest...)
		if len(rest) > 0 {
			v.retainSource(d.latest())
		}
		if len(v.Items) == 0 {
			v.Assumptions = append(v.Assumptions, "NO_SCHEDULE")
		}
		return v, nil
	}
	plan, err := d.estimate(v, base)
	if errors.Is(err, debtcalc.ErrInvalid) {
		return Version{}, validation.Field(err, "terms", validation.Mismatch)
	}
	if err != nil {
		return Version{}, err
	}
	if base != d.LedgerBalance {
		plan.Assumptions = append(plan.Assumptions, "PRIOR_INSTALLMENTS_ASSUMED_PAID")
	}
	v.CalculatorVersion = debtcalc.ScheduleVersion
	linked := slices.ContainsFunc(kept, func(row Item) bool { return row.DueDate > from })
	if linked || hasCreditorRows(rest) {
		v.Items = d.latest().Items
		v.retainSource(d.latest())
		v.Alternative = &plan
		v.Assumptions = []string{"CREDITOR_SCHEDULE_RETAINED"}
		if linked {
			v.Assumptions = []string{"LINKED_INSTALLMENT_RETAINED"}
		}
		return v, nil
	}
	v.Source = calculated
	v.Assumptions = plan.Assumptions
	v.Items = append(kept, planItems(plan, calculated)...)
	if !ordered(v.Items) {
		return Version{}, daily.ErrConflict
	}
	return v, nil
}

func (v *Version) retainSource(prev Version) {
	v.Source, v.Reference, v.SourceDate = prev.Source, prev.Reference, prev.SourceDate
}

func hasCreditorRows(rows []Item) bool {
	return slices.ContainsFunc(rows, func(row Item) bool { return row.Source == verified || row.Source == manual || row.Source == statement })
}

func ordered(items []Item) bool {
	for i := 1; i < len(items); i++ {
		if items[i].DueDate <= items[i-1].DueDate {
			return false
		}
	}
	return true
}

func imported(d Debt, in ImportInput, at time.Time) (Version, error) {
	today, err := localDate(d.Timezone, at)
	if err != nil {
		return Version{}, err
	}
	switch {
	case !validText(in.Reference, 200):
		return Version{}, invalid("reference", validation.Invalid)
	case !ledger.ValidDate(in.SourceDate):
		return Version{}, invalid("source_date", validation.InvalidDate)
	case in.SourceDate > today:
		return Version{}, invalid("source_date", validation.OutOfRange)
	case in.Source != manual && in.Source != verified:
		return Version{}, invalid("source", validation.Invalid)
	case len(in.Items) == 0 || len(in.Items) > debtcalc.MaxPeriods:
		return Version{}, invalid("items", validation.OutOfRange)
	}
	kept, rest, base, err := d.carry(in.EffectiveFrom, false)
	if err != nil {
		return Version{}, err
	}
	if in.Source != verified && slices.ContainsFunc(rest, func(i Item) bool { return i.Source == verified || i.Source == statement }) {
		return Version{}, daily.ErrConflict
	}
	v := Version{Revision: in.ExpectedRevision + 1, EffectiveFrom: in.EffectiveFrom, Source: in.Source, Reference: in.Reference, SourceDate: in.SourceDate,
		Terms: d.latest().Terms, Items: kept, Assumptions: []string{}, CreatedAt: at}
	var oldTotal, newTotal money.Money
	for _, row := range rest {
		if err := addTo(&oldTotal, row.Amount); err != nil {
			return Version{}, err
		}
	}
	known := true
	for i, row := range in.Items {
		if err := row.validate(in.EffectiveFrom); err != nil {
			return Version{}, validation.Prefix(err, validation.Index("items", i))
		}
		if len(v.Items) > 0 && row.DueDate <= v.Items[len(v.Items)-1].DueDate {
			return Version{}, invalid(validation.Index("items", i)+".due_date", validation.OutOfRange)
		}
		if err := addTo(&newTotal, row.Amount); err != nil {
			return Version{}, validation.Field(err, validation.Index("items", i)+".amount", validation.OutOfRange)
		}
		r := Item{ID: newID(), Source: in.Source, DueDate: row.DueDate, Amount: row.Amount, Split: row.Split}
		if row.Split == nil {
			known = false
		}
		if known {
			b, err := base.Sub(row.Split.Principal)
			if err != nil || b.Kopecks() < 0 {
				return Version{}, invalid(validation.Index("items", i)+".split.principal", validation.OutOfRange)
			}
			r.Balance = &b
			base = b
		}
		v.Items = append(v.Items, r)
	}
	if !known {
		v.Assumptions = append(v.Assumptions, "UNKNOWN_ALLOCATION")
	}
	if len(rest) > 0 {
		delta, err := newTotal.Sub(oldTotal)
		if err != nil {
			return Version{}, err
		}
		v.Difference = &delta
	}
	return d.progress(v, today)
}

func (row ScheduledInput) validate(from string) error {
	switch {
	case !ledger.ValidDate(row.DueDate):
		return invalid("due_date", validation.InvalidDate)
	case row.DueDate < from:
		return invalid("due_date", validation.OutOfRange)
	case !row.Amount.IsPositive():
		return invalid("amount", validation.Positive)
	case row.Split != nil:
		return row.Split.validate(row.Amount)
	default:
		return nil
	}
}

func (s *Service) PreviewImport(ctx context.Context, p identity.Principal, id string, in ImportInput) (Version, error) {
	if in.Confirm {
		return Version{}, invalid("confirm", validation.Invalid)
	}
	if in.ExpectedRevision < 1 {
		return Version{}, invalid("expected_revision", validation.Positive)
	}
	return within(ctx, s, p, func(ctx context.Context, u session) (Version, error) {
		d, err := u.read(ctx, id, false)
		if err != nil {
			return Version{}, err
		}
		if d.Revision != in.ExpectedRevision || d.Closed {
			return Version{}, daily.ErrConflict
		}
		return imported(d, in, u.At)
	})
}
func (s *Service) Import(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in ImportInput) (View, error) {
	if !in.Confirm {
		return View{}, invalid("confirm", validation.Invalid)
	}
	return s.change(ctx, p, m, "schedule-import", id, in, in.ExpectedRevision, func(_ context.Context, u session, d *Debt) error {
		v, err := imported(*d, in, u.At)
		if err != nil {
			return err
		}
		d.Versions = append(d.Versions, v)
		return nil
	})
}
