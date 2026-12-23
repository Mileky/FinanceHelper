package funds

import (
	"math/big"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

const (
	Manual     = "MANUAL"
	Historical = "LAST_THREE_MONTHS"
)

func coverage(amount, monthly money.Money) *string {
	if !monthly.IsPositive() {
		return nil
	}
	months := big.NewRat(amount.Kopecks(), monthly.Kopecks()).FloatString(2)
	return &months
}

func (r *Reserve) progress(monthly, free money.Money) error {
	r.Basis = Manual
	if r.EssentialMonthly.IsZero() {
		r.Basis = Historical
		r.EssentialMonthly = monthly
	}
	r.FreeCoverageMonths = coverage(free, r.EssentialMonthly)
	if !r.Enabled {
		return nil
	}
	r.CoverageMonths = coverage(r.Allocated, r.EssentialMonthly)
	if r.CustomTargetAmount != nil {
		r.TargetAmount = *r.CustomTargetAmount
	} else {
		var err error
		r.TargetAmount, err = money.FromKopecks(r.EssentialMonthly.Kopecks() * int64(r.MonthsTarget))
		if err != nil {
			return err
		}
	}
	if r.TargetAmount.Compare(r.Allocated) > 0 {
		var err error
		r.Missing, err = r.TargetAmount.Sub(r.Allocated)
		if err != nil {
			return err
		}
	}
	return nil
}

func Project(goals []Goal, reserve Reserve, monthly, positiveBalances money.Money, asOf string) (State, error) {
	result := State{Goals: goals, Reserve: reserve, Reserved: make(map[string]money.Money)}
	free := positiveBalances
	add := func(rows []Allocation) (money.Money, error) {
		var total money.Money
		for _, a := range rows {
			var err error
			total, err = total.Add(a.Amount)
			if err != nil {
				return money.Money{}, err
			}
			result.Reserved[a.AccountID], err = result.Reserved[a.AccountID].Add(a.Amount)
			if err != nil {
				return money.Money{}, err
			}
			free, err = free.Sub(a.Amount)
			if err != nil {
				return money.Money{}, err
			}
		}
		return total, nil
	}
	for i := range goals {
		g := &goals[i]
		var err error
		g.Allocated, err = add(g.Allocations)
		if err != nil {
			return State{}, err
		}
		m, err := plancalc.Metrics(plancalc.Goal{TargetDate: g.TargetDate, TargetAmount: g.TargetAmount, Allocated: g.Allocated}, asOf)
		if err != nil {
			return State{}, err
		}
		g.ProgressPercent = m.ProgressPercent
		g.Missing = m.Missing
		if g.Status == Active {
			g.MonthlyRequired = m.MonthlyRequired
			g.Overdue = m.Overdue
		}
	}
	var err error
	result.Reserve.Allocated, err = add(reserve.Allocations)
	if err != nil {
		return State{}, err
	}
	if err := result.Reserve.progress(monthly, free); err != nil {
		return State{}, err
	}
	return result, nil
}
