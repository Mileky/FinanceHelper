package plans

import (
	"context"
	"time"

	debts "FinanceHelperBackend/internal/debts/application"
)

type BurdenPeriod struct {
	Month string `json:"month"`
	debts.MonthlyObligations
}

type DebtBurdenChange struct {
	Previous   BurdenPeriod `json:"previous"`
	Current    BurdenPeriod `json:"current"`
	Comparable bool         `json:"comparable"`
	Cause      string       `json:"cause"`
}

func (u session) burdenChange(ctx context.Context) (*DebtBurdenChange, error) {
	if u.ports.Obligations == nil {
		return nil, nil
	}
	today, err := time.Parse(time.DateOnly, u.Today)
	if err != nil {
		return nil, err
	}
	month := time.Date(today.Year(), today.Month(), 1, 0, 0, 0, 0, time.UTC)
	previous := month.AddDate(0, -1, 0)
	old, err := u.ports.Obligations(ctx, u.Owner, previous, today)
	if err != nil {
		return nil, err
	}
	if old.BurdenPercent == nil {
		return nil, nil
	}
	now, err := u.ports.Obligations(ctx, u.Owner, month, today)
	if err != nil {
		return nil, err
	}
	return compareBurden(BurdenPeriod{previous.Format(monthFormat), old}, BurdenPeriod{month.Format(monthFormat), now}), nil
}

func compareBurden(old, now BurdenPeriod) *DebtBurdenChange {
	if old.BurdenPercent == nil || now.BurdenPercent == nil || *old.BurdenPercent == *now.BurdenPercent {
		return nil
	}
	change := &DebtBurdenChange{Previous: old, Current: now, Comparable: old.IncomeSource == now.IncomeSource}
	switch {
	case !change.Comparable:
		change.Cause = "INCOME_SOURCE_CHANGED"
	case old.Due != now.Due && old.Income != now.Income:
		change.Cause = "INCOME_AND_OBLIGATIONS_CHANGED"
	case old.Due != now.Due:
		change.Cause = "OBLIGATIONS_CHANGED"
	default:
		change.Cause = "INCOME_CHANGED"
	}
	return change
}
