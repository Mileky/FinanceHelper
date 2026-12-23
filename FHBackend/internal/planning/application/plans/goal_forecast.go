package plans

import (
	"context"
	"slices"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

func GoalBasis(ctx context.Context, ports Ports, owner, today string) (*Snapshot, error) {
	ports.Forecasts = nil
	u := session{Session: daily.Session{Owner: owner, Today: today},
		ports: ports, cache: make(map[basis]*Snapshot)}
	return u.capture(ctx, basis{Horizon: 12})
}

func GoalParameters(live plancalc.Input, approved Version) PlanInput {
	base := approved.Parameters.Options
	out := PlanInput{ParentID: approved.ID, Options: plancalc.Options{
		Horizon: len(live.Months), Order: slices.Clone(base.Order), MinFree: base.MinFree,
	}}
	current, previous := make(map[string]plancalc.Goal), make(map[string]plancalc.Goal)
	for _, g := range live.Goals {
		current[g.ID] = g
	}
	for _, g := range approved.Snapshot.Input.Goals {
		previous[g.ID] = g
	}
	for _, edit := range base.Goals {
		now, active := current[edit.GoalID]
		old, known := previous[edit.GoalID]
		if !active || !known {
			continue
		}
		if old.TargetAmount != now.TargetAmount {
			edit.TargetAmount = nil
		}
		if old.TargetDate != now.TargetDate {
			edit.TargetDate = nil
		}
		if old.Priority != now.Priority {
			edit.Priority = nil
		}
		if edit.TargetAmount != nil || edit.TargetDate != nil || edit.Priority != nil {
			out.Options.Goals = append(out.Options.Goals, edit)
		}
	}
	for _, month := range live.Months {
		var edit plancalc.Override
		for _, o := range base.Overrides {
			if o.Month == month.Month {
				edit = o
				break
			}
		}
		for _, old := range approved.Snapshot.Input.Months {
			if old.Month != month.Month {
				continue
			}
			if edit.Income != nil && month.ActualIncome.Compare(old.ActualIncome) > 0 {
				received := floorSub(month.ActualIncome, old.ActualIncome)
				left := floorSub(*edit.Income, received)
				edit.Income = &left
			}
			if edit.DebtExtra == nil && old.DebtExtra.IsPositive() {
				edit.Month = month.Month
				edit.DebtExtra = &old.DebtExtra
			}
		}
		if edit.Month == "" {
			continue
		}
		if !live.Reserve.Enabled {
			edit.Reserve = nil
		}
		edit.Goals = slices.DeleteFunc(slices.Clone(edit.Goals), func(c plancalc.GoalContribution) bool {
			_, ok := current[c.GoalID]
			return !ok
		})
		edit.CategoryCaps = slices.DeleteFunc(slices.Clone(edit.CategoryCaps), func(c plancalc.CategoryCap) bool {
			return !slices.ContainsFunc(month.Categories, func(limit plancalc.CategoryLimit) bool { return limit.Subject() == c.Subject })
		})
		out.Options.Overrides = append(out.Options.Overrides, edit)
	}
	return out
}
