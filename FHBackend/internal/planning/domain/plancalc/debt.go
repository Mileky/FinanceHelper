package plancalc

import (
	"cmp"
	"slices"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/domain/money"
)

type forecast struct {
	input     Input
	templates []projectionMonth
	index     map[string]int
}

func newForecast(in Input, templates []projectionMonth) (forecast, error) {
	f := forecast{input: in, templates: templates, index: make(map[string]int, len(in.Debts))}
	for i, d := range in.Debts {
		if _, exists := f.index[d.DebtID]; exists || d.DebtID == "" || d.Balance.Kopecks() < 0 || len(d.Periods) != len(in.Months) {
			return forecast{}, ErrInvalid
		}
		for _, p := range d.Periods {
			if !validAmounts(p.Minimum, &p.ScenarioExtra, &p.Committed) {
				return forecast{}, ErrInvalid
			}
		}
		f.index[d.DebtID] = i
	}
	return f, nil
}

func (f forecast) project(start int, previous []debtcalc.Projection) ([]projectionMonth, error) {
	months := slices.Clone(f.templates[start:])
	for j := range months {
		i := start + j
		m, src := &months[j], f.input.Months[i]
		m.Warnings = slices.Clip(m.Warnings)
		if len(f.input.Debts) > 0 {
			if err := f.minimums(m, &src, i, previous); err != nil {
				return nil, err
			}
			previous = m.positions
		}
		if err := m.compose(src, i); err != nil {
			return nil, err
		}
	}
	return months, protect(months)
}

func (d DebtBasis) terms() debtcalc.Terms {
	if d.Pricing != nil {
		return *d.Pricing
	}
	return debtcalc.Terms{}
}

func MandatoryMonths(in Input) ([]MonthInput, error) {
	months := slices.Clone(in.Months)
	if len(in.Debts) == 0 {
		return months, nil
	}
	templates, _, _, err := prepare(in, Options{Horizon: len(months)})
	if err != nil {
		return nil, err
	}
	f, err := newForecast(in, templates)
	if err != nil {
		return nil, err
	}
	var previous []debtcalc.Projection
	for i := range months {
		m := &templates[i]
		if err := f.minimums(m, &months[i], i, previous); err != nil {
			return nil, err
		}
		months[i].Warnings = m.Warnings
		previous = m.positions
	}
	return months, nil
}

func (f forecast) minimums(m *projectionMonth, src *MonthInput, i int, previous []debtcalc.Projection) error {
	m.DebtPayments = make([]DebtPayment, len(f.input.Debts))
	m.positions = slices.Clone(previous)
	if i == 0 {
		m.positions = make([]debtcalc.Projection, len(f.input.Debts))
		for j, d := range f.input.Debts {
			m.positions[j] = debtcalc.NewProjection(f.input.AsOf, d.Balance, d.OpenInterest)
		}
	}
	events := slices.Clone(src.Events)
	for j, d := range f.input.Debts {
		terms := d.Periods[i]
		m.DebtPayments[j].DebtID = d.DebtID
		if !terms.Unscheduled || m.positions[j].Balance.IsZero() {
			continue
		}
		if terms.Minimum == nil {
			m.warn("UNKNOWN_DEBT_MINIMUM")
		} else if terms.Minimum.IsPositive() {
			events = append(events, Event{ID: d.DebtID, DebtID: d.DebtID, Kind: Debt, Date: m.end, Amount: *terms.Minimum,
				SystemCode: "MANDATORY_PAYMENTS", Source: "DEBT_ESTIMATED_MINIMUM"})
			m.warn("REPEATED_MONTHLY_MINIMUM")
		}
	}
	slices.SortStableFunc(events, func(a, b Event) int { return cmp.Compare(a.Date, b.Date) })
	src.Events = events[:0]
	for _, e := range events {
		j, ok := f.index[e.DebtID]
		if !ok || e.Kind != Debt {
			src.Events = append(src.Events, e)
			continue
		}
		if err := m.installment(j, f.input.Debts[j], &e); err != nil {
			return err
		}
		if e.Amount.IsPositive() {
			src.Events = append(src.Events, e)
		}
	}
	for j, d := range f.input.Debts {
		p, terms := &m.DebtPayments[j], d.Periods[i]
		p.Balance = m.positions[j].Balance
		if !terms.AllowExtra || p.Balance.IsZero() {
			continue
		}
		p.Capacity = positive(p.Balance.Kopecks() - terms.Committed.Kopecks())
		if terms.Committed.IsZero() && d.Pricing != nil {
			var err error
			p.Capacity, err = m.positions[j].Payoff(*d.Pricing, m.end)
			if err != nil {
				return err
			}
		}
	}
	return nil
}

func (m *projectionMonth) installment(j int, d DebtBasis, e *Event) error {
	if !validAmounts(&e.Amount, &e.Charges, e.ScheduledBalance) || e.Amount.Compare(e.Charges) < 0 {
		return ErrInvalid
	}
	p, s := &m.DebtPayments[j], &m.positions[j]
	principal, _ := e.Amount.Sub(e.Charges)
	switch {
	case e.Source == "DEBT_ESTIMATED_MINIMUM", e.Source == "DEBT_CALCULATED" && principal.IsPositive():
		if s.Balance.IsZero() {
			e.Amount = money.Money{}
			return nil
		}
		row := debtcalc.Installment{DueDate: e.Date, Amount: e.Amount}
		if e.Source == "DEBT_CALCULATED" {
			row.Principal, row.Interest = principal, e.Charges
			if e.ScheduledBalance != nil {
				row.Balance = *e.ScheduledBalance
			}
		}
		payment, short, err := s.Estimate(d.terms(), row)
		if err != nil {
			return err
		}
		e.Amount, e.Charges = payment.Minimum, payment.Interest
		if short {
			e.Charges = e.Amount
			m.warn("MINIMUM_BELOW_CHARGES")
		}
	default:
		s.Fixed(e.Date, principal)
	}
	var err error
	if p.Minimum, err = p.Minimum.Add(e.Amount); err != nil {
		return err
	}
	p.Charges, err = p.Charges.Add(e.Charges)
	return err
}

func prepaymentOrder(payments []DebtPayment) []int {
	order := make([]int, 0, len(payments))
	for j, p := range payments {
		if p.Capacity.IsPositive() {
			order = append(order, j)
		}
	}
	slices.SortFunc(order, func(a, b int) int {
		x, y := payments[a], payments[b]
		return cmp.Or(x.Balance.Compare(y.Balance), cmp.Compare(x.DebtID, y.DebtID))
	})
	return order
}

type prepayment struct {
	payments  []DebtPayment
	positions []debtcalc.Projection
	paid      int64
	interest  money.Money
}

func (f forecast) distribute(m *projectionMonth, i int, order []int, limit int64) (prepayment, error) {
	payments := slices.Clone(m.DebtPayments)
	left := limit
	give := func(j int, request int64) {
		p := &payments[j]
		n := min(left, request, p.Capacity.Kopecks())
		p.Extra = positive(p.Extra.Kopecks() + n)
		p.Capacity = positive(p.Capacity.Kopecks() - n)
		left -= n
	}
	if len(m.override.DebtTargets) > 0 {
		for _, target := range m.override.DebtTargets {
			give(f.index[target.DebtID], target.Amount.Kopecks())
		}
	} else {
		for _, j := range order {
			give(j, f.input.Debts[j].Periods[i].ScenarioExtra.Kopecks())
		}
		manual := max(0, limit-f.input.Months[i].DebtExtra.Kopecks())
		for _, j := range order {
			before := left
			give(j, manual)
			manual -= before - left
		}
	}
	positions := slices.Clone(m.positions)
	var interest money.Money
	for j := range payments {
		p := &payments[j]
		if p.Extra.IsZero() {
			continue
		}
		part, err := positions[j].Prepay(f.input.Debts[j].terms(), m.end, p.Extra)
		if err != nil {
			return prepayment{}, err
		}
		if part.Extra != p.Extra {
			left += p.Extra.Kopecks() - part.Extra.Kopecks()
			p.Capacity = money.Money{}
		}
		p.Extra, p.Balance = part.Extra, positions[j].Balance
		p.Charges, err = p.Charges.Add(part.Interest)
		if err != nil {
			return prepayment{}, err
		}
		interest, _ = interest.Add(part.Interest)
	}
	return prepayment{payments: payments, positions: positions, paid: limit - left, interest: interest}, nil
}

func (f forecast) prepay(months []projectionMonth, i int, cash int64) error {
	m := &months[0]
	high := min(m.extra.Kopecks(), cash-m.MinFree.Kopecks())
	if high <= 0 {
		return nil
	}
	order := prepaymentOrder(m.DebtPayments)
	if len(order) == 0 {
		return nil
	}
	before := *m
	var extraInterest money.Money
	low, trial := int64(0), high
	for low < high {
		candidate, err := f.distribute(&before, i, order, trial)
		if err != nil {
			return err
		}
		future, err := f.project(i+1, candidate.positions)
		if err != nil {
			return err
		}
		floor := m.MinFree.Kopecks()
		if len(future) > 0 {
			floor = max(floor, future[0].openingNeeded())
		}
		if candidate.paid <= cash-floor {
			m.DebtPayments, m.DebtExtra, m.Protected = candidate.payments, positive(candidate.paid), positive(floor)
			m.positions, extraInterest = candidate.positions, candidate.interest
			copy(months[1:], future)
			low = trial
		} else {
			high = trial - 1
		}
		trial = low + (high-low+1)/2
	}
	if extraInterest.IsPositive() {
		var err error
		m.Charges, err = m.Charges.Add(extraInterest)
		if err != nil {
			return err
		}
		src := f.input.Months[i]
		src.Events = append(slices.Clip(m.events), Event{Kind: Debt, SystemCode: "MANDATORY_PAYMENTS", Amount: extraInterest, Charges: extraInterest})
		m.CategoryExcess = []CategoryExcess{}
		m.discretionary = m.beforeBudget
		return m.budgets(src)
	}
	return nil
}
