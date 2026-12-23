package debtcalc

import (
	"cmp"
	"math/big"
	"slices"
	"strings"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

type position struct {
	debt                             DebtSnapshot
	next, contractualEnd             int
	lastDate                         string
	graceExtraDate                   string
	accrued                          Accrual
	balance, opening, regular, grace money.Money
	changed                          bool
	payment                          ScenarioPayment
}

func (p *position) settled() bool {
	return p.balance.IsZero() && p.next >= p.contractualEnd
}

func (p *position) minimum(end string, first bool, result *ScenarioResult) error {
	p.opening = p.balance
	p.payment = ScenarioPayment{DebtID: p.debt.ID}
	rows := p.debt.Installments
	if p.next >= len(rows) {
		return p.recurringMinimum(end, first, result)
	}
	for p.next < len(rows) && rows[p.next].DueDate <= end && !p.settled() {
		row := rows[p.next]
		if row.Amount.IsPositive() {
			if err := p.due(row, result); err != nil {
				return err
			}
		}
		p.next++
	}
	return nil
}

func (p *position) recurringMinimum(end string, first bool, result *ScenarioResult) error {
	minimum := p.debt.Terms.MinimumPayment
	if minimum == nil {
		result.Feasible = false
		result.warn("UNKNOWN_MINIMUM")
		return nil
	}
	adjusted := first && p.debt.FirstMinimum != nil
	if adjusted {
		minimum = p.debt.FirstMinimum
	}
	if minimum.IsPositive() {
		result.assume("REPEATED_MONTHLY_MINIMUM")
		if err := p.due(Installment{DueDate: end, Amount: *minimum}, result); err != nil {
			return err
		}
	}
	if adjusted && minimum.Compare(p.opening) < 0 {
		p.regular = *p.debt.Terms.MinimumPayment
	}
	return nil
}

func (p *position) due(row Installment, result *ScenarioResult) error {
	t := p.debt.Terms
	date := max(row.DueDate, p.lastDate)
	fees, err := row.Fees.Add(row.Penalties)
	if err != nil {
		return err
	}
	interest := row.Interest
	known := !row.unknownAllocation()
	rate, _ := t.rateAt(date)
	if !known && row.Contractual {
		result.warn("UNKNOWN_ALLOCATION")
	}
	reprice := p.changed && rate != nil && date > p.lastDate && row.Principal.IsPositive()
	if row.DueDate >= p.lastDate {
		if !known || reprice {
			result.assume("ESTIMATED_ALLOCATION")
			if err := p.accrued.Accrue(t, p.balance, p.lastDate, date); err != nil {
				return err
			}
			interest, err = p.accrued.unpaid(t.rounding())
			if err != nil {
				return err
			}
		}
		p.lastDate, p.accrued = date, Accrual{}
	}
	charges, err := fees.Add(interest)
	if err != nil {
		return err
	}
	amount := row.Amount
	if reprice && t.AllowShorten && t.Method == Differentiated && known {
		amount, err = row.Principal.Add(charges)
		if err != nil {
			return err
		}
	}
	if reprice && !t.AllowShorten && known {
		original, err := row.Balance.Add(row.Principal)
		if err != nil {
			return err
		}
		if original.Compare(p.balance) > 0 {
			num := new(big.Int).Mul(big.NewInt(row.Principal.Kopecks()), big.NewInt(p.balance.Kopecks()))
			share, err := rounded(num, big.NewInt(original.Kopecks()), t.rounding())
			if err != nil {
				return err
			}
			amount, err = share.Add(charges)
			if err != nil {
				return err
			}
			result.assume("PROPORTIONAL_LOWER_PAYMENT")
		}
	}
	if amount.Compare(charges) < 0 {
		result.Feasible = false
		result.warn("MINIMUM_BELOW_CHARGES")
		return add(&p.payment.Minimum, amount)
	}
	principal, _ := amount.Sub(charges)
	if principal.Compare(p.balance) > 0 {
		if row.Contractual && !known {
			result.warn("UNKNOWN_ALLOCATION")
			gap, _ := principal.Sub(p.balance)
			if p.payment.Unallocated == nil {
				p.payment.Unallocated = new(money.Money)
			}
			if err := add(p.payment.Unallocated, gap); err != nil {
				return err
			}
		} else {
			amount, _ = p.balance.Add(charges)
		}
		principal = p.balance
	}
	if !p.regular.IsPositive() || principal.Compare(p.balance) < 0 {
		p.regular = amount
	}
	p.balance, _ = p.balance.Sub(principal)
	p.creditGrace(date, amount)
	if add(&p.payment.Minimum, amount) != nil || add(&p.payment.Interest, interest) != nil || add(&p.payment.Fees, fees) != nil {
		return money.ErrRange
	}
	return nil
}

func (p *position) creditGrace(date string, amount money.Money) {
	if date <= p.debt.GraceUntil {
		p.grace = subtractFloor(p.grace, amount)
	}
}

func (p *position) eligible() bool {
	return p.balance.IsPositive() && (p.debt.Terms.AllowShorten || p.debt.Terms.AllowLower)
}

func (p *position) uncommittedPrincipal() money.Money {
	free := p.balance
	for _, row := range p.debt.Installments[p.next:p.contractualEnd] {
		if !row.Contractual || !row.unknownAllocation() {
			continue
		}
		free = subtractFloor(free, row.Amount)
		if free.IsZero() {
			break
		}
	}
	return free
}

func (row Installment) unknownAllocation() bool {
	return row.Principal.IsZero() && row.Interest.IsZero() && row.Fees.IsZero() && row.Penalties.IsZero()
}

func (p *position) extra(limit money.Money, end string, result *ScenarioResult) (money.Money, error) {
	if limit.IsZero() || p.balance.IsZero() {
		return money.Money{}, nil
	}
	if p.next < p.contractualEnd {
		free := p.uncommittedPrincipal()
		if free.Compare(limit) < 0 {
			result.assume("CREDITOR_SCHEDULE_RETAINED")
			limit = free
		}
		if limit.IsZero() {
			return money.Money{}, nil
		}
	}
	t := p.debt.Terms
	accrued := p.accrued
	if err := accrued.Accrue(t, p.balance, p.lastDate, end); err != nil {
		return money.Money{}, err
	}
	paid, principal := limit, limit
	if limit.Compare(p.balance) >= 0 {
		interest, err := accrued.unpaid(t.rounding())
		if err != nil {
			return money.Money{}, err
		}
		if interest.Compare(limit) >= 0 {
			result.warn("VERIFY_FINAL_INTEREST_AND_FEES")
			return money.Money{}, nil
		}
		principal, _ = limit.Sub(interest)
		if principal.Compare(p.balance) > 0 {
			principal = p.balance
			paid, _ = principal.Add(interest)
		}
		if err := add(&p.payment.Interest, interest); err != nil {
			return money.Money{}, err
		}
		accrued = Accrual{}
		result.assume("VERIFY_FINAL_INTEREST_AND_FEES")
	}
	p.accrued = accrued
	p.changed, p.lastDate = true, end
	p.creditGrace(end, paid)
	p.balance, _ = p.balance.Sub(principal)
	return paid, add(&p.payment.Extra, paid)
}

func (p *position) dailyCost(end string) *big.Rat {
	t := p.debt.Terms
	rate, _ := t.rateAt(end)
	cost := new(big.Rat)
	if rate != nil && (p.grace.Compare(p.balance) < 0 || p.debt.GraceUntil <= end) {
		cost = dailyRate(money.InterestSegment{AnnualRate: *rate, DaysInYear: t.basis()})
	}
	if p.next < len(p.debt.Installments) {
		row := p.debt.Installments[p.next]
		charges := row.Fees.Kopecks() + row.Penalties.Kopecks()
		if rate == nil {
			charges += row.Interest.Kopecks()
		}
		days := max(1, t.days(end, row.DueDate))
		daily := big.NewRat(charges, days)
		cost.Add(cost, daily.Quo(daily, new(big.Rat).SetInt64(p.balance.Kopecks())))
	}
	return cost
}

type candidate struct {
	p    *position
	cost *big.Rat
}

func lastGraceExtraDate(until string) string {
	deadline, _ := time.Parse(time.DateOnly, until)
	late := deadline.AddDate(0, 0, 1)
	return time.Date(late.Year(), late.Month(), 0, 0, 0, 0, 0, time.UTC).Format(time.DateOnly)
}

func (p *position) gracePriority(end string) money.Money {
	if !p.grace.IsPositive() || p.graceExtraDate != end {
		return money.Money{}
	}
	needed := p.grace
	for _, row := range p.debt.Installments[p.next:] {
		if row.DueDate > p.debt.GraceUntil {
			break
		}
		needed = subtractFloor(needed, row.Amount)
	}
	return needed
}

func distribute(active []*position, budget money.Money, end string, result *ScenarioResult) error {
	if budget.IsZero() {
		return nil
	}
	var order []candidate
	for _, p := range active {
		if p.eligible() {
			order = append(order, candidate{p, p.dailyCost(end)})
		}
	}
	if result.Strategy != Snowball {
		slices.SortStableFunc(order, func(a, b candidate) int {
			return strings.Compare(a.p.debt.GraceUntil, b.p.debt.GraceUntil)
		})
		for _, c := range order {
			p := c.p
			needed := p.gracePriority(end)
			if needed.IsPositive() && needed.Compare(budget) <= 0 && needed.Compare(p.balance) <= 0 {
				result.assume("PRIORITIZE_GRACE_DEADLINE")
				amount, err := p.extra(needed, end, result)
				if err != nil {
					return err
				}
				budget, _ = budget.Sub(amount)
			}
		}
	}
	if result.Strategy == Personalized {
		result.assume("PRIORITIZE_CASH_FLOW")
	}
	sortByStrategy(order, result.Strategy, budget)
	for _, c := range order {
		amount, err := c.p.extra(budget, end, result)
		if err != nil {
			return err
		}
		budget, _ = budget.Sub(amount)
		if budget.IsZero() {
			break
		}
	}
	if budget.IsPositive() && slices.ContainsFunc(active, func(p *position) bool { return p.balance.IsPositive() }) {
		result.warn("EXTRA_RESTRICTED")
	}
	return nil
}

func sortByStrategy(order []candidate, strategy string, budget money.Money) {
	slices.SortFunc(order, func(a, b candidate) int {
		if strategy == Personalized {
			relief := func(p *position) int64 {
				if p.balance.IsPositive() && p.balance.Compare(budget) <= 0 {
					return p.regular.Kopecks()
				}
				return 0
			}
			if c := cmp.Compare(relief(b.p), relief(a.p)); c != 0 {
				return c
			}
		}
		if strategy != Snowball {
			if c := b.cost.Cmp(a.cost); c != 0 {
				return c
			}
		}
		if c := a.p.balance.Compare(b.p.balance); c != 0 {
			return c
		}
		return strings.Compare(a.p.debt.ID, b.p.debt.ID)
	})
}

func RedirectTarget(debts []DebtSnapshot, strategy, end string, amount money.Money) string {
	var order []candidate
	var urgent *position
	for _, d := range debts {
		p := &position{debt: d, balance: d.Balance}
		if !p.eligible() {
			continue
		}
		if d.Terms.MinimumPayment != nil {
			p.regular = *d.Terms.MinimumPayment
		}
		if d.GraceAmount != nil && d.GraceUntil != "" {
			p.grace = *d.GraceAmount
			p.graceExtraDate = lastGraceExtraDate(d.GraceUntil)
			need := p.gracePriority(end)
			if strategy != Snowball && need.IsPositive() && need.Compare(amount) <= 0 && need.Compare(p.balance) <= 0 && (urgent == nil || d.GraceUntil < urgent.debt.GraceUntil) {
				urgent = p
			}
		}
		order = append(order, candidate{p, p.dailyCost(end)})
	}
	if urgent != nil {
		return urgent.debt.ID
	}
	if len(order) == 0 {
		return ""
	}
	sortByStrategy(order, strategy, amount)
	return order[0].p.debt.ID
}
