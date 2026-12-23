package plans

import (
	"cmp"
	"math/big"
	"slices"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/intelligence/forecast"
)

func monthlyInterval(p forecast.Estimate, actual, due, future, charges money.Money) (*ExpenseInterval, error) {
	if p.Prediction.Compare(*p.Interval.Lower) < 0 || p.Prediction.Compare(*p.Interval.Upper) > 0 {
		return nil, forecast.ErrResponse
	}
	base := actual.Kopecks() + due.Kopecks() + charges.Kopecks()
	lo, err := money.FromKopecks(base + max(future.Kopecks(), p.Interval.Lower.Kopecks()))
	if err != nil {
		return nil, err
	}
	hi, err := money.FromKopecks(base + max(future.Kopecks(), p.Interval.Upper.Kopecks()))
	if err != nil || lo == hi {
		return nil, err
	}
	return &ExpenseInterval{Lower: lo, Upper: hi}, nil
}

func distributeExtra(extra money.Money, sample samples, actual, scheduled map[series]int64) {
	if extra.IsZero() {
		return
	}
	type share struct {
		key             series
		history, weight int64
	}
	var shares []share
	var total big.Int
	for key, v := range sample.expenses {
		history := v[0] + v[1] + v[2]
		if history <= 0 {
			continue
		}
		weight := max(0, (history+1)/3-max(0, actual[key])-scheduled[key])
		total.Add(&total, big.NewInt(weight))
		shares = append(shares, share{key, history, weight})
	}
	if len(shares) == 0 {
		scheduled[series{code: "OTHER_OPTIONAL"}] += extra.Kopecks()
		return
	}
	if total.Sign() == 0 {
		for i, s := range shares {
			shares[i].weight = s.history
			total.Add(&total, big.NewInt(s.history))
		}
	}
	slices.SortFunc(shares, func(a, b share) int {
		if a.key.code == b.key.code && a.key.mandatory != b.key.mandatory {
			if a.key.mandatory {
				return -1
			}
			return 1
		}
		return cmp.Compare(a.key.code, b.key.code)
	})
	var cumulative, amount big.Int
	var allocated int64
	for _, s := range shares {
		cumulative.Add(&cumulative, big.NewInt(s.weight))
		amount.Mul(&cumulative, big.NewInt(extra.Kopecks()))
		until := amount.Quo(&amount, &total).Int64()
		scheduled[s.key] += until - allocated
		allocated = until
	}
}
