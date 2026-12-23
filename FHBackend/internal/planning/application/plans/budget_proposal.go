package plans

import (
	"context"

	"FinanceHelperBackend/internal/finance/application/daily"
	"FinanceHelperBackend/internal/identity"
	"FinanceHelperBackend/internal/planning/application/budgets"
)

func (s *Service) Suggest(ctx context.Context, actor identity.Principal, month string) (budgets.Proposal, error) {
	run, err := s.Outlook(ctx, actor)
	if err != nil {
		return budgets.Proposal{}, err
	}
	return run.budgetProposal(month), nil
}

func (run Outlook) budgetProposal(month string) budgets.Proposal {
	empty := budgets.Proposal{Month: month, Limits: []budgets.LimitInput{}}
	if run.Stale {
		return empty
	}
	for _, m := range run.Months {
		if m.Month != month || !m.Expenses.IsPositive() {
			continue
		}
		var explanation string
		switch m.ExpenseSource {
		case "HISTORY":
			explanation = "Учтены прошлые расходы, уже совершённые покупки и предстоящие платежи по календарю."
		case "CALENDAR":
			explanation = "Для прогноза покупок мало данных. В сумму входят только уже совершённые расходы и известные платежи, включая начисления по долгам."
		default:
			return empty
		}
		limits := make([]budgets.LimitInput, 0, len(m.Categories))
		var hasCredit bool
		for _, c := range m.Categories {
			if !c.Estimate.IsPositive() {
				hasCredit = hasCredit || !c.Estimate.IsZero()
				continue
			}
			limits = append(limits, budgets.LimitInput{
				Category: daily.CategoryRef{SystemCode: c.Code},
				Amount:   c.Estimate,
			})
		}
		if hasCredit {
			explanation += " Возвраты уменьшили общий лимит. Для категорий с отрицательной суммой лимит не задан."
		}
		return budgets.Proposal{
			Month: month, Available: true, TotalLimit: &m.Expenses, Limits: limits, Explanation: explanation,
			Forecast: &budgets.ProposalForecast{
				Basis: run.Basis, Method: run.Method, AsOf: run.AsOf, ExpenseSource: m.ExpenseSource,
				Actual: m.ActualExpenses, Remaining: m.RemainingExpenses,
			},
		}
	}
	return empty
}
