package plancalc

import (
	"math/big"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

func Metrics(g Goal, asOf string) (GoalMetrics, error) {
	from, err := time.Parse(time.DateOnly, asOf)
	if err != nil || from.Year() < 1 || from.IsZero() {
		return GoalMetrics{}, ErrInvalid
	}
	to, err := time.Parse(time.DateOnly, g.TargetDate)
	if err != nil || to.Year() < 1 || to.IsZero() || !g.TargetAmount.IsPositive() || g.Allocated.Kopecks() < 0 {
		return GoalMetrics{}, ErrInvalid
	}
	missing := positive(g.TargetAmount.Kopecks() - g.Allocated.Kopecks())
	months := 0
	if !to.Before(from) {
		months = 12*(to.Year()-from.Year()) + int(to.Month()) - int(from.Month()) + 1
	}
	ratio := big.NewRat(g.Allocated.Kopecks(), g.TargetAmount.Kopecks())
	ratio.Mul(ratio, big.NewRat(100, 1))
	return GoalMetrics{
		Missing: missing, MonthlyRequired: pace(missing, max(1, months)),
		Months: months, Overdue: months == 0 && missing.IsPositive(), ProgressPercent: ratio.FloatString(2),
	}, nil
}

func pace(missing money.Money, months int) money.Money {
	v, _ := money.FromKopecks((missing.Kopecks() + int64(months) - 1) / int64(months))
	return v
}

func positive(n int64) money.Money {
	v, _ := money.FromKopecks(max(0, n))
	return v
}
