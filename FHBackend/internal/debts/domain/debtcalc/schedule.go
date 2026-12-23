package debtcalc

import (
	"math/big"
	"slices"

	"FinanceHelperBackend/internal/finance/domain/money"
)

const ScheduleVersion = "2"

func GenerateSchedule(t Terms, asOf string, opening money.Money) (Plan, error) {
	return Accrual{}.GenerateSchedule(t, asOf, opening)
}

func (a Accrual) GenerateSchedule(t Terms, asOf string, opening money.Money) (Plan, error) {
	if !opening.IsPositive() || !t.Calculated() || !validDate(asOf) || t.validateRates() != nil {
		return Plan{}, ErrInvalid
	}
	dates, err := t.dates(asOf)
	if err != nil {
		return Plan{}, err
	}
	return t.schedule(asOf, opening, dates, a, nil, false)
}

func SimulateEarlyRepayment(t Terms, asOf string, opening, amount money.Money, date, option string) (Plan, error) {
	plan, err := GenerateSchedule(t, asOf, opening)
	if err != nil {
		return Plan{}, err
	}
	rows := plan.Installments
	for len(rows) > 0 && rows[0].DueDate <= date {
		asOf, opening = rows[0].DueDate, rows[0].Balance
		rows = rows[1:]
	}
	return RecalculateEarly(t, asOf, opening, amount, date, option, rows)
}

func RecalculateEarly(t Terms, previousDate string, remaining, amount money.Money, date, option string, installments []Installment) (Plan, error) {
	var a Accrual
	if err := a.Accrue(t, remaining, previousDate, date); err != nil {
		return Plan{}, err
	}
	return a.RecalculateEarly(t, remaining, amount, date, option, installments)
}

func (a Accrual) RecalculateEarly(t Terms, remaining, amount money.Money, date, option string, installments []Installment) (Plan, error) {
	allowed := option == Shorten && t.AllowShorten || option == Lower && t.AllowLower
	if !t.Calculated() || t.validateRates() != nil || !amount.IsPositive() || amount.Compare(remaining) > 0 ||
		!validDate(date) || !allowed || len(installments) > MaxPeriods {
		return Plan{}, ErrInvalid
	}
	if amount == remaining {
		return Plan{Installments: []Installment{}, Assumptions: append(t.assumptions(), "VERIFY_FINAL_INTEREST_AND_FEES")}, nil
	}
	if len(installments) == 0 {
		return Plan{}, ErrInvalid
	}
	dates := make([]string, len(installments))
	prev := date
	for i, row := range installments {
		if !validDate(row.DueDate) || row.DueDate <= prev || row.Fees.Kopecks() < 0 || row.Penalties.Kopecks() < 0 ||
			row.Interest.Kopecks() < 0 || row.Principal.Kopecks() < 0 || row.Amount.Kopecks() < 0 {
			return Plan{}, ErrInvalid
		}
		dates[i], prev = row.DueDate, row.DueDate
	}
	opening, _ := remaining.Sub(amount)
	return t.schedule(date, opening, dates, a, installments, option == Shorten)
}

func (t Terms) schedule(start string, balance money.Money, dates []string, carry Accrual, prior []Installment, shorten bool) (Plan, error) {
	if carry.Paid.Kopecks() < 0 {
		return Plan{}, ErrInvalid
	}
	p := Plan{Installments: make([]Installment, 0, len(dates)), Assumptions: t.assumptions()}
	if carry.UnknownRate && t.AnnualRate != nil {
		p.Assumptions = append(p.Assumptions, "UNKNOWN_RATE_EXCLUDED")
	}
	days := make([]int64, len(dates))
	prev := start
	for i, date := range dates {
		days[i], prev = t.days(prev, date), date
	}
	regular, err := rounded(big.NewInt(balance.Kopecks()), big.NewInt(int64(len(dates))), t.rounding())
	if err != nil {
		return Plan{}, err
	}
	if shorten {
		regular = prior[0].Principal
		if t.Method == Annuity {
			regular, err = regular.Add(prior[0].Interest)
			if err != nil {
				return Plan{}, err
			}
			if regular.IsZero() && prior[0].Amount.IsPositive() {
				regular, err = money.FromKopecks(prior[0].Amount.Kopecks() - prior[0].Fees.Kopecks() - prior[0].Penalties.Kopecks())
				if err != nil || !regular.IsPositive() {
					return Plan{}, ErrInvalid
				}
				p.Assumptions = append(p.Assumptions, "ESTIMATED_ALLOCATION")
			}
		}
	}
	var rate money.Decimal
	carry.Period = slices.Clip(carry.Period)
	for i, date := range dates {
		segments := t.segments(balance, start, date)
		last := segments[len(segments)-1]
		if err := carry.add(t, segments); err != nil {
			return Plan{}, err
		}
		if t.Method == Annuity && !shorten && (i == 0 || last.AnnualRate != rate || len(segments) > 1) {
			regular, err = payment(balance, last, carry, days[i+1:], t.rounding())
			if err != nil {
				return Plan{}, err
			}
		}
		rate = last.AnnualRate
		interest, err := carry.unpaid(t.rounding())
		if err != nil {
			return Plan{}, err
		}
		carry = Accrual{}
		principal := regular
		if t.Method == Annuity {
			principal, _ = regular.Sub(interest)
		}
		if i == len(dates)-1 || principal.Compare(balance) > 0 {
			principal = balance
		}
		if principal.Kopecks() < 0 || principal.IsZero() && interest.IsZero() {
			return Plan{}, ErrInvalid
		}
		balance, _ = balance.Sub(principal)
		row := Installment{DueDate: date, Principal: principal, Interest: interest, Balance: balance}
		if prior != nil {
			row.Fees, row.Penalties = prior[i].Fees, prior[i].Penalties
		}
		if err := p.append(row); err != nil {
			return Plan{}, err
		}
		if balance.IsZero() {
			break
		}
		start = date
	}
	return p, nil
}

func (p *Plan) append(row Installment) error {
	var err error
	row.Amount, err = money.FromKopecks(row.Principal.Kopecks() + row.Interest.Kopecks() + row.Fees.Kopecks() + row.Penalties.Kopecks())
	if err != nil {
		return err
	}
	p.TotalInterest, err = p.TotalInterest.Add(row.Interest)
	if err != nil {
		return err
	}
	p.TotalAmount, err = p.TotalAmount.Add(row.Amount)
	if err != nil {
		return err
	}
	p.Installments = append(p.Installments, row)
	return nil
}

func payment(balance money.Money, last money.InterestSegment, carry Accrual, futureDays []int64, mode money.Rounding) (money.Money, error) {
	initial := new(big.Rat).SetInt64(carry.Daily.Kopecks() - carry.Paid.Kopecks())
	for _, part := range carry.Period {
		accrued := dailyRate(part)
		accrued.Mul(accrued, new(big.Rat).SetInt64(part.Days))
		accrued.Mul(accrued, new(big.Rat).SetInt64(part.Principal.Kopecks()))
		initial.Add(initial, accrued)
	}
	if initial.Sign() < 0 {
		initial.SetInt64(0)
	}
	initial.Add(initial, new(big.Rat).SetInt64(balance.Kopecks()))
	numerator := initial.Num()
	denominator := initial.Denom()
	weight := new(big.Int).Set(denominator)
	rate := dailyRate(last)
	var factor big.Int
	for _, days := range futureDays {
		factor.Mul(rate.Num(), big.NewInt(days))
		factor.Add(&factor, rate.Denom())
		numerator.Mul(numerator, &factor)
		denominator.Mul(denominator, rate.Denom())
		weight.Mul(weight, &factor)
		weight.Add(weight, denominator)
	}
	return rounded(numerator, weight, mode)
}

func dailyRate(segment money.InterestSegment) *big.Rat {
	rate, _ := new(big.Rat).SetString(segment.AnnualRate.String())
	return rate.Quo(rate, new(big.Rat).SetInt64(segment.DaysInYear))
}

func rounded(num, den *big.Int, mode money.Rounding) (money.Money, error) {
	var q, r big.Int
	q.QuoRem(num, den, &r)
	half := r.Lsh(&r, 1).Cmp(den)
	if half > 0 || half == 0 && (mode == money.HalfUp || q.Bit(0) == 1) {
		q.Add(&q, big.NewInt(1))
	}
	if !q.IsInt64() {
		return money.Money{}, money.ErrRange
	}
	return money.FromKopecks(q.Int64())
}
