package debts

import (
	"context"
	"slices"
	"strings"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/platform/validation"
)

func (s *Service) PreviewReconciliation(
	ctx context.Context, p identity.Principal, id string, in ReconcileInput,
) (ReconciliationPreview, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (ReconciliationPreview, error) {
		d, err := u.read(ctx, id, true)
		if err != nil {
			return ReconciliationPreview{}, err
		}
		if d.Closed || d.Revision != in.ExpectedRevision {
			return ReconciliationPreview{}, daily.ErrConflict
		}
		u.debtToday, err = localDate(d.Timezone, u.At)
		if err != nil {
			return ReconciliationPreview{}, err
		}
		d.Revision++
		preview, _, err := u.reconciliation(ctx, d, in)
		if err != nil || preview.Schedule == nil {
			return preview, err
		}
		schedule, err := d.progress(*preview.Schedule, u.debtToday)
		preview.Schedule = &schedule
		return preview, err
	})
}

func (s *Service) Reconcile(
	ctx context.Context, p identity.Principal, m daily.Metadata, id string, in ReconcileInput,
) (View, error) {
	return s.change(ctx, p, m, "reconcile", id, in, in.ExpectedRevision, func(ctx context.Context, u session, d *Debt) error {
		preview, fact, err := u.reconciliation(ctx, *d, in)
		if err != nil {
			return err
		}
		if err := u.post(ctx, d, fact); err != nil {
			return err
		}
		if preview.Schedule != nil {
			d.Versions = append(d.Versions, *preview.Schedule)
		}
		return nil
	})
}

func (u session) reconciliation(ctx context.Context, d Debt, in ReconcileInput) (ReconciliationPreview, Fact, error) {
	var out ReconciliationPreview
	if in.ConfirmedBalance.Kopecks() < 0 {
		return out, Fact{}, invalid("confirmed_balance", validation.NonNegative)
	}
	if !validText(in.Reference, 200) {
		return out, Fact{}, invalid("reference", validation.Invalid)
	}
	f := Fact{ID: u.CommandID, Kind: reconciliation, Revision: d.Revision, Source: verified,
		BusinessDate: in.BusinessDate, ConfirmedBalance: &in.ConfirmedBalance, Reference: in.Reference, CreatedAt: u.At}
	if err := d.checkFact(f, u.debtToday); err != nil {
		return out, Fact{}, err
	}
	old, err := u.store.Historical(ctx, u.Owner, d.ID, in.BusinessDate)
	if err != nil {
		return out, Fact{}, err
	}
	f.Amount, err = in.ConfirmedBalance.Sub(old)
	if err != nil {
		return out, Fact{}, err
	}
	out.Difference = f.Amount
	d.Facts = append(slices.Clip(d.Facts), f)
	if err := d.checkTimeline(); err != nil {
		return out, Fact{}, err
	}
	d.LedgerBalance, err = d.LedgerBalance.Add(f.Amount)
	if err != nil {
		return out, Fact{}, err
	}
	out.Schedule, out.ReviewCreditor, err = d.reconciledSchedule(f)
	return out, f, err
}

func (d Debt) reconciledSchedule(f Fact) (*Version, bool, error) {
	prev, err := d.progress(d.latest(), f.BusinessDate)
	if err != nil {
		return nil, false, err
	}
	v := Version{
		Revision: d.Revision, Source: calculated, Terms: prev.Terms, CreatedAt: f.CreatedAt,
		Reference: f.Reference, SourceDate: f.BusinessDate, EffectiveFrom: max(f.BusinessDate, prev.EffectiveFrom),
		CalculatorVersion: debtcalc.ScheduleVersion, Assumptions: []string{"BALANCE_RECONCILED"}, Items: []Item{},
	}
	start := v.EffectiveFrom
	for _, fact := range d.Facts {
		start = max(start, fact.BusinessDate)
	}
	base := d.LedgerBalance
	dates := []string{}
	review := false
	for _, it := range prev.Items {
		switch {
		case it.Remaining.IsZero():
			v.Items = append(v.Items, it)
		case it.Source != calculated:
			v.Items = append(v.Items, it)
			review = true
		case base.IsZero():
			continue
		case it.DueDate > start:
			dates = append(dates, it.DueDate)
		default:
			left := d.remainingSplit(it)
			if left == nil || left.Principal.Compare(base) > 0 {
				return nil, true, daily.ErrConflict
			}
			base, _ = base.Sub(left.Principal)
			v.Items = append(v.Items, it)
		}
	}
	changed := len(v.Items) != len(prev.Items)
	if !changed || f.Amount.IsZero() && d.LedgerBalance.IsPositive() {
		return nil, review, nil
	}
	if review {
		v.Assumptions = append(v.Assumptions, "REVIEW_SCHEDULE_WITH_CREDITOR")
		if base.IsPositive() {
			return nil, true, nil
		}
	}
	if len(dates) > 0 && base.IsPositive() {
		terms := prev.Terms
		terms.Periods, terms.FirstDueDate, terms.DueDates = 0, "", dates
		carry, err := d.openInterest(start, base, v.Items)
		if err != nil {
			return nil, false, err
		}
		plan, err := carry.GenerateSchedule(terms, start, base)
		if err != nil {
			return nil, false, err
		}
		v.Assumptions = append(v.Assumptions, plan.Assumptions...)
		v.Items = append(v.Items, planItems(plan, calculated)...)
		slices.SortFunc(v.Items, func(a, b Item) int { return strings.Compare(a.DueDate, b.DueDate) })
	}
	return &v, review, nil
}
