package debtcalc

import (
	"slices"

	"FinanceHelperBackend/internal/finance/domain/money"
)

type Projection struct {
	Balance money.Money
	last    string
	accrued Accrual
	changed bool
}

func NewProjection(asOf string, balance money.Money, carry *Accrual) Projection {
	p := Projection{Balance: balance, last: asOf}
	if carry != nil {
		p.accrued = *carry
	}
	return p
}

func (p Projection) position(t Terms) position {
	p.accrued.Period = slices.Clip(p.accrued.Period)
	return position{debt: DebtSnapshot{Terms: t}, balance: p.Balance, lastDate: p.last, accrued: p.accrued, changed: p.changed}
}

func (p *Projection) update(s position) {
	p.Balance, p.last, p.accrued, p.changed = s.balance, s.lastDate, s.accrued, s.changed
}

func (p *Projection) Fixed(date string, principal money.Money) {
	p.Balance = subtractFloor(p.Balance, principal)
	if date >= p.last {
		p.last, p.accrued = date, Accrual{}
	}
}

func (p *Projection) Estimate(t Terms, row Installment) (ScenarioPayment, bool, error) {
	s := p.position(t)
	r := ScenarioResult{Feasible: true}
	if err := s.due(row, &r); err != nil {
		return ScenarioPayment{}, false, err
	}
	p.update(s)
	return s.payment, !r.Feasible, nil
}

func (p Projection) Payoff(t Terms, end string) (money.Money, error) {
	s := p.position(t)
	if err := s.accrued.Accrue(t, s.balance, s.lastDate, end); err != nil {
		return money.Money{}, err
	}
	interest, err := s.accrued.unpaid(t.rounding())
	if err != nil {
		return money.Money{}, err
	}
	return s.balance.Add(interest)
}

func (p *Projection) Prepay(t Terms, end string, limit money.Money) (ScenarioPayment, error) {
	s := p.position(t)
	if _, err := s.extra(limit, end, &ScenarioResult{}); err != nil {
		return ScenarioPayment{}, err
	}
	p.update(s)
	return s.payment, nil
}
