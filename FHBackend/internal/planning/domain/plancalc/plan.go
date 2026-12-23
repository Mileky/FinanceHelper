package plancalc

import (
	"slices"

	"FinanceHelperBackend/internal/finance/domain/money"
)

func Calculate(in Input, opts Options) (Result, error) {
	return calculatePlan(in, opts, true)
}

func EvaluateAllocation(in Input, opts Options) (Result, error) {
	return calculatePlan(in, opts, false)
}

func calculatePlan(in Input, opts Options, explain bool) (Result, error) {
	templates, targets, order, err := prepare(in, opts)
	if err != nil {
		return Result{}, err
	}
	f, err := newForecast(in, templates)
	if err != nil {
		return Result{}, err
	}
	months, err := f.project(0, nil)
	if err != nil {
		return Result{}, err
	}
	plans := make([]goalPlan, len(targets))
	for i, g := range targets {
		metrics, err := Metrics(g, in.AsOf)
		if err != nil {
			return Result{}, err
		}
		plans[i] = goalPlan{goal: g, metrics: metrics, saved: g.Allocated, byDeadline: g.Allocated}
	}
	r := Result{Months: make([]MonthPlan, 0, len(months)), Goals: []GoalProjection{}, Warnings: []string{}, Closing: in.FreeCash}
	if in.Reserve.Enabled {
		r.ReserveRemaining = positive(in.Reserve.TargetAmount.Kopecks() - in.Reserve.Allocated.Kopecks())
	}
	var extraPaid money.Money
	for i := range months {
		m := &months[i]
		m.Opening = r.Closing
		if err := f.allocate(months[i:], order, plans, i, &r.ReserveRemaining, &extraPaid); err != nil {
			return Result{}, err
		}
		if explain {
			m.describeSources(in.Months[i], i == 0)
		}
		r.Months = append(r.Months, m.MonthPlan)
		r.Closing = m.Closing
		if m.Deficit.Compare(r.Deficit) > 0 {
			r.Deficit = m.Deficit
		}
		for _, code := range m.Warnings {
			r.Warnings = include(r.Warnings, code)
		}
	}
	for _, g := range plans {
		outcome := g.project(in.AsOf, r.Months)
		r.Goals = append(r.Goals, outcome)
		if outcome.ProjectedDate > months[len(months)-1].end || g.metrics.Months > len(months) && g.reached == "" && g.metrics.Missing.IsPositive() {
			r.Warnings = include(r.Warnings, "GOAL_PROJECTION_EXTRAPOLATED")
		}
		if outcome.Shortfall.IsPositive() {
			r.Warnings = include(r.Warnings, "GOAL_SHORTFALL")
		}
	}
	if explain {
		for i, g := range r.Goals {
			if g.Status != "SHORTFALL" || g.TargetDate[:7] > r.Months[len(r.Months)-1].Month {
				continue
			}
			if choice, ok := goalChange(in, opts, r, targets, i); ok {
				r.Goals[i].Alternatives = append(g.Alternatives, choice)
			}
		}
	}
	return r, nil
}

func protect(months []projectionMonth) error {
	var next int64
	for i := len(months) - 1; i >= 0; i-- {
		m := &months[i]
		floor := max(next, m.MinFree.Kopecks())
		var err error
		m.Protected, err = money.FromKopecks(floor)
		if err != nil {
			return err
		}
		next = m.openingNeeded()
	}
	return nil
}

func (m *projectionMonth) openingNeeded() int64 {
	return max(m.requiredOpening, m.Protected.Kopecks()-m.mandatoryNet)
}

func (f forecast) allocate(months []projectionMonth, order []string, plans []goalPlan, index int, reserveLeft, extraPaid *money.Money) error {
	m := &months[0]
	after := m.Opening.Kopecks() + m.mandatoryNet
	closing, err := money.FromKopecks(after)
	if err != nil {
		return err
	}
	m.Closing = closing
	if after < 0 {
		m.Deficit = closing.Abs()
		m.warn("MANDATORY_DEFICIT")
		m.Alternatives = append(m.Alternatives, "REVIEW_INCOME", "REVIEW_ESSENTIAL_COSTS")
	}
	if short := m.requiredOpening - m.Opening.Kopecks(); short > 0 && m.requiredOpening > 0 {
		m.TimingGap, err = money.FromKopecks(short)
		if err != nil {
			return err
		}
		m.warn("TIMING_GAP")
		m.Alternatives = append(m.Alternatives, "REVIEW_PAYMENT_DATES")
	}
	if m.MinFree.IsPositive() && after < m.MinFree.Kopecks() {
		m.warn("MIN_FREE_UNAVAILABLE")
	}
	var spent int64
	remaining := func() int64 { return max(0, after-spent-m.Protected.Kopecks()) }
	take := func(request money.Money) money.Money {
		granted := min(remaining(), request.Kopecks())
		spent += granted
		return positive(granted)
	}
	for _, kind := range order {
		switch kind {
		case reserve:
			requested := choose(pace(*reserveLeft, 12-index), m.override.Reserve)
			m.Reserve = take(positive(min(requested.Kopecks(), reserveLeft.Kopecks())))
			*reserveLeft, _ = reserveLeft.Sub(m.Reserve)
			if m.Reserve.Compare(requested) < 0 {
				m.warn("RESERVE_CAPPED")
			}
		case debtExtra:
			if len(m.DebtPayments) != 0 {
				if err := f.prepay(months, index, after-spent); err != nil {
					return err
				}
				spent += m.DebtExtra.Kopecks()
			} else {
				capacity := max(0, m.capacity.Kopecks()-extraPaid.Kopecks())
				m.DebtExtra = take(positive(min(m.extra.Kopecks(), capacity)))
				*extraPaid, _ = extraPaid.Add(m.DebtExtra)
			}
			if m.DebtExtra.Compare(m.extra) < 0 {
				m.warn("DEBT_EXTRA_CAPPED")
				m.Alternatives = append(m.Alternatives, "REDUCE_DEBT_EXTRA")
			}
		case goals:
			for j := range plans {
				g := &plans[j]
				requested := g.requested(index, m.contributions)
				committed := spent
				amount := take(g.available(m, requested))
				if amount.Compare(requested) < 0 {
					m.warn("GOAL_CONTRIBUTION_CAPPED")
					m.Alternatives = include(m.Alternatives, "REVIEW_GOAL_PRIORITIES")
				}
				g.apply(m, amount, committed)
				m.Goals = append(m.Goals, GoalContribution{g.goal.ID, amount})
				m.GoalTotal, _ = m.GoalTotal.Add(amount)
			}
		case Discretionary:
			m.Discretionary = take(m.discretionary)
			if m.Discretionary.Compare(m.discretionary) < 0 || m.discretionaryCut {
				m.warn("DISCRETIONARY_CAPPED")
				m.Alternatives = append(m.Alternatives, "REDUCE_DISCRETIONARY")
			}
		}
	}
	if m.Protected.Compare(m.MinFree) > 0 && after < m.Protected.Kopecks() {
		m.warn("FUTURE_SHORTFALL")
	}
	m.suggestGoalExtensions(plans, remaining())
	minimum, err := money.FromKopecks(max(m.requiredOpening, -slices.Min(m.dailyNet)))
	if err != nil {
		return err
	}
	m.MinimumOpening = &minimum
	m.Closing, err = money.FromKopecks(after - spent)
	return err
}
