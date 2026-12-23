package money

import (
	"errors"
	"math/big"
	"slices"
)

var ErrWeights = errors.New("weights must be nonnegative and have a positive sum")

func (m Money) Allocate(weights []int64) ([]Money, error) {
	var total big.Int
	for _, weight := range weights {
		if weight < 0 {
			return nil, ErrWeights
		}
		total.Add(&total, big.NewInt(weight))
	}
	if total.Sign() == 0 {
		return nil, ErrWeights
	}

	amount := big.NewInt(m.Abs().kopecks)
	left := amount.Int64()
	parts := make([]Money, len(weights))
	remainders := make([]big.Int, len(weights))
	order := make([]int, 0, len(weights))
	var product, quotient big.Int
	for i, weight := range weights {
		if weight == 0 {
			continue
		}
		product.Mul(amount, big.NewInt(weight))
		quotient.QuoRem(&product, &total, &remainders[i])
		parts[i].kopecks = quotient.Int64()
		left -= parts[i].kopecks
		if remainders[i].Sign() != 0 {
			order = append(order, i)
		}
	}
	if left > 0 {
		slices.SortStableFunc(order, func(i, j int) int { return remainders[j].Cmp(&remainders[i]) })
		for _, i := range order[:left] {
			parts[i].kopecks++
		}
	}
	if m.kopecks < 0 {
		for i := range parts {
			parts[i].kopecks = -parts[i].kopecks
		}
	}
	return parts, nil
}
