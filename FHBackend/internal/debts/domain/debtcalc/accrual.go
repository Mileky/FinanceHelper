package debtcalc

import "FinanceHelperBackend/internal/finance/domain/money"

type Accrual struct {
	Period      []money.InterestSegment `json:"period,omitempty"`
	Daily       money.Money             `json:"daily"`
	Paid        money.Money             `json:"paid"`
	UnknownRate bool                    `json:"unknown_rate"`
}

func (a *Accrual) Accrue(t Terms, principal money.Money, from, until string) error {
	if !validDate(from) || !validDate(until) || from > until || principal.Kopecks() < 0 || t.validateRates() != nil {
		return ErrInvalid
	}
	if from == until || principal.IsZero() {
		return nil
	}
	if rate, _ := t.rateAt(from); rate == nil {
		a.UnknownRate = true
	}
	return a.add(t, t.segments(principal, from, until))
}

func (a *Accrual) add(t Terms, segments []money.InterestSegment) error {
	if t.timing() == money.PerPeriod {
		if len(a.Period) == 0 {
			a.Period = segments
		} else {
			a.Period = append(a.Period, segments...)
		}
		return nil
	}
	daily, err := money.SimpleInterest(segments, t.rounding(), money.Daily)
	if err != nil {
		return err
	}
	a.Daily, err = a.Daily.Add(daily)
	return err
}

func (a Accrual) unpaid(mode money.Rounding) (money.Money, error) {
	amount, err := money.SimpleInterest(a.Period, mode, money.PerPeriod)
	if err != nil {
		return money.Money{}, err
	}
	gross, err := amount.Add(a.Daily)
	if err != nil || gross.Compare(a.Paid) <= 0 {
		return money.Money{}, err
	}
	return gross.Sub(a.Paid)
}
