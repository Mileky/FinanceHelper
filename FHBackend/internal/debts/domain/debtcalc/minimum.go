package debtcalc

import "FinanceHelperBackend/internal/finance/domain/money"

type MonthlyMinimum struct {
	Required, Remaining money.Money
	Known               bool
}

func EstimateMinimum(minimum *money.Money, balance, paid money.Money) (MonthlyMinimum, error) {
	if balance.Kopecks() < 0 || paid.Kopecks() < 0 || minimum != nil && minimum.Kopecks() < 0 {
		return MonthlyMinimum{}, ErrInvalid
	}
	if minimum == nil {
		return MonthlyMinimum{Known: balance.IsZero() && paid.IsZero()}, nil
	}
	credited := *minimum
	if paid.Compare(credited) < 0 {
		credited = paid
	}
	left, err := minimum.Sub(credited)
	if err != nil {
		return MonthlyMinimum{}, err
	}
	if left.Compare(balance) > 0 {
		left = balance
	}
	required, err := credited.Add(left)
	if err != nil {
		return MonthlyMinimum{}, err
	}
	return MonthlyMinimum{Required: required, Remaining: left, Known: true}, nil
}
