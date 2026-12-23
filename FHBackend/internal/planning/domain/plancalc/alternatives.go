package plancalc

import "slices"

func goalChange(in Input, opts Options, base Result, targets []Goal, index int) (GoalAlternative, bool) {
	g := base.Goals[index]
	candidate := GoalAlternative{Action: "REPRIORITIZE", TargetAmount: g.TargetAmount, TargetDate: g.TargetDate, MonthlyContribution: g.MonthlyRequired}
	trial := opts
	order := opts.Order
	if order == nil {
		order = []string{reserve, debtExtra, goals, Discretionary}
	}
	first := 0
	if order[0] == reserve {
		first = 1
	}
	pos := slices.Index(order, goals)
	if first < pos {
		trial.Order = slices.Clone(order)
		copy(trial.Order[first+1:pos+1], order[first:pos])
		trial.Order[first] = goals
		candidate.Order = trial.Order
	}
	if index > 0 {
		trial.Goals = slices.Clone(opts.Goals)
		edits := make(map[string]int, len(opts.Goals))
		for i, edit := range opts.Goals {
			edits[edit.GoalID] = i
		}
		for _, other := range targets[:index+1] {
			priority := 1
			if other.ID != g.GoalID {
				priority = max(2, other.Priority)
			}
			if priority == other.Priority {
				continue
			}
			change := GoalOverride{GoalID: other.ID, Priority: &priority}
			candidate.Priorities = append(candidate.Priorities, change)
			if n, ok := edits[other.ID]; !ok {
				trial.Goals = append(trial.Goals, change)
			} else {
				trial.Goals[n].Priority = &priority
			}
		}
	}
	if (len(candidate.Order) > 0 || len(candidate.Priorities) > 0) && reachesGoal(in, trial, base, g.GoalID) {
		return candidate, true
	}
	trial.Overrides = slices.Clone(opts.Overrides)
	for i, o := range opts.Overrides {
		if o.Month > g.TargetDate[:7] {
			continue
		}
		for j, c := range o.Goals {
			if c.GoalID != g.GoalID || c.Amount.Compare(g.MonthlyRequired) >= 0 {
				continue
			}
			trial.Overrides[i].Goals = slices.Clone(o.Goals)
			trial.Overrides[i].Goals[j].Amount = g.MonthlyRequired
			candidate.Contributions = append(candidate.Contributions, ContributionChange{Month: o.Month, Before: c.Amount, After: g.MonthlyRequired})
			cost, _ := c.Amount.Sub(g.MonthlyRequired)
			if cost.Compare(candidate.MonthlyFreeChange) < 0 {
				candidate.MonthlyFreeChange = cost
			}
		}
	}
	if len(candidate.Contributions) == 0 {
		return GoalAlternative{}, false
	}
	candidate.Action = "ADJUST_CONTRIBUTION"
	if len(candidate.Order) > 0 || len(candidate.Priorities) > 0 {
		onlyAmount := opts
		onlyAmount.Overrides = trial.Overrides
		if reachesGoal(in, onlyAmount, base, g.GoalID) {
			candidate.Order, candidate.Priorities = nil, nil
			return candidate, true
		}
	}
	return candidate, reachesGoal(in, trial, base, g.GoalID)
}

func reachesGoal(in Input, opts Options, before Result, id string) bool {
	after, err := EvaluateAllocation(in, opts)
	if err != nil {
		return false
	}
	for i, m := range after.Months {
		old := before.Months[i]
		if m.Reserve.Compare(old.Reserve) < 0 || m.Deficit.Compare(old.Deficit) > 0 || m.TimingGap.Compare(old.TimingGap) > 0 {
			return false
		}
	}
	return slices.ContainsFunc(after.Goals, func(g GoalProjection) bool {
		return g.GoalID == id && g.Shortfall.IsZero() && g.ProjectedDate != "" && g.ProjectedDate <= g.TargetDate
	})
}
