package plans

import (
	"context"
	"slices"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/internal/platform/validation"
)

type DebtResources struct{ Ports Ports }

func (r DebtResources) LockOwner(ctx context.Context, owner string) error {
	return r.Ports.Store.LockOwner(ctx, owner)
}

func (r DebtResources) Resource(ctx context.Context, actor daily.Session, q debts.PlanQuery) (debts.PlanResource, error) {
	u, err := planningSession(ctx, actor, r.Ports)
	if err != nil {
		return debts.PlanResource{}, err
	}
	v, err := u.debtResourcePlan(ctx, q.ID)
	if err != nil {
		return debts.PlanResource{}, err
	}
	if q.AsOf != v.Snapshot.Input.AsOf {
		return debts.PlanResource{}, validation.Field(daily.ErrInvalid, "parameters.as_of", validation.Mismatch)
	}
	if q.Months < 1 || q.Months > len(v.Result.Months) {
		return debts.PlanResource{}, validation.Field(daily.ErrInvalid, "parameters.months", validation.OutOfRange)
	}
	return planResource(v, q)
}

func (u session) debtResourcePlan(ctx context.Context, id string) (Version, error) {
	v, err := u.ports.Store.Get(ctx, u.Owner, id)
	if err != nil {
		return Version{}, err
	}
	if v.Status != Approved || v.Revision != u.approved {
		return Version{}, daily.ErrConflict
	}
	if err := u.checkInputs(ctx, &v); err != nil {
		return Version{}, err
	}
	if v.Stale {
		return Version{}, daily.ErrConflict
	}
	return v, nil
}

func planResource(v Version, q debts.PlanQuery) (debts.PlanResource, error) {
	out := debts.PlanResource{
		PlanID: v.ID, Revision: v.Revision, AsOf: v.Snapshot.Input.AsOf,
		LedgerSequence: v.Snapshot.LedgerSequence, ForecastVersions: v.Snapshot.ForecastVersions,
		Months: make([]debts.PlanMonth, q.Months),
	}
	for _, src := range v.Snapshot.Sources {
		out.Sources = append(out.Sources, debts.PlanSource(src))
	}
	var room money.Money
	for i, m := range slices.Backward(v.Result.Months) {
		if m.TimingGap.IsPositive() || m.Deficit.IsPositive() || m.Closing.Compare(m.Protected) < 0 ||
			slices.Contains(m.Warnings, "UNKNOWN_DEBT_MINIMUM") {
			return debts.PlanResource{}, daily.ErrConflict
		}
		free, _ := m.Closing.Sub(m.Protected)
		if i == len(v.Result.Months)-1 || free.Compare(room) < 0 {
			room = free
		}
		if i < q.Months {
			out.Months[i].Free = room
		}
		if i > 0 {
			if m.MinimumOpening == nil || m.Opening.Compare(*m.MinimumOpening) < 0 {
				return debts.PlanResource{}, daily.ErrConflict
			}
			spare, _ := m.Opening.Sub(*m.MinimumOpening)
			if spare.Compare(room) < 0 {
				room = spare
			}
		}
	}
	var released money.Money
	for i, m := range v.Result.Months[:q.Months] {
		cumulative := out.Months[i].Free
		free, _ := cumulative.Sub(released)
		released = cumulative
		row, err := debtResourceMonth(m, q.DebtIDs, free)
		if err != nil {
			return debts.PlanResource{}, err
		}
		out.Months[i] = row
	}
	return out, nil
}

func debtResourceMonth(m plancalc.MonthPlan, selected []string, free money.Money) (debts.PlanMonth, error) {
	r := debts.PlanMonth{
		Month: m.Month, Opening: m.Opening, Income: m.Income, Essential: m.Essential, Discretionary: m.Discretionary,
		Reserve: m.Reserve, Goals: m.GoalTotal, Protected: m.Protected, Free: free,
		Uncertainty: m.Uncertainty, AmountSources: make(map[string]string),
	}
	for k, src := range m.AmountSources {
		r.AmountSources[k] = src.Source
	}
	matched := 0
	for _, p := range m.DebtPayments {
		if !slices.Contains(selected, p.DebtID) {
			if add(&r.OtherDebts, p.Minimum) != nil || add(&r.OtherDebts, p.Extra) != nil {
				return debts.PlanMonth{}, money.ErrRange
			}
			continue
		}
		matched++
		if add(&r.Minimum, p.Minimum) != nil || add(&r.PlannedExtra, p.Extra) != nil {
			return debts.PlanMonth{}, money.ErrRange
		}
	}
	if matched != len(selected) {
		return debts.PlanMonth{}, daily.ErrConflict
	}
	r.Available = free
	if add(&r.Available, r.Minimum) != nil || add(&r.Available, r.PlannedExtra) != nil {
		return debts.PlanMonth{}, money.ErrRange
	}
	return r, nil
}
