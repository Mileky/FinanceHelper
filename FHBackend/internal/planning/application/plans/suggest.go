package plans

import (
	"context"
	"crypto/sha256"
	"encoding/json"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

func (u session) suggest(ctx context.Context, v Version) error {
	rows, err := suggestions(v)
	if err != nil {
		return err
	}
	if len(v.Snapshot.Debts) > 0 {
		change, err := u.burdenChange(ctx)
		if err != nil {
			return err
		}
		if change != nil {
			rows = append(rows, Recommendation{
				Kind: "DEBT", Month: change.Current.Month, Reason: "DEBT_BURDEN_CHANGED", Action: inform,
				Metric: "DEBT_PAYMENTS", Baseline: change.Previous.Due, Target: change.Current.Due,
				DebtBurdenChange: change,
			})
		}
	}
	if u.approved > 0 {
		active, err := u.ports.Store.LatestPlan(ctx, u.Owner)
		if err != nil {
			return err
		}
		m := v.Snapshot.Input.Months[0]
		for i, month := range active.Result.Months {
			if m.Month != month.Month {
				continue
			}
			prior, err := planned(active.Snapshot.Input.Months[i], month)
			if err != nil {
				return err
			}
			if m.ActualExpenses.Compare(prior.PlannedConsumption) > 0 {
				rows = append(rows, Recommendation{
					Kind: "BUDGET", Month: m.Month, Reason: "SPENDING_ABOVE_PLAN", Action: "CAP_OPTIONAL",
					Metric: "CONSUMPTION", Baseline: m.ActualExpenses, Target: prior.PlannedConsumption, BasisPlanID: active.ID,
				})
			}
		}
	}
	for _, r := range rows {
		data, err := json.Marshal(r.condition())
		if err != nil {
			return err
		}
		u.classify(&r, v)
		r.PlanID, r.CreatedAt, r.Status, r.Revision = v.ID, v.CreatedAt, "OPEN", 1
		if err := u.ports.Store.AddAdvice(ctx, u.Owner, r, sha256.Sum256(data)); err != nil {
			return err
		}
	}
	return nil
}

func suggestions(v Version) ([]Recommendation, error) {
	rows := []Recommendation{}
	var additional money.Money
	for i, m := range v.Result.Months {
		input := v.Snapshot.Input.Months[i]
		full, err := planned(input, m)
		if err != nil {
			return nil, err
		}
		spending, err := spendingSuggestions(input, m, full)
		if err != nil {
			return nil, err
		}
		rows = append(rows, spending...)
		categories, err := categorySuggestions(input, m, v.Parameters.Options.Overrides)
		if err != nil {
			return nil, err
		}
		rows = append(rows, categories...)
		if m.Reserve.IsPositive() {
			rows = append(rows, Recommendation{
				Kind: "RESERVE", Month: m.Month, Reason: "RESERVE_BELOW_TARGET", Action: "SAVE_RESERVE",
				Metric: "RESERVE_SAVED", Target: m.Reserve,
			})
		}
		if len(m.DebtPayments) == 0 {
			if err := add(&additional, m.DebtExtra); err != nil {
				return nil, err
			}
		}
		debt, err := extraPaymentSuggestion(input, m, full.PlannedDebt, additional)
		if err != nil {
			return nil, err
		}
		if debt != nil {
			rows = append(rows, *debt)
		}
	}
	for _, g := range v.Result.Goals {
		if !g.Shortfall.IsPositive() {
			continue
		}
		rows = append(rows, Recommendation{
			Kind: "GOAL", Subject: g.GoalID, Month: max(v.Snapshot.Input.AsOf[:7], g.TargetDate[:7]),
			Reason: "GOAL_SHORTFALL", Action: "PRIORITIZE_GOAL", Metric: "GOAL_SAVED",
			Baseline: g.Allocated, Target: g.TargetAmount,
		})
	}
	return rows, nil
}

func spendingSuggestions(input plancalc.MonthInput, m plancalc.MonthPlan, full Execution) ([]Recommendation, error) {
	var rows []Recommendation
	spend := full.PlannedConsumption
	if m.Discretionary.IsPositive() {
		cut, _ := money.FromKopecks((m.Discretionary.Kopecks() + 2) / 5)
		if cut.IsPositive() {
			target, err := spend.Sub(cut)
			if err != nil {
				return nil, err
			}
			rows = append(rows, Recommendation{
				Kind: "SPENDING", Month: m.Month, Reason: "DISCRETIONARY_CAPACITY",
				Action: "REDUCE_OPTIONAL", Metric: "CONSUMPTION", Baseline: spend, Target: target,
			})
		}
	}
	if m.DebtMinimum.IsPositive() && (m.Deficit.IsPositive() || m.TimingGap.IsPositive()) {
		rows = append(rows, Recommendation{
			Kind: "LIQUIDITY", Month: m.Month, Reason: "MANDATORY_PAYMENTS_AT_RISK", Action: "PROTECT_MINIMUM",
			Metric: "DEBT_PAYMENTS", Baseline: input.ActualDebt, Target: full.PlannedDebt,
		})
	}
	if input.Budget != nil && (m.BudgetExcess.IsPositive() || near(spend, *input.Budget)) {
		rows = append(rows, Recommendation{
			Kind: "BUDGET", Month: m.Month, Reason: "TOTAL_LIMIT_AT_RISK", Action: "CAP_OPTIONAL",
			Metric: "CONSUMPTION", Baseline: spend, Target: *input.Budget,
		})
	}
	return rows, nil
}

func categorySuggestions(input plancalc.MonthInput, m plancalc.MonthPlan, overrides []plancalc.Override) ([]Recommendation, error) {
	var caps []plancalc.CategoryCap
	for _, o := range overrides {
		if o.Month == m.Month {
			caps = o.CategoryCaps
			break
		}
	}
	amounts, err := input.CategorySpending(caps)
	if err != nil {
		return nil, err
	}
	var rows []Recommendation
	for _, c := range input.Categories {
		excess := categoryExcess(m, c)
		if !near(c.Actual, c.Limit) && !excess.IsPositive() {
			continue
		}
		projected := amounts[c.Subject()]
		if excess.IsPositive() {
			projected, err = c.Limit.Add(excess)
		}
		if err != nil {
			return nil, err
		}
		rows = append(rows, Recommendation{
			Kind: "CATEGORY", Subject: c.Subject(), Month: m.Month, Reason: "CATEGORY_LIMIT_AT_RISK",
			Action: "CAP_CATEGORY", Metric: "CATEGORY_SPENDING", Baseline: projected, Target: c.Limit,
		})
	}
	return rows, nil
}

func extraPaymentSuggestion(input plancalc.MonthInput, m plancalc.MonthPlan, plannedDebt, additional money.Money) (*Recommendation, error) {
	if m.Closing.Compare(m.Protected) <= 0 {
		return nil, nil
	}
	room := floorSub(m.Closing, m.Protected)
	available := floorSub(input.DebtCapacity, additional)
	if len(m.DebtPayments) > 0 {
		available = money.Money{}
		for _, p := range m.DebtPayments {
			if err := add(&available, p.Capacity); err != nil {
				return nil, err
			}
		}
	}
	if available.IsZero() {
		return nil, nil
	}
	if room.Compare(available) > 0 {
		room = available
	}
	target, err := plannedDebt.Add(room)
	if err != nil {
		return nil, err
	}
	return &Recommendation{
		Kind: "DEBT", Month: m.Month, Reason: "CASH_AFTER_OBLIGATIONS", Action: "INCREASE_EXTRA",
		Metric: "DEBT_PAYMENTS", Baseline: plannedDebt, Target: target,
	}, nil
}

func near(amount, limit money.Money) bool {
	return amount.IsPositive() && amount.Kopecks()*5 >= limit.Kopecks()*4
}

func categoryExcess(m plancalc.MonthPlan, c plancalc.CategoryLimit) money.Money {
	for _, e := range m.CategoryExcess {
		if e.SystemCode == c.SystemCode && e.UserCategoryID == c.UserCategoryID {
			return e.Excess
		}
	}
	return money.Money{}
}
