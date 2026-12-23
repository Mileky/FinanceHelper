package plans

import (
	"slices"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

const inform = "INFORM"

func (u session) classify(r *Recommendation, v Version) *money.Money {
	if r.Action == inform {
		switch r.Reason {
		case "DISCRETIONARY_CAPACITY":
			r.Action = "REDUCE_OPTIONAL"
		case "CASH_AFTER_OBLIGATIONS":
			r.Action = "INCREASE_EXTRA"
		case "GOAL_SHORTFALL":
			r.Action = "PRIORITIZE_GOAL"
		case "CATEGORY_LIMIT_AT_RISK":
			r.Action = "CAP_CATEGORY"
		}
	}
	switch r.Action {
	case "CAP_CATEGORY":
		if u.protectedCategories[r.Subject] || r.Baseline.Compare(r.Target) <= 0 {
			r.Action = inform
			return nil
		}
	case "PRIORITIZE_GOAL", "REDUCE_OPTIONAL", "INCREASE_EXTRA":
	default:
		r.Action = inform
		return nil
	}
	in, err := r.proposal(v)
	if err != nil {
		r.Action = inform
		return nil
	}
	after, err := plancalc.EvaluateAllocation(v.Snapshot.Input, in.Options)
	if err != nil || !r.improves(v, after) {
		r.Action = inform
		return nil
	}
	if r.Action == "INCREASE_EXTRA" {
		for _, month := range after.Months {
			if month.Month == r.Month {
				return new(month.Closing)
			}
		}
	}
	return nil
}

func (r Recommendation) improves(base Version, result plancalc.Result) bool {
	if r.Metric == "GOAL_SAVED" {
		return r.improvesGoal(base.Result.Goals, result.Goals)
	}
	i := slices.IndexFunc(base.Result.Months, func(m plancalc.MonthPlan) bool { return m.Month == r.Month })
	if i < 0 || i >= len(result.Months) || i >= len(base.Snapshot.Input.Months) || result.Months[i].Month != r.Month {
		return false
	}
	src, old, updated := base.Snapshot.Input.Months[i], base.Result.Months[i], result.Months[i]
	before, err := planned(src, old)
	if err != nil {
		return false
	}
	after, err := planned(src, updated)
	if err != nil {
		return false
	}
	switch r.Metric {
	case "CONSUMPTION":
		return r.Action == "REDUCE_OPTIONAL" && before.PlannedConsumption == r.Baseline &&
			after.PlannedConsumption == r.Target && r.Target.Compare(r.Baseline) < 0
	case "DEBT_PAYMENTS":
		return r.Action == "INCREASE_EXTRA" && before.PlannedDebt == r.Baseline &&
			after.PlannedDebt == r.Target && r.Target.Compare(r.Baseline) > 0
	case "CATEGORY_SPENDING":
		return r.improvesCategory(src, old, updated, floorSub(before.PlannedConsumption, after.PlannedConsumption))
	}
	return false
}

func (r Recommendation) improvesGoal(old, updated []plancalc.GoalProjection) bool {
	match := func(g plancalc.GoalProjection) bool { return g.GoalID == r.Subject }
	i, j := slices.IndexFunc(old, match), slices.IndexFunc(updated, match)
	if i < 0 || j < 0 {
		return false
	}
	before, after := old[i], updated[j]
	return r.Action == "PRIORITIZE_GOAL" && before.TargetDate == after.TargetDate &&
		before.TargetAmount == r.Target && after.TargetAmount == r.Target && after.Shortfall.Compare(before.Shortfall) < 0
}

func (r Recommendation) improvesCategory(src plancalc.MonthInput, old, updated plancalc.MonthPlan, saved money.Money) bool {
	cut := floorSub(r.Baseline, r.Target)
	if r.Action != "CAP_CATEGORY" || !cut.IsPositive() || src.ForecastSource != "HISTORY_3M" || saved != cut {
		return false
	}
	for _, c := range src.Categories {
		if c.Subject() == r.Subject && c.Limit == r.Target {
			return categoryExcess(old, c) == cut && categoryExcess(updated, c).IsZero()
		}
	}
	return false
}
