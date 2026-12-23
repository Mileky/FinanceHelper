package plans

import (
	"context"
	"reflect"
	"slices"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/ledger"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
	"FinanceHelperBackend/internal/platform/validation"
)

func (s *Service) Recommendations(ctx context.Context, p identity.Principal, f daily.Filter) (daily.Page[Recommendation], error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (daily.Page[Recommendation], error) {
		rows, err := u.ports.Store.Advice(ctx, u.Owner, "", f)
		if err != nil {
			return daily.Page[Recommendation]{}, err
		}
		out, err := page(rows, f, func(r Recommendation) string { return r.ID })
		if err != nil {
			return daily.Page[Recommendation]{}, err
		}
		bases := make(map[string]adviceBasis)
		var change *DebtBurdenChange
		if slices.ContainsFunc(out.Items, func(r Recommendation) bool {
			return r.Status == "OPEN" && r.DebtBurdenChange != nil
		}) {
			change, err = u.burdenChange(ctx)
			if err != nil {
				return daily.Page[Recommendation]{}, err
			}
		}
		from := u.Today
		hasAccepted := false
		for i := range out.Items {
			r := &out.Items[i]
			switch r.Status {
			case "OPEN":
				bound := r.boundPlan()
				v, ok := bases[bound]
				if !ok {
					v, err = u.advicePlan(ctx, bound)
					if err != nil {
						return daily.Page[Recommendation]{}, err
					}
					v.burden = change
					bases[bound] = v
				}
				u.present(r, v)
			case "ACCEPTED":
				from = min(from, r.Month+"-01")
				hasAccepted = true
				if r.DecidedAt == nil {
					return daily.Page[Recommendation]{}, daily.ErrConflict
				}
			}
		}
		if hasAccepted {
			changes, err := u.ports.Store.CashFlows(ctx, u.Owner, from, u.Today)
			if err != nil {
				return daily.Page[Recommendation]{}, err
			}
			for i := range out.Items {
				r := &out.Items[i]
				if r.Status != "ACCEPTED" {
					continue
				}
				if err := u.monitor(ctx, r, changes); err != nil {
					return daily.Page[Recommendation]{}, err
				}
			}
		}
		return out, nil
	})
}

func (u session) monitor(ctx context.Context, r *Recommendation, flows []Flow) error {
	a, err := aggregate(flows, func(month string) bool { return month == r.Month })
	if err != nil {
		return err
	}
	switch r.Metric {
	case "CONSUMPTION":
		r.Actual = a.expenses
	case "CATEGORY_SPENDING":
		r.Actual = a.byCategory[r.Subject]
	case "DEBT_PAYMENTS":
		r.Actual = a.debt
	case "RESERVE_SAVED", "GOAL_SAVED":
		changes, err := u.ports.Store.SavingFlows(ctx, u.Owner, u.BusinessTimezone(), *r.DecidedAt)
		if err != nil {
			return err
		}
		r.Actual = r.Baseline
		for _, c := range changes {
			if c.GoalID != r.Subject || c.Month > r.Month || (r.Metric == "RESERVE_SAVED" && c.Month != r.Month) {
				continue
			}
			if err := add(&r.Actual, c.Amount); err != nil {
				return err
			}
		}
	}
	r.Outcome = r.outcome(u.Today[:7])
	return nil
}

func (r Recommendation) outcome(month string) string {
	if month <= r.Month {
		return "IN_PROGRESS"
	}
	direction := 1
	if r.Metric == "CONSUMPTION" || r.Metric == "CATEGORY_SPENDING" {
		direction = -1
	}
	if direction*r.Actual.Compare(r.Target) >= 0 {
		return "MET"
	}
	if direction*r.Actual.Compare(r.Baseline) > 0 {
		return "PARTIAL"
	}
	return "MISSED"
}

func (r Recommendation) boundPlan() string {
	if r.EffectivePlanID != "" {
		return r.EffectivePlanID
	}
	return r.PlanID
}

type adviceBasis struct {
	plan   Version
	active Version
	shared []Recommendation
	burden *DebtBurdenChange
}

func (u session) advicePlan(ctx context.Context, id string) (adviceBasis, error) {
	v, err := u.ports.Store.Get(ctx, u.Owner, id)
	if err != nil {
		return adviceBasis{}, err
	}
	base := adviceBasis{plan: v}
	if v.Status == Cancelled {
		return base, nil
	}
	if v.Revision != u.approved {
		if err := u.current(ctx, &base.plan); err != nil {
			return adviceBasis{}, err
		}
		if base.plan.Stale || u.approved == 0 {
			return base, nil
		}
	}
	active, err := u.ports.Store.LatestPlan(ctx, u.Owner)
	if err != nil {
		return adviceBasis{}, err
	}
	base.active = active
	if v.CalculatorVersion != active.CalculatorVersion || !reflect.DeepEqual(v.Snapshot, active.Snapshot) {
		base.plan.Stale = v.Revision == u.approved
		return base, nil
	}
	if v.Revision == u.approved {
		if err := u.checkInputs(ctx, &active); err != nil {
			return adviceBasis{}, err
		}
		base.plan = active
	}
	if !base.plan.Stale {
		base.shared, err = suggestions(active)
	}
	return base, err
}

func (r Recommendation) condition() Recommendation {
	return Recommendation{Kind: r.Kind, Subject: r.Subject, Month: r.Month, Reason: r.Reason,
		Action: r.Action, Metric: r.Metric, Baseline: r.Baseline, Target: r.Target,
		BasisPlanID: r.BasisPlanID, DebtBurdenChange: r.DebtBurdenChange}
}

func (u session) present(r *Recommendation, base adviceBasis) Version {
	v := base.plan
	r.EffectivePlanID = ""
	switch {
	case v.Stale:
		r.Status = "STALE"
	case r.Reason == "SPENDING_ABOVE_PLAN":
		if r.BasisPlanID == "" || r.BasisPlanID != base.active.ID {
			r.Status = "STALE"
		}
	case r.Reason == "DEBT_BURDEN_CHANGED":
		if r.DebtBurdenChange == nil || !reflect.DeepEqual(r.DebtBurdenChange, base.burden) {
			r.Status = "STALE"
		}
	case base.shared != nil:
		match := slices.IndexFunc(base.shared, func(other Recommendation) bool {
			candidate := r.condition()
			if candidate.Action == inform {
				candidate.Action = other.Action
			}
			return candidate == other
		})
		if match >= 0 {
			v = base.active
			r.Action = base.shared[match].Action
		} else if v.Status == Approved {
			r.Status = "STALE"
		}
	}
	if r.Status == "OPEN" {
		r.EffectivePlanID = v.ID
		r.ClosingAfterPayment = u.classify(r, v)
	}
	return v
}

func (u session) review(ctx context.Context, id string, in DecisionInput) (Recommendation, Version, error) {
	if err := in.validate(); err != nil {
		return Recommendation{}, Version{}, err
	}
	if !ledger.ValidID(id) {
		return Recommendation{}, Version{}, validation.Field(daily.ErrInvalid, "id", validation.InvalidID)
	}
	rows, err := u.ports.Store.Advice(ctx, u.Owner, id, daily.Filter{Limit: 1})
	if err != nil {
		return Recommendation{}, Version{}, err
	}
	if len(rows) == 0 {
		return Recommendation{}, Version{}, daily.ErrNotFound
	}
	r := rows[0]
	if r.Status != "OPEN" || r.Revision != in.ExpectedRevision {
		return Recommendation{}, Version{}, daily.ErrConflict
	}
	v, err := u.advicePlan(ctx, r.boundPlan())
	if err != nil {
		return Recommendation{}, Version{}, err
	}
	if r.DebtBurdenChange != nil {
		v.burden, err = u.burdenChange(ctx)
		if err != nil {
			return Recommendation{}, Version{}, err
		}
	}
	effective := u.present(&r, v)
	if r.Status != "OPEN" {
		return Recommendation{}, Version{}, daily.ErrConflict
	}
	r.DecidedAt = &u.At
	r.Revision++
	r.EffectivePlanID = ""
	return r, effective, nil
}

func (s *Service) Dismiss(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in DecisionInput) (Recommendation, error) {
	return mutate(ctx, s, p, m, "dismiss", id, in, func(ctx context.Context, u session) (Recommendation, error) {
		r, _, err := u.review(ctx, id, in)
		if err != nil {
			return Recommendation{}, err
		}
		r.Status = "DISMISSED"
		return r, u.ports.Store.Decide(ctx, u.Owner, r)
	})
}

func (s *Service) Accept(ctx context.Context, p identity.Principal, m daily.Metadata, id string, in DecisionInput) (Version, error) {
	return mutate(ctx, s, p, m, "accept", id, in, func(ctx context.Context, u session) (Version, error) {
		r, base, err := u.review(ctx, id, in)
		if err != nil {
			return Version{}, err
		}
		if r.Action == inform {
			return Version{}, daily.ErrConflict
		}
		input, err := r.proposal(base)
		if err != nil {
			return Version{}, err
		}
		v, err := u.build(ctx, input, Proposed)
		if err != nil {
			return Version{}, err
		}
		if !r.improves(base, v.Result) {
			return Version{}, daily.ErrConflict
		}
		if err := u.ports.Store.Append(ctx, u.Owner, v, u.Meta.RequestID); err != nil {
			return Version{}, err
		}
		r.Status, r.ProposalID = "ACCEPTED", v.ID
		return v, u.ports.Store.Decide(ctx, u.Owner, r)
	})
}

func (r Recommendation) proposal(v Version) (PlanInput, error) {
	in := v.Parameters
	in.ParentID = v.ID
	opts := &in.Options
	if r.Action == "PRIORITIZE_GOAL" {
		opts.Goals = slices.Clone(opts.Goals)
		index := slices.IndexFunc(opts.Goals, func(g plancalc.GoalOverride) bool { return g.GoalID == r.Subject })
		if index < 0 {
			index = len(opts.Goals)
			opts.Goals = append(opts.Goals, plancalc.GoalOverride{GoalID: r.Subject})
		}
		priority := 1
		opts.Goals[index].Priority = &priority
		opts.Order = []string{"RESERVE", "GOALS", "DEBT_EXTRA", "DISCRETIONARY"}
		return in, nil
	}
	index := slices.IndexFunc(v.Result.Months, func(m plancalc.MonthPlan) bool { return m.Month == r.Month })
	if index < 0 {
		return PlanInput{}, daily.ErrConflict
	}
	m := v.Result.Months[index]
	opts.Overrides = slices.Clone(opts.Overrides)
	n := slices.IndexFunc(opts.Overrides, func(o plancalc.Override) bool { return o.Month == r.Month })
	if n < 0 {
		n = len(opts.Overrides)
		opts.Overrides = append(opts.Overrides, plancalc.Override{Month: r.Month})
	}
	o := &opts.Overrides[n]
	switch r.Action {
	case "REDUCE_OPTIONAL", "CAP_OPTIONAL", "CAP_CATEGORY":
		cut := floorSub(r.Baseline, r.Target)
		remaining := floorSub(m.Discretionary, cut)
		o.Discretionary = &remaining
		if r.Action == "CAP_CATEGORY" {
			o.CategoryCaps = slices.Clone(o.CategoryCaps)
			i := slices.IndexFunc(o.CategoryCaps, func(c plancalc.CategoryCap) bool { return c.Subject == r.Subject })
			cap := plancalc.CategoryCap{Subject: r.Subject, Amount: r.Target}
			if i < 0 {
				o.CategoryCaps = append(o.CategoryCaps, cap)
			} else {
				o.CategoryCaps[i] = cap
			}
		}
	case "PROTECT_MINIMUM":
		o.DebtExtra = &money.Money{}
		o.DebtTargets = nil
		o.Discretionary = &money.Money{}
	case "SAVE_RESERVE":
		o.Reserve = &r.Target
	case "INCREASE_EXTRA":
		if len(o.DebtTargets) != 0 {
			return PlanInput{}, daily.ErrConflict
		}
		extra, err := m.DebtExtra.Add(floorSub(r.Target, r.Baseline))
		if err != nil {
			return PlanInput{}, err
		}
		o.DebtExtra = &extra
	default:
		return PlanInput{}, daily.ErrConflict
	}
	return in, nil
}
