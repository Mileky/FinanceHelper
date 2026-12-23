package plans

import (
	"context"
	"errors"
	"slices"

	debts "FinanceHelperBackend/internal/debts/application"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

func (u session) debtOptions(ctx context.Context, base Version, req debtRequest, a *Application) (*Version, error) {
	resource, err := planResource(base, debts.PlanQuery{DebtIDs: req.selected, Months: len(base.Result.Months)})
	if errors.Is(err, daily.ErrConflict) {
		a.Warnings = append(a.Warnings, "PROTECTED_PAYMENTS_AT_RISK", "REVIEW_PLAN")
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	var chosen *Version
	for _, cut := range []bool{false, true} {
		candidate, option, err := debtOption(ctx, base, resource, req, cut)
		if err != nil {
			return nil, err
		}
		if cut && !option.Feasible {
			break
		}
		a.Options = append(a.Options, option)
		if a.RedirectID != "" && !slices.ContainsFunc(option.Months, func(m DebtImpact) bool { return m.Planned.Compare(m.AlreadyPlanned) > 0 }) {
			if !slices.ContainsFunc(option.Months, func(m DebtImpact) bool { return m.Requested.Compare(m.AlreadyPlanned) > 0 }) {
				warning := "NO_ELIGIBLE_DEBT"
				if slices.ContainsFunc(option.Months, func(m DebtImpact) bool { return m.AlreadyPlanned.IsPositive() }) {
					warning = "ALREADY_PLANNED"
				}
				a.Warnings = append(a.Warnings, warning)
				a.Options[0].Feasible = false
				break
			}
			a.Options[len(a.Options)-1].Feasible = false
		}
		if a.Alternative == option.Code && a.Options[len(a.Options)-1].Feasible {
			chosen = &candidate
		}
		if option.Code != reduceExtra {
			break
		}
		a.Warnings = append(a.Warnings, "INSUFFICIENT_FUNDS", "REVIEW_PLAN")
	}
	if chosen == nil && len(a.Warnings) == 0 {
		a.Warnings = append(a.Warnings, "REVIEW_PLAN")
	}
	return chosen, nil
}

func debtOption(ctx context.Context, base Version, r debts.PlanResource, req debtRequest, cut bool) (Version, DebtOption, error) {
	next := base
	opts := &next.Parameters.Options
	opts.Overrides = slices.Clone(opts.Overrides)
	option := DebtOption{Code: asRequested, Feasible: true, Goals: []GoalImpact{}}
	current := r
	for i, m := range base.Result.Months {
		if err := ctx.Err(); err != nil {
			return Version{}, DebtOption{}, err
		}
		room := r.Months[i]
		var spare money.Money
		for _, row := range current.Months[:i+1] {
			if err := add(&spare, row.Free); err != nil {
				return Version{}, DebtOption{}, err
			}
		}
		row := DebtImpact{Month: m.Month, AlreadyPlanned: room.PlannedExtra, ClosingBefore: m.Closing, DiscretionaryBefore: m.Discretionary}
		available, err := spare.Add(current.Months[i].PlannedExtra)
		if err != nil {
			return Version{}, DebtOption{}, err
		}
		row.Available = available
		targets, active := req.targets(next.Result.Months[i])
		if active {
			o := monthEdit(opts, m.Month)
			for _, t := range targets {
				if err := add(&row.Requested, t.Amount); err != nil {
					return Version{}, DebtOption{}, err
				}
			}
			row.Shortfall = floorSub(row.Requested, available)
			if row.Shortfall.IsPositive() {
				option.Code = reduceExtra
				if cut {
					option.Code = reduceSpending
					if m.Discretionary.Compare(row.Shortfall) < 0 {
						return Version{}, DebtOption{}, nil
					}
					reduced, _ := m.Discretionary.Sub(row.Shortfall)
					o.Discretionary = &reduced
					available = row.Requested
				}
			}
			if req.run != nil && !cut && option.Code == reduceExtra {
				permitted := row.Requested
				if permitted.Compare(available) > 0 {
					permitted = available
				}
				previous := make([]money.Money, i)
				for j := range i {
					previous[j] = current.Months[j].PlannedExtra
				}
				revised, ok, err := req.reallocate(previous, permitted)
				if err != nil {
					return Version{}, DebtOption{}, err
				}
				if !ok {
					option.Feasible = false
				} else {
					targets = revised
				}
			}
			if err := req.assign(o, m, targets, available); err != nil {
				return Version{}, DebtOption{}, err
			}
			next.Result, err = plancalc.Calculate(next.Snapshot.Input, *opts)
			if err != nil {
				return Version{}, DebtOption{}, err
			}
			current, err = planResource(next, debts.PlanQuery{DebtIDs: req.selected, Months: len(next.Result.Months)})
			if errors.Is(err, daily.ErrConflict) {
				option.Feasible = false
				current = r
			} else if err != nil {
				return Version{}, DebtOption{}, err
			}
		} else {
			row.Requested = current.Months[i].PlannedExtra
		}
		option.Months = append(option.Months, row)
	}
	if err := option.compare(base, next, req); err != nil {
		return Version{}, DebtOption{}, err
	}
	return next, option, nil
}

func (r debtRequest) targets(m plancalc.MonthPlan) ([]plancalc.DebtTarget, bool) {
	if r.offer.ID == "" {
		targets, ok := r.months[m.Month]
		return targets, ok
	}
	if m.Month < r.offer.FirstMonth {
		return nil, false
	}
	for _, p := range m.DebtPayments {
		if p.DebtID != r.selected[0] {
			continue
		}
		delta := min(floorSub(r.offer.Amount, p.Extra).Kopecks(), p.Capacity.Kopecks())
		if delta == 0 {
			return nil, false
		}
		total, _ := money.FromKopecks(p.Extra.Kopecks() + delta)
		return []plancalc.DebtTarget{{DebtID: p.DebtID, Amount: total}}, true
	}
	return nil, false
}

func (r debtRequest) assign(o *plancalc.Override, m plancalc.MonthPlan, targets []plancalc.DebtTarget, amount money.Money) error {
	o.DebtTargets = nil
	o.DebtExtra = new(money.Money)
	for _, p := range m.DebtPayments {
		if !slices.Contains(r.selected, p.DebtID) && p.Extra.IsPositive() {
			o.DebtTargets = append(o.DebtTargets, plancalc.DebtTarget{DebtID: p.DebtID, Amount: p.Extra})
			if err := add(o.DebtExtra, p.Extra); err != nil {
				return err
			}
		}
	}
	for _, t := range targets {
		if amount.IsZero() {
			break
		}
		if t.Amount.Compare(amount) > 0 {
			t.Amount = amount
		}
		amount, _ = amount.Sub(t.Amount)
		o.DebtTargets = append(o.DebtTargets, t)
		if err := add(o.DebtExtra, t.Amount); err != nil {
			return err
		}
	}
	return nil
}

func (o *DebtOption) compare(base, next Version, r debtRequest) error {
	o.Payoffs = comparePayoffs(base, next)
	var savings money.Money
	known := true
	for _, d := range base.Snapshot.Input.Debts {
		if slices.Contains(r.selected, d.DebtID) && (d.Pricing == nil || d.Pricing.AnnualRate == nil || d.OpenInterest != nil && d.OpenInterest.UnknownRate) {
			known = false
		}
	}
	for i, m := range next.Result.Months {
		old := base.Result.Months[i]
		row := &o.Months[i]
		row.DiscretionaryAfter, row.ClosingAfter = m.Discretionary, m.Closing
		diff, _ := old.Charges.Sub(m.Charges)
		if err := add(&savings, diff); err != nil {
			return err
		}
		if slices.Contains(m.Warnings, "UNKNOWN_DEBT_ALLOCATION") {
			known = false
		}
		if m.TimingGap.IsPositive() || m.Deficit.IsPositive() || m.Closing.Compare(m.Protected) < 0 ||
			old.Essential.Compare(m.Essential) > 0 || old.Reserve.Compare(m.Reserve) > 0 || old.GoalTotal.Compare(m.GoalTotal) > 0 ||
			o.Code != reduceSpending && old.Discretionary.Compare(m.Discretionary) > 0 {
			o.Feasible = false
		}
		var capacity bool
		for _, p := range m.DebtPayments {
			if slices.Contains(r.selected, p.DebtID) {
				if err := add(&row.Planned, p.Extra); err != nil {
					return err
				}
				capacity = capacity || p.Capacity.IsPositive()
			}
		}
		if o.Code != reduceExtra && row.Planned.Compare(row.Requested) < 0 && capacity {
			o.Feasible = false
		}
	}
	if known {
		o.InterestSaved = &savings
	}
	for _, g := range base.Result.Goals {
		for _, ng := range next.Result.Goals {
			if g.GoalID != ng.GoalID {
				continue
			}
			o.Goals = append(o.Goals, GoalImpact{GoalID: g.GoalID, Before: g.ProjectedAmount, After: ng.ProjectedAmount, BeforeDate: g.ProjectedDate, AfterDate: ng.ProjectedDate})
			if g.ProjectedAmount.Compare(ng.ProjectedAmount) > 0 {
				o.Feasible = false
			}
		}
	}
	return nil
}
