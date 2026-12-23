package plancalc

import (
	"fmt"
	"slices"
	"time"

	"FinanceHelperBackend/internal/finance/domain/money"
)

type goalPlan struct {
	goal              Goal
	metrics           GoalMetrics
	saved, byDeadline money.Money
	fromIncome        int64
	reached           string
	extension         string
}

func (g goalPlan) requested(i int, overrides map[string]money.Money) money.Money {
	if v, ok := overrides[g.goal.ID]; ok {
		return v
	}
	missing := positive(g.goal.TargetAmount.Kopecks() - g.saved.Kopecks())
	return pace(missing, max(1, g.metrics.Months-i))
}

func (g goalPlan) dueEarly(m *projectionMonth) bool {
	return !g.metrics.Overdue && g.goal.TargetDate[:7] == m.Month && g.goal.TargetDate < m.end
}

func (g goalPlan) available(m *projectionMonth, requested money.Money) money.Money {
	limit := min(requested.Kopecks(), g.goal.TargetAmount.Kopecks()-g.saved.Kopecks())
	if g.dueEarly(m) {
		lowest := slices.Min(m.dailyNet[dayIndex(g.goal.TargetDate):])
		limit = min(limit, m.Opening.Kopecks()+lowest)
	}
	return positive(limit)
}

func (g *goalPlan) apply(m *projectionMonth, amount money.Money, committed int64) {
	if amount.IsZero() {
		return
	}
	g.saved, _ = g.saved.Add(amount)
	if g.dueEarly(m) {
		for i := dayIndex(g.goal.TargetDate); i < len(m.dailyNet); i++ {
			m.dailyNet[i] -= amount.Kopecks()
		}
	}
	g.fromIncome += min(amount.Kopecks(), max(0, m.mandatoryNet-committed))
	if !g.metrics.Overdue && m.Month <= g.goal.TargetDate[:7] {
		g.byDeadline = g.saved
	}
	if g.saved == g.goal.TargetAmount {
		g.reached = m.end
		if !g.metrics.Overdue && m.Month == g.goal.TargetDate[:7] {
			g.reached = g.goal.TargetDate
		}
	}
}

func (m *projectionMonth) suggestGoalExtensions(plans []goalPlan, remaining int64) {
	var next *Goal
	for i := len(plans) - 1; i >= 0; i-- {
		g := &plans[i]
		left := g.goal.TargetAmount.Kopecks() - g.saved.Kopecks()
		if !g.dueEarly(m) || left <= 0 {
			continue
		}
		other := next
		next = &g.goal
		limit, overridden := m.contributions[g.goal.ID]
		if left > remaining || overridden && limit.Kopecks() < left+m.Goals[i].Amount.Kopecks() {
			continue
		}
		date := m.firstSafeDate(g.goal.TargetDate, left)
		if other == nil || other.Priority != g.goal.Priority || date < other.TargetDate {
			g.extension = date
		}
	}
}

func (m *projectionMonth) firstSafeDate(deadline string, amount int64) string {
	start := dayIndex(deadline)
	for i := len(m.dailyNet) - 1; i >= start; i-- {
		if m.Opening.Kopecks()+m.dailyNet[i] < amount {
			if i+1 == len(m.dailyNet) {
				break
			}
			return fmt.Sprintf("%s-%02d", m.Month, i+2)
		}
	}
	return ""
}

func (g goalPlan) project(asOf string, months []MonthPlan) GoalProjection {
	out := GoalProjection{GoalID: g.goal.ID, TargetAmount: g.goal.TargetAmount, TargetDate: g.goal.TargetDate, Allocated: g.goal.Allocated,
		MonthlyRequired: g.metrics.MonthlyRequired, ProjectedAmount: g.saved, ProjectedDate: g.reached, Status: "ON_TRACK", Alternatives: []GoalAlternative{}}
	if g.metrics.Missing.IsZero() {
		out.Status, out.ProjectedDate = "FUNDED", asOf
		return out
	}
	n := len(months)
	average := positive(g.fromIncome / int64(n))
	byDate := g.byDeadline
	if g.metrics.Months > n {
		extraMonths := g.metrics.Months - n
		left, _ := g.goal.TargetAmount.Sub(g.saved)
		if average.Compare(pace(left, extraMonths)) >= 0 {
			byDate = g.goal.TargetAmount
		} else {
			byDate = positive(g.saved.Kopecks() + average.Kopecks()*int64(extraMonths))
		}
	}
	if out.ProjectedDate == "" && average.IsPositive() {
		last, _ := time.Parse(time.DateOnly, months[n-1].Month+"-01")
		missing := g.goal.TargetAmount.Kopecks() - g.saved.Kopecks()
		additional := (missing + average.Kopecks() - 1) / average.Kopecks()
		if additional <= int64((9999-last.Year())*12+12-int(last.Month())) {
			out.ProjectedDate = last.AddDate(0, int(additional)+1, -1).Format(time.DateOnly)
		}
	}
	out.Shortfall, _ = g.goal.TargetAmount.Sub(byDate)
	if out.Shortfall.IsZero() {
		if out.ProjectedDate > out.TargetDate {
			out.ProjectedDate = out.TargetDate
		}
		return out
	}
	out.Status = "SHORTFALL"
	if g.metrics.Overdue {
		out.Status = "OVERDUE"
	}
	add := func(code, date string, target, monthly money.Money) {
		delta, _ := out.MonthlyRequired.Sub(monthly)
		out.Alternatives = append(out.Alternatives, GoalAlternative{
			Action: code, TargetDate: date, TargetAmount: target, MonthlyContribution: monthly, MonthlyFreeChange: delta,
		})
	}
	if g.extension != "" {
		add("EXTEND_DEADLINE", g.extension, g.goal.TargetAmount, out.MonthlyRequired)
	} else if out.ProjectedDate != "" {
		start, _ := time.Parse(time.DateOnly, asOf)
		end, _ := time.Parse(time.DateOnly, out.ProjectedDate)
		count := 12*(end.Year()-start.Year()) + int(end.Month()) - int(start.Month()) + 1
		add("EXTEND_DEADLINE", out.ProjectedDate, g.goal.TargetAmount, pace(g.metrics.Missing, count))
	}
	if byDate.IsPositive() && !g.metrics.Overdue {
		possible, _ := byDate.Sub(g.goal.Allocated)
		add("REDUCE_TARGET", g.goal.TargetDate, byDate, pace(possible, g.metrics.Months))
	}
	needed := pace(out.Shortfall, max(1, g.metrics.Months))
	impact, _ := (money.Money{}).Sub(needed)
	out.Alternatives = append(out.Alternatives, GoalAlternative{Action: "INCREASE_SAVINGS", TargetDate: max(asOf, g.goal.TargetDate),
		TargetAmount: g.goal.TargetAmount, MonthlyContribution: out.MonthlyRequired, MonthlyFreeChange: impact})
	return out
}
