package debts

import (
	"slices"
	"strings"

	"FinanceHelperBackend/internal/debts/domain/debtcalc"
	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
)

func (d Debt) estimate(v Version, base money.Money) (debtcalc.Plan, error) {
	asOf := v.EffectiveFrom
	for _, f := range d.Facts {
		asOf = max(asOf, f.BusinessDate)
	}
	if asOf > v.EffectiveFrom {
		first := v.Terms.FirstDueDate
		if len(v.Terms.DueDates) > 0 {
			first = v.Terms.DueDates[0]
		}
		if first <= asOf {
			return debtcalc.Plan{}, daily.ErrConflict
		}
		d.Versions = append(slices.Clip(d.Versions), v)
	}
	carry, err := d.openInterest(asOf, base, v.Items)
	if err != nil {
		return debtcalc.Plan{}, err
	}
	return carry.GenerateSchedule(v.Terms, asOf, base)
}

func (d Debt) openInterest(until string, balance money.Money, retained []Item) (debtcalc.Accrual, error) {
	start := d.OpeningDate
	covered := make(map[string]bool)
	for _, row := range retained {
		if row.DueDate <= until {
			start = max(start, row.DueDate)
			covered[row.ID] = true
		}
	}

	period := interestPeriod{until: until, balance: balance, versions: d.Versions}
	facts := slices.Clone(d.Facts)
	slices.SortStableFunc(facts, func(a, b Fact) int { return strings.Compare(a.BusinessDate, b.BusinessDate) })
	for _, f := range slices.Backward(facts) {
		if f.BusinessDate < start {
			break
		}
		if f.BusinessDate > period.until {
			return debtcalc.Accrual{}, daily.ErrConflict
		}
		if err := period.accrueFrom(f.BusinessDate); err != nil {
			return debtcalc.Accrual{}, err
		}
		if err := period.undoFact(f, covered[f.InstallmentID]); err != nil {
			return debtcalc.Accrual{}, err
		}
	}
	if err := period.accrueFrom(start); err != nil {
		return debtcalc.Accrual{}, err
	}
	return period.carry, nil
}

type interestPeriod struct {
	until    string
	balance  money.Money
	versions []Version
	carry    debtcalc.Accrual
}

func (p *interestPeriod) accrueFrom(from string) error {
	for p.until > from {
		for len(p.versions) > 0 && p.versions[len(p.versions)-1].EffectiveFrom >= p.until {
			p.versions = p.versions[:len(p.versions)-1]
		}
		if len(p.versions) == 0 {
			return daily.ErrConflict
		}
		v := p.versions[len(p.versions)-1]
		boundary := max(from, v.EffectiveFrom)
		if err := p.carry.Accrue(v.Terms, p.balance, boundary, p.until); err != nil {
			return err
		}
		p.until = boundary
	}
	return nil
}

func (p *interestPeriod) undoFact(f Fact, covered bool) error {
	var err error
	switch f.Kind {
	case payment:
		if !covered {
			if err := addTo(&p.carry.Paid, f.Split.Interest); err != nil {
				return err
			}
		}
		p.balance, err = p.balance.Add(f.Split.Principal)
	case reconciliation, purchase:
		p.balance, err = p.balance.Sub(f.Amount)
	case refund:
		if f.AccountID == "" {
			p.balance, err = p.balance.Add(f.Amount)
		}
	}
	return err
}
