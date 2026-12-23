package indicators

import (
	"crypto/sha256"
	"fmt"
	"slices"
	"strings"

	"FinanceHelperBackend/internal/finance/domain/money"
	"FinanceHelperBackend/internal/planning/application/plans"
	"FinanceHelperBackend/internal/planning/domain/plancalc"
)

func projectionInput(in plancalc.Input, v plans.Version) plancalc.Input {
	n := len(v.Snapshot.Input.Months)
	if (n != 3 && n != 6) || n >= len(in.Months) || len(in.Debts) > 0 ||
		v.Snapshot.Input.Months[0].Month != in.Months[0].Month || len(v.Result.Months) != n {
		return in
	}
	if slices.ContainsFunc(v.Result.Months, func(m plancalc.MonthPlan) bool { return !m.Income.IsPositive() }) {
		return in
	}
	for _, m := range in.Months[n:] {
		if len(m.Events) > 0 || m.Budget != nil || m.IncomeEstimate != nil ||
			m.EssentialEstimate != nil || m.DiscretionaryEstimate != nil {
			return in
		}
	}
	in.Months = in.Months[:n]
	return in
}

type GoalConditions struct {
	TargetDate                               string
	TargetAmount, Allocated                  money.Money
	Priority                                 int
	Month                                    string
	LedgerSequence                           int64
	Income, Spending                         money.Money
	Goals, Debts, Budgets, Calendar, Reserve string
}

func (c GoalConditions) Change(previous GoalConditions) string {
	switch {
	case c.TargetAmount != previous.TargetAmount:
		return "TARGET_AMOUNT_CHANGED"
	case c.TargetDate != previous.TargetDate:
		return "TARGET_DATE_CHANGED"
	case c.Priority != previous.Priority:
		return "PRIORITY_CHANGED"
	case c.Allocated != previous.Allocated:
		return "ALLOCATIONS_CHANGED"
	case c.Month != previous.Month:
		return "PERIOD_CHANGED"
	case c.Debts != previous.Debts:
		return "DEBTS_CHANGED"
	case c.Income != previous.Income:
		return "INCOME_CHANGED"
	case c.Spending != previous.Spending:
		return "SPENDING_CHANGED"
	case c.Goals != previous.Goals:
		return "OTHER_GOALS_CHANGED"
	case c.Reserve != previous.Reserve:
		return "RESERVE_CHANGED"
	case c.Budgets != previous.Budgets:
		return "BUDGET_CHANGED"
	case c.Calendar != previous.Calendar:
		return "CALENDAR_CHANGED"
	case c.LedgerSequence != previous.LedgerSequence:
		return "BALANCES_CHANGED"
	}
	return ""
}

func conditions(snapshot plans.Snapshot, through string) GoalConditions {
	in := snapshot.Input
	c := GoalConditions{LedgerSequence: snapshot.LedgerSequence, Month: in.AsOf[:7]}
	var goals, debts, budgets, calendar strings.Builder
	for _, g := range in.Goals {
		fmt.Fprintf(&goals, "%s/%s/%s/%d/%s;", g.ID, g.TargetAmount, g.TargetDate, g.Priority, g.Allocated)
	}
	for _, s := range snapshot.Sources {
		if s.Kind == "DEBT" {
			fmt.Fprintf(&debts, "%s/%d;", s.Key, s.Revision)
		}
	}
	for i, m := range in.Months {
		if m.Month > through {
			break
		}
		if i == 0 {
			c.Income, c.Spending = m.ActualIncome, m.ActualExpenses
		}
		if m.Budget != nil {
			fmt.Fprintf(&budgets, "%s/%s/%v;", m.Month, *m.Budget, m.Categories)
		}
		for _, e := range m.Events {
			if e.Kind != plancalc.Debt {
				fmt.Fprintf(&calendar, "%s/%s/%s/%s;", e.Date, e.Kind, e.Source, e.Amount)
			}
		}
	}
	sum := func(s string) string { return fmt.Sprintf("%x", sha256.Sum256([]byte(s))) }
	c.Goals = sum(goals.String())
	c.Debts = sum(debts.String())
	c.Budgets = sum(budgets.String())
	c.Calendar = sum(calendar.String())
	c.Reserve = sum(fmt.Sprint(in.Reserve))
	return c
}

func (c GoalConditions) goal(g plancalc.Goal) GoalConditions {
	c.TargetAmount, c.TargetDate, c.Priority, c.Allocated = g.TargetAmount, g.TargetDate, g.Priority, g.Allocated
	return c
}

type GoalComparison struct {
	PlanID           string      `json:"plan_id"`
	Revision         int64       `json:"revision"`
	AsOf             string      `json:"as_of"`
	Changed          bool        `json:"changed"`
	Reason           string      `json:"reason,omitempty"`
	MonthShift       *int        `json:"month_shift,omitempty"`
	MonthlyAvailable money.Money `json:"monthly_available"`
}

func available(m plancalc.MonthPlan, id string) money.Money {
	for _, g := range m.Goals {
		if g.GoalID == id {
			return g.Amount
		}
	}
	return money.Money{}
}
