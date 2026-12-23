package plans

import (
	"context"
	"reflect"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

func planned(src plancalc.MonthInput, m plancalc.MonthPlan) (Execution, error) {
	row := Execution{
		Month: m.Month, PlannedGoals: m.GoalTotal, PlannedReserve: m.Reserve,
		PlannedIncome: src.ActualIncome, PlannedConsumption: src.ActualExpenses, PlannedDebt: src.ActualDebt,
		Reasons: []string{},
	}
	for _, part := range []struct {
		dst   *money.Money
		value money.Money
	}{
		{&row.PlannedIncome, m.Income}, {&row.PlannedConsumption, m.Essential},
		{&row.PlannedConsumption, m.Discretionary}, {&row.PlannedConsumption, m.Charges},
		{&row.PlannedDebt, m.DebtMinimum}, {&row.PlannedDebt, m.DebtExtra},
	} {
		if err := add(part.dst, part.value); err != nil {
			return Execution{}, err
		}
	}
	return row, nil
}

func (s *Service) Compare(ctx context.Context, p identity.Principal, left, right string) (Comparison, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (Comparison, error) {
		a, err := u.load(ctx, left, "left")
		if err != nil {
			return Comparison{}, err
		}
		b, err := u.load(ctx, right, "right")
		if err != nil {
			return Comparison{}, err
		}
		c := Comparison{
			Left: a, Right: b, Changes: []Difference{}, DebtPayoffs: comparePayoffs(a, b),
			SameBasis: a.CalculatorVersion == b.CalculatorVersion && reflect.DeepEqual(a.Snapshot, b.Snapshot),
		}
		for i, x := range a.Result.Months {
			for j, y := range b.Result.Months {
				if x.Month != y.Month {
					continue
				}
				first, err := planned(a.Snapshot.Input.Months[i], x)
				if err != nil {
					return Comparison{}, err
				}
				second, err := planned(b.Snapshot.Input.Months[j], y)
				if err != nil {
					return Comparison{}, err
				}
				change := Difference{Month: x.Month}
				for _, d := range []struct {
					dst           *money.Money
					before, after money.Money
				}{
					{&change.Income, first.PlannedIncome, second.PlannedIncome},
					{&change.Consumption, first.PlannedConsumption, second.PlannedConsumption},
					{&change.DebtPayments, first.PlannedDebt, second.PlannedDebt},
					{&change.Goals, x.GoalTotal, y.GoalTotal}, {&change.Reserve, x.Reserve, y.Reserve},
					{&change.Closing, x.Closing, y.Closing}, {&change.Deficit, x.Deficit, y.Deficit},
				} {
					*d.dst, err = d.after.Sub(d.before)
					if err != nil {
						return Comparison{}, err
					}
				}
				c.Changes = append(c.Changes, change)
			}
		}
		return c, nil
	})
}

func (s *Service) Progress(ctx context.Context, p identity.Principal, id string) (Progress, error) {
	return within(ctx, s, p, func(ctx context.Context, u session) (Progress, error) {
		v, err := u.load(ctx, id, "id")
		if err != nil {
			return Progress{}, err
		}
		if v.Status != Approved && v.Status != Superseded {
			return Progress{}, daily.ErrConflict
		}
		flows, err := u.ports.Store.CashFlows(ctx, u.Owner, v.Snapshot.Input.AsOf[:7]+"-01", u.Today)
		if err != nil {
			return Progress{}, err
		}
		saved, err := u.ports.Store.SavingFlows(ctx, u.Owner, u.BusinessTimezone(), v.CreatedAt)
		if err != nil {
			return Progress{}, err
		}
		out := Progress{PlanID: v.ID, AsOf: u.Today, Months: []Execution{}}
		for i, m := range v.Result.Months {
			row, err := planned(v.Snapshot.Input.Months[i], m)
			if err != nil {
				return Progress{}, err
			}
			actual, err := aggregate(flows, func(month string) bool { return month == m.Month })
			if err != nil {
				return Progress{}, err
			}
			row.Income, row.Consumption, row.DebtPayments = actual.income, actual.expenses, actual.debt
			for _, f := range saved {
				if f.Month != m.Month {
					continue
				}
				dst := &row.Reserve
				if f.GoalID != "" {
					dst = &row.Goals
				}
				if err := add(dst, f.Amount); err != nil {
					return Progress{}, err
				}
			}
			row.explain(u.Today[:7])
			out.Months = append(out.Months, row)
		}
		return out, nil
	})
}

func (m *Execution) explain(now string) {
	m.PeriodStatus = "CLOSED"
	if m.Month > now {
		m.PeriodStatus = "NOT_STARTED"
		m.Reasons = append(m.Reasons, m.PeriodStatus)
		return
	}
	spendingBelow := "SPENDING_SAVED"
	if m.Month == now {
		m.PeriodStatus = "IN_PROGRESS"
		m.Reasons = append(m.Reasons, m.PeriodStatus)
		spendingBelow = "SPENDING_BELOW_PLAN"
	}
	compare := func(actual, planned money.Money, below, above string) {
		switch actual.Compare(planned) {
		case -1:
			m.Reasons = append(m.Reasons, below)
		case 1:
			m.Reasons = append(m.Reasons, above)
		}
	}
	compare(m.Income, m.PlannedIncome, "INCOME_BELOW_PLAN", "INCOME_ABOVE_PLAN")
	compare(m.Consumption, m.PlannedConsumption, spendingBelow, "SPENDING_ABOVE_PLAN")
	compare(m.DebtPayments, m.PlannedDebt, "DEBT_BELOW_PLAN", "DEBT_ABOVE_PLAN")
	compare(m.Reserve, m.PlannedReserve, "RESERVE_BELOW_PLAN", "RESERVE_ABOVE_PLAN")
	compare(m.Goals, m.PlannedGoals, "GOALS_BELOW_PLAN", "GOALS_ABOVE_PLAN")
}
