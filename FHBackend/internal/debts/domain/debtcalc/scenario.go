package debtcalc

import (
	"slices"
	"strings"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/platform/validation"
)

func (in ScenarioInput) validate() error {
	switch {
	case !validDate(in.AsOf):
		return validation.Field(ErrInvalid, "as_of", validation.InvalidDate)
	case in.Months < 1 || in.Months > MaxPeriods:
		return validation.Field(ErrInvalid, "months", validation.OutOfRange)
	case in.Reserve.Kopecks() < 0:
		return validation.Field(ErrInvalid, "reserve", validation.NonNegative)
	case in.Goals.Kopecks() < 0:
		return validation.Field(ErrInvalid, "goals", validation.NonNegative)
	case in.Uncertainty.Kopecks() < 0:
		return validation.Field(ErrInvalid, "uncertainty", validation.NonNegative)
	case len(in.Budgets) != 0 && len(in.Budgets) != in.Months:
		return validation.Field(ErrInvalid, "budgets", validation.Mismatch)
	case len(in.Budgets) != 0 && !in.MonthlyBudget.IsZero():
		return validation.Field(ErrInvalid, "monthly_budget", validation.Unexpected)
	case len(in.Extras) != 0 && len(in.Extras) != in.Months:
		return validation.Field(ErrInvalid, "extras", validation.Mismatch)
	case len(in.Extras) != 0 && in.Extra != nil:
		return validation.Field(ErrInvalid, "extra", validation.Unexpected)
	case in.Extra != nil && in.Extra.Kopecks() < 0:
		return validation.Field(ErrInvalid, "extra", validation.NonNegative)
	}
	for i, amount := range in.Extras {
		if amount.Kopecks() < 0 {
			return validation.Field(ErrInvalid, validation.Index("extras", i), validation.NonNegative)
		}
	}
	return nil
}

func CompareStrategies(in ScenarioInput, debts []DebtSnapshot) ([]ScenarioResult, error) {
	if len(debts) == 0 || len(debts) > 20 {
		return nil, ErrInvalid
	}
	if err := in.validate(); err != nil {
		return nil, err
	}
	start, _ := time.Parse(time.DateOnly, in.AsOf)
	if monthDate(start, in.Months-1).Year() > 9999 {
		return nil, validation.Field(ErrInvalid, "months", validation.OutOfRange)
	}
	debts = slices.Clone(debts)
	slices.SortFunc(debts, func(a, b DebtSnapshot) int { return strings.Compare(a.ID, b.ID) })
	for i, d := range debts {
		if i > 0 && d.ID == debts[i-1].ID || !d.valid() {
			return nil, ErrInvalid
		}
	}
	out := make([]ScenarioResult, 0, 3)
	for _, strategy := range []string{Avalanche, Snowball, Personalized} {
		result, err := simulate(strategy, in, debts, start)
		if err != nil {
			return nil, err
		}
		out = append(out, result)
	}
	return out, nil
}

func (d DebtSnapshot) valid() bool {
	if d.ID == "" || d.Revision < 0 || !d.Balance.IsPositive() || d.Terms.validateRates() != nil ||
		d.Kind == "CARD" && d.Terms.Calculated() || len(d.Installments) > MaxPeriods ||
		d.GraceUntil != "" && !validDate(d.GraceUntil) || d.GraceAmount != nil && d.GraceAmount.Kopecks() < 0 {
		return false
	}
	if d.FirstMinimum != nil && (d.FirstMinimum.Kopecks() < 0 || d.FirstMinimum.Compare(d.Balance) > 0 ||
		d.Terms.MinimumPayment == nil || d.FirstMinimum.Compare(*d.Terms.MinimumPayment) > 0 || len(d.Installments) > 0) {
		return false
	}
	var prev string
	for i, row := range d.Installments {
		if !validDate(row.DueDate) || row.DueDate < prev || row.Amount.Kopecks() < 0 || row.Amount.IsZero() && i != len(d.Installments)-1 ||
			row.Principal.Kopecks() < 0 || row.Interest.Kopecks() < 0 || row.Fees.Kopecks() < 0 || row.Penalties.Kopecks() < 0 {
			return false
		}
		total := row.Principal.Kopecks() + row.Interest.Kopecks() + row.Fees.Kopecks() + row.Penalties.Kopecks()
		if total != 0 && total != row.Amount.Kopecks() {
			return false
		}
		prev = row.DueDate
	}
	return true
}

func (s *ScenarioResult) warn(w string) {
	if !slices.Contains(s.Warnings, w) {
		s.Warnings = append(s.Warnings, w)
	}
}

func (s *ScenarioResult) assume(a string) {
	if !slices.Contains(s.Assumptions, a) {
		s.Assumptions = append(s.Assumptions, a)
	}
}

type simulation struct {
	result    ScenarioResult
	positions []position
	released  money.Money
}

func simulate(strategy string, in ScenarioInput, debts []DebtSnapshot, start time.Time) (ScenarioResult, error) {
	var s simulation
	s.result = ScenarioResult{Strategy: strategy, Feasible: true, Warnings: []string{},
		Assumptions: []string{"ESTIMATED", "MONTHLY_CASH_FLOW", "NO_NEW_BORROWING"}}
	if err := s.openPositions(in.AsOf, debts); err != nil {
		return ScenarioResult{}, err
	}
	for i := range in.Months {
		date := monthDate(start, i)
		end := time.Date(date.Year(), date.Month()+1, 0, 0, 0, 0, 0, time.UTC).Format(time.DateOnly)
		available, err := in.available(i)
		if err != nil {
			field := "monthly_budget"
			if len(in.Budgets) > 0 {
				field = validation.Index("budgets", i)
			}
			return ScenarioResult{}, validation.Field(err, field, validation.OutOfRange)
		}
		month := ScenarioMonth{Month: end[:7], Available: available}
		active, err := s.minimums(&month, end, i == 0)
		if err != nil {
			return ScenarioResult{}, err
		}
		if s.result.Feasible {
			free, _ := available.Sub(month.Minimum)
			budget := in.extraLimit(i, free, s.released, &s.result)
			if err := distribute(active, budget, end, &s.result); err != nil {
				return ScenarioResult{}, err
			}
			if err := s.recordPayments(&month, active, end, in.Redirect); err != nil {
				return ScenarioResult{}, err
			}
		}
		s.result.Months = append(s.result.Months, month)
		if !s.result.Feasible || s.result.PayoffMonth != "" {
			break
		}
	}
	return s.result, nil
}

func (s *simulation) openPositions(asOf string, debts []DebtSnapshot) error {
	s.positions = make([]position, len(debts))
	for i, debt := range debts {
		s.positions[i] = position{debt: debt, lastDate: asOf, balance: debt.Balance}
		for j, row := range debt.Installments {
			fixedCharge := row.Fees.IsPositive() || row.Penalties.IsPositive() || row.Principal.IsZero()
			if row.Contractual && fixedCharge && row.Amount.IsPositive() {
				s.positions[i].contractualEnd = j + 1
			}
		}
		if a := debt.OpenInterest; a != nil {
			s.positions[i].accrued = *a
			s.positions[i].accrued.Period = slices.Clip(a.Period)
			if a.UnknownRate {
				s.result.assume("UNKNOWN_RATE_EXCLUDED")
			}
		}
		for _, assumption := range debt.Terms.assumptions() {
			s.result.assume(assumption)
		}
		if debt.Kind == "CARD" {
			s.result.assume("GRACE_NOT_GUARANTEED")
		}
		if debt.GraceAmount != nil && debt.GraceUntil != "" {
			s.positions[i].grace = *debt.GraceAmount
			s.positions[i].graceExtraDate = lastGraceExtraDate(debt.GraceUntil)
		}
		if !debt.Terms.AllowShorten && !debt.Terms.AllowLower {
			s.result.assume("EXTRA_RESTRICTED")
		}
		if err := add(&s.result.Remaining, debt.Balance); err != nil {
			return err
		}
	}
	return nil
}

func (s *simulation) minimums(month *ScenarioMonth, end string, first bool) ([]*position, error) {
	var active []*position
	var graceDue bool
	for j := range s.positions {
		p := &s.positions[j]
		if p.settled() {
			continue
		}
		active = append(active, p)
		if p.grace.IsPositive() && p.debt.GraceUntil <= end {
			graceDue = true
		}
		if err := p.minimum(end, first, &s.result); err != nil {
			return nil, err
		}
		if err := add(&month.Minimum, p.payment.Minimum); err != nil {
			return nil, err
		}
	}
	if month.Available.Compare(month.Minimum) < 0 {
		var err error
		month.Shortfall, err = month.Minimum.Sub(month.Available)
		if err != nil {
			return nil, err
		}
		s.result.Feasible = false
		s.result.warn("INSUFFICIENT_FOR_MINIMUM")
	}
	if !s.result.Feasible {
		if graceDue {
			s.result.warn("GRACE_NOT_COVERED")
		}
		for _, p := range active {
			p.payment.Balance = p.opening
			month.Payments = append(month.Payments, p.payment)
		}
	}
	return active, nil
}

func (s *simulation) recordPayments(month *ScenarioMonth, active []*position, end string, redirect bool) error {
	canRedirect := false
	for _, p := range active {
		if p.grace.IsPositive() && (p.debt.GraceUntil <= end || p.balance.IsZero()) {
			s.result.warn("GRACE_NOT_COVERED")
			p.grace = money.Money{}
		}
		p.payment.Balance = p.balance
		month.Payments = append(month.Payments, p.payment)
		if p.settled() && p.regular.IsPositive() {
			if err := add(&s.released, p.regular); err != nil {
				return err
			}
			canRedirect = true
		}
		if add(&month.Extra, p.payment.Extra) != nil || add(&s.result.TotalInterest, p.payment.Interest) != nil ||
			add(&s.result.TotalFees, p.payment.Fees) != nil {
			return money.ErrRange
		}
		principal, _ := p.opening.Sub(p.balance)
		s.result.Remaining, _ = s.result.Remaining.Sub(principal)
	}
	if add(&s.result.TotalPaid, month.Minimum) != nil || add(&s.result.TotalPaid, month.Extra) != nil {
		return money.ErrRange
	}
	if s.result.Remaining.IsZero() && !slices.ContainsFunc(active, func(p *position) bool { return !p.settled() }) {
		s.result.PayoffMonth = month.Month
	} else if !redirect && canRedirect {
		s.result.warn("REDIRECT_AVAILABLE")
	}
	return nil
}

func (in ScenarioInput) available(i int) (money.Money, error) {
	budget := in.MonthlyBudget
	if len(in.Budgets) > 0 {
		budget = in.Budgets[i]
	}
	return money.FromKopecks(budget.Kopecks() - in.Reserve.Kopecks() - in.Goals.Kopecks() - in.Uncertainty.Kopecks())
}

func (in ScenarioInput) extraLimit(i int, free, released money.Money, result *ScenarioResult) money.Money {
	if in.Extra == nil && len(in.Extras) == 0 {
		if in.Redirect {
			return free
		}
		return subtractFloor(free, released)
	}
	var requested money.Money
	if in.Extra != nil {
		requested = *in.Extra
	} else {
		requested = in.Extras[i]
	}
	n := requested.Kopecks()
	if in.Redirect {
		n += released.Kopecks()
	}
	if n > free.Kopecks() {
		result.warn("EXTRA_CAPPED")
		return free
	}
	out, _ := money.FromKopecks(n)
	return out
}

func add(a *money.Money, b money.Money) error {
	v, err := a.Add(b)
	if err == nil {
		*a = v
	}
	return err
}

func subtractFloor(a, b money.Money) money.Money {
	if a.Compare(b) <= 0 {
		return money.Money{}
	}
	r, _ := a.Sub(b)
	return r
}
