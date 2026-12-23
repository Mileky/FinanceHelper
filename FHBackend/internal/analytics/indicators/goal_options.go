package indicators

import (
	"slices"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

type ForecastOption struct {
	Action           string             `json:"action"`
	Proposal         plans.PlanInput    `json:"proposal"`
	AdditionalIncome money.Money        `json:"additional_monthly_income"`
	ProjectedDate    string             `json:"projected_date"`
	MonthlyRequired  money.Money        `json:"monthly_required"`
	OtherGoals       []OtherGoalImpact  `json:"other_goals"`
	Commitments      []CommitmentImpact `json:"commitments"`
}

type OtherGoalImpact struct {
	GoalID          string      `json:"goal_id"`
	BeforeDate      string      `json:"before_date,omitempty"`
	AfterDate       string      `json:"after_date,omitempty"`
	BeforeShortfall money.Money `json:"before_shortfall"`
	AfterShortfall  money.Money `json:"after_shortfall"`
}

type CommitmentImpact struct {
	Month          string      `json:"month"`
	MinimumChange  money.Money `json:"minimum_change"`
	ExtraChange    money.Money `json:"extra_change"`
	ReserveChange  money.Money `json:"reserve_change"`
	ExpensesChange money.Money `json:"discretionary_change"`
	Deficit        money.Money `json:"deficit"`
	TimingGap      money.Money `json:"timing_gap"`
}

func alternatives(in plancalc.Input, base plans.PlanInput, result plancalc.Result, g plancalc.GoalProjection) []ForecastOption {
	out := []ForecastOption{}
	for _, a := range g.Alternatives {
		opt := ForecastOption{Action: a.Action, Proposal: base, OtherGoals: []OtherGoalImpact{}, Commitments: []CommitmentImpact{}}
		o := &opt.Proposal.Options
		o.Goals = slices.Clone(o.Goals)
		o.Overrides = slices.Clone(o.Overrides)
		switch a.Action {
		case "EXTEND_DEADLINE":
			editGoal(o, g.GoalID).TargetDate = &a.TargetDate
		case "REDUCE_TARGET":
			editGoal(o, g.GoalID).TargetAmount = &a.TargetAmount
		case "REPRIORITIZE", "ADJUST_CONTRIBUTION":
			if len(a.Order) > 0 {
				o.Order = a.Order
			}
			for _, p := range a.Priorities {
				editGoal(o, p.GoalID).Priority = p.Priority
			}
			for _, edit := range a.Contributions {
				setAmount(editMonth(o, edit.Month), g.GoalID, edit.After)
			}
		case "INCREASE_SAVINGS":
			opt.AdditionalIncome = a.MonthlyFreeChange.Abs()
			if !addIncome(o, result, g, opt.AdditionalIncome) {
				continue
			}
		default:
			continue
		}
		candidate, err := plancalc.EvaluateAllocation(in, *o)
		if err != nil || !opt.compare(result, candidate, g.GoalID) {
			continue
		}
		out = append(out, opt)
	}
	return out
}

func editGoal(o *plancalc.Options, id string) *plancalc.GoalOverride {
	for i, g := range o.Goals {
		if g.GoalID == id {
			return &o.Goals[i]
		}
	}
	o.Goals = append(o.Goals, plancalc.GoalOverride{GoalID: id})
	return &o.Goals[len(o.Goals)-1]
}

func editMonth(o *plancalc.Options, month string) *plancalc.Override {
	for i, m := range o.Overrides {
		if m.Month == month {
			return &o.Overrides[i]
		}
	}
	o.Overrides = append(o.Overrides, plancalc.Override{Month: month})
	return &o.Overrides[len(o.Overrides)-1]
}

func setAmount(o *plancalc.Override, id string, n money.Money) {
	o.Goals = slices.Clone(o.Goals)
	for i, g := range o.Goals {
		if g.GoalID == id {
			o.Goals[i].Amount = n
			return
		}
	}
	o.Goals = append(o.Goals, plancalc.GoalContribution{GoalID: id, Amount: n})
}

func addIncome(o *plancalc.Options, base plancalc.Result, g plancalc.GoalProjection, extra money.Money) bool {
	for _, m := range base.Months {
		if m.Month > g.TargetDate[:7] {
			break
		}
		income, err := m.Income.Add(extra)
		if err != nil {
			return false
		}
		edit := editMonth(o, m.Month)
		edit.Income = &income
		setAmount(edit, g.GoalID, g.MonthlyRequired)
	}
	return true
}

func (a *ForecastOption) compare(before, after plancalc.Result, id string) bool {
	previous := make(map[string]plancalc.GoalProjection, len(before.Goals))
	for _, g := range before.Goals {
		previous[g.GoalID] = g
	}
	for _, g := range after.Goals {
		if g.GoalID == id {
			if g.ProjectedDate == "" || g.ProjectedDate > g.TargetDate || g.Shortfall.IsPositive() {
				return false
			}
			a.ProjectedDate, a.MonthlyRequired = g.ProjectedDate, g.MonthlyRequired
			continue
		}
		was := previous[g.GoalID]
		if was.Shortfall != g.Shortfall || was.ProjectedDate != g.ProjectedDate {
			a.OtherGoals = append(a.OtherGoals, OtherGoalImpact{g.GoalID, was.ProjectedDate, g.ProjectedDate, was.Shortfall, g.Shortfall})
		}
	}
	for i, m := range after.Months {
		was := before.Months[i]
		if m.Reserve.Compare(was.Reserve) < 0 || m.Deficit.Compare(was.Deficit) > 0 || m.TimingGap.Compare(was.TimingGap) > 0 {
			return false
		}
		if m.DebtMinimum == was.DebtMinimum && m.DebtExtra == was.DebtExtra && m.Reserve == was.Reserve && m.Discretionary == was.Discretionary && m.Deficit == was.Deficit && m.TimingGap == was.TimingGap {
			continue
		}
		minimum, _ := m.DebtMinimum.Sub(was.DebtMinimum)
		extra, _ := m.DebtExtra.Sub(was.DebtExtra)
		reserve, _ := m.Reserve.Sub(was.Reserve)
		expenses, _ := m.Discretionary.Sub(was.Discretionary)
		a.Commitments = append(a.Commitments, CommitmentImpact{m.Month, minimum, extra, reserve, expenses, m.Deficit, m.TimingGap})
	}
	return a.ProjectedDate != ""
}
